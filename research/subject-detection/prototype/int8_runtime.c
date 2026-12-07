/* SPDX-License-Identifier: AGPL-3.0-only */
/* Local prototype. The INT8 NEON dot kernel follows the existing NX500 YuNet runner. */
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifdef __ARM_NEON
#include <arm_neon.h>
#endif

#if defined(_WIN32)
#define API __declspec(dllexport)
#else
#define API
#endif

struct tensor { int w, h, c, offset; };
struct conv { const int8_t *w; const int32_t *bias, *gain, *negative; int step, kernel, pad, length; };
enum kind { CONV, DEPTH, POOL, SLICE, SHUFFLE, UP, DOWN };
struct op { enum kind kind; int a, b, d; const struct conv *conv; int offset, ga, gb; };
#include "int8_model.h"

enum { AF_W = 528, AF_H = 352, MIN_SIDE = 18, MAX_BOXES = 64 };
struct candidate { float score; int point, label; };
struct detection { float x, y, r, b, score; int label; };
struct focus_box { int x, y, w, h, label, head; };
struct work {
    _Alignas(16) int8_t arena[ARENA_BYTES];
    struct candidate candidates[RAW_COUNT / (CLASSES + 32) * CLASSES];
    struct detection boxes[MAX_BOXES];
};

static inline int clamp(int value, int low, int high)
{
    return value < low ? low : value > high ? high : value;
}

static inline int8_t quantize(int32_t value, int i, const struct conv *layer)
{
    int32_t gain = (value < 0 ? layer->negative : layer->gain)[i];
    int32_t q = (int32_t)(((int64_t)value * gain + (1LL << 30)) >> 31);
    return (int8_t)clamp(q, -127, 127);
}

#ifdef __ARM_NEON
static inline int32x4_t dot16(int32x4_t sum, int8x16_t src, int8x16_t weight)
{
    int16x8_t part = vmull_s8(vget_low_s8(src), vget_low_s8(weight));
    part = vmlal_s8(part, vget_high_s8(src), vget_high_s8(weight));
    return vpadalq_s16(sum, part);
}

static inline int32x4_t dot_four(const int8_t *src, const int8_t *w, int ci)
{
    int32x4_t a = vdupq_n_s32(0), b = a, c = a, d = a;
    for (int j = 0; j < ci; j += 16) {
        const int8x16_t pixels = vld1q_s8(src + j);
        a = dot16(a, pixels, vld1q_s8(w + j));
        b = dot16(b, pixels, vld1q_s8(w + ci + j));
        c = dot16(c, pixels, vld1q_s8(w + 2 * ci + j));
        d = dot16(d, pixels, vld1q_s8(w + 3 * ci + j));
    }
    const int32x2_t a2 = vadd_s32(vget_low_s32(a), vget_high_s32(a));
    const int32x2_t b2 = vadd_s32(vget_low_s32(b), vget_high_s32(b));
    const int32x2_t c2 = vadd_s32(vget_low_s32(c), vget_high_s32(c));
    const int32x2_t d2 = vadd_s32(vget_low_s32(d), vget_high_s32(d));
    return vcombine_s32(vpadd_s32(a2, b2), vpadd_s32(c2, d2));
}

static inline int32x4_t requant_four(int32x4_t value, int i, const struct conv *layer)
{
    const uint32x4_t lt = vcltq_s32(value, vdupq_n_s32(0));
    const int32x4_t gain = vbslq_s32(lt, vld1q_s32(layer->negative+i), vld1q_s32(layer->gain+i));
    return vmaxq_s32(vqrdmulhq_s32(value, gain), vdupq_n_s32(-127));
}
#endif

static void project(const int8_t *input, int8_t *out, int length, int count, const struct conv *layer)
{
    int i = 0;
#ifdef __ARM_NEON
    for (; i+4 <= count; i += 4) {
        int32x4_t value = dot_four(input, layer->w+i*length, length);
        value = vaddq_s32(value, vld1q_s32(layer->bias+i));
        const int16x4_t narrow = vqmovn_s32(requant_four(value, i, layer));
        const int8x8_t bytes = vqmovn_s16(vcombine_s16(narrow, narrow));
        uint32_t packed = vget_lane_u32(vreinterpret_u32_s8(bytes), 0);
        memcpy(out+i, &packed, 4);
    }
#endif
    for (; i < count; ++i) {
        int32_t v = layer->bias[i];
        for (int j = 0; j < length; ++j)
            v += input[j] * layer->w[i*length+j];
        out[i] = quantize(v, i, layer);
    }
}

static void convolution(const int8_t *a, int8_t *d, struct tensor sa, struct tensor sd,
                        const struct conv *layer)
{
    for (int y = 0; y < sd.h; ++y) {
        for (int x = 0; x < sd.w; ++x) {
            _Alignas(16) int8_t patch[192];
            const int8_t *input = a + (y*sd.w+x)*sa.c;
            if (layer->kernel != 1 || layer->length != sa.c) {
                memset(patch, 0, layer->length);
                for (int i = 0; i < layer->kernel; ++i) {
                    const int ay = y*layer->step + i - layer->pad;
                    for (int j = 0; j < layer->kernel; ++j) {
                        const int ax = x*layer->step + j - layer->pad;
                        if ((unsigned)ax < (unsigned)sa.w && (unsigned)ay < (unsigned)sa.h)
                            memcpy(patch+(i*layer->kernel+j)*sa.c, a+(ay*sa.w+ax)*sa.c, sa.c);
                    }
                }
                input = patch;
            }
            project(input, d+(y*sd.w+x)*sd.c, layer->length, sd.c, layer);
        }
    }
}

static void depthwise(const int8_t *a, int8_t *d, struct tensor sa, struct tensor sd,
                      const struct conv *layer)
{
    int8_t zero[192] = {0};
    for (int y = 0; y < sd.h; ++y) {
        for (int x = 0; x < sd.w; ++x) {
            const int8_t *patch[9];
            for (int k = 0; k < 9; ++k) {
                const int ax = x*layer->step+k%3-1, ay = y*layer->step+k/3-1;
                patch[k] = ((unsigned)ax < (unsigned)sa.w && (unsigned)ay < (unsigned)sa.h)
                           ? a+(ay*sa.w+ax)*sa.c : zero;
            }
            int8_t *pixel = d+(y*sd.w+x)*sd.c;
            int i = 0;
#ifdef __ARM_NEON
            for (; i+8 <= sd.c; i += 8) {
                int32x4_t lo = vld1q_s32(layer->bias+i), hi = vld1q_s32(layer->bias+i+4);
                for (int k = 0; k < 9; ++k) {
                    const int16x8_t mul = vmull_s8(vld1_s8(patch[k]+i), vld1_s8(layer->w+k*sd.c+i));
                    lo = vaddw_s16(lo, vget_low_s16(mul));
                    hi = vaddw_s16(hi, vget_high_s16(mul));
                }
                int16x8_t q = vcombine_s16(vqmovn_s32(requant_four(lo, i, layer)),
                                           vqmovn_s32(requant_four(hi, i+4, layer)));
                vst1_s8(pixel+i, vqmovn_s16(q));
            }
#endif
            for (; i < sd.c; ++i) {
                int32_t v = layer->bias[i];
                for (int k = 0; k < 9; ++k)
                    v += patch[k][i] * layer->w[k*sd.c+i];
                pixel[i] = quantize(v, i, layer);
            }
        }
    }
}

static void max_pool(const int8_t *a, int8_t *d, struct tensor sa, struct tensor sd, int32_t gain)
{
    for (int y = 0; y < sd.h; ++y) {
        for (int x = 0; x < sd.w; ++x) {
            int8_t *pixel = d+(y*sd.w+x)*sd.c;
            memset(pixel, (uint8_t)-127, sd.c);
            for (int k = 0; k < 9; ++k) {
                int ax = 2*x+k%3-1, ay = 2*y+k/3-1;
                if ((unsigned)ax < (unsigned)sa.w && (unsigned)ay < (unsigned)sa.h) {
                    const int8_t *p = a+(ay*sa.w+ax)*sa.c;
                    for (int i = 0; i < sd.c; ++i)
                        if (p[i] > pixel[i]) pixel[i] = p[i];
                }
            }
            for (int i = 0; i < sd.c; ++i)
                pixel[i] = clamp((pixel[i]*gain+32768)>>16, -127, 127);
        }
    }
}

static void resize_add(const int8_t *a, const int8_t *b, int8_t *d, struct tensor sb, struct tensor sd,
                       enum kind kind, int ga, int gb)
{
    const int den = kind == UP ? 4 : 2;
    const int frac_bits = kind == UP ? 20 : 18;
    for (int y = 0; y < sd.h; ++y) {
        for (int x = 0; x < sd.w; ++x) {
            int x0 = kind == UP ? (x+1)/2-1 : x*2;
            int y0 = kind == UP ? (y+1)/2-1 : y*2;
            const int fx = kind == UP ? (x&1 ? 1 : 3) : 1;
            const int fy = kind == UP ? (y&1 ? 1 : 3) : 1;
            const int x1 = clamp(x0+1, 0, sb.w-1), y1 = clamp(y0+1, 0, sb.h-1);
            x0 = clamp(x0, 0, sb.w-1);
            y0 = clamp(y0, 0, sb.h-1);
            const int8_t *p1 = b+(y0*sb.w+x0)*sb.c, *p2 = b+(y0*sb.w+x1)*sb.c;
            const int8_t *p3 = b+(y1*sb.w+x0)*sb.c, *p4 = b+(y1*sb.w+x1)*sb.c;
            const int wa = (den-fx)*(den-fy), wb = fx*(den-fy);
            const int wc = (den-fx)*fy, wd = fx*fy;
            for (int i = 0; i < sd.c; ++i) {
                int src = p1[i]*wa+p2[i]*wb+p3[i]*wc+p4[i]*wd;
                int sum = (*a++)*ga*den*den + src*gb;
                *d++ = clamp((sum+(1<<(frac_bits-1)))>>frac_bits, -127, 127);
            }
        }
    }
}

static inline void execute_op(struct work *work, const struct op *op)
{
    int8_t *base = work->arena;
    struct tensor sa = shapes[op->a], sb = shapes[op->b], sd = shapes[op->d];
    const int8_t *a = base+sa.offset, *b = base+sb.offset;
    int8_t *d = base+sd.offset;
    switch (op->kind) {
    case CONV:
        convolution(a, d, sa, sd, op->conv);
        break;
    case DEPTH:
        depthwise(a, d, sa, sd, op->conv);
        break;
    case POOL:
        max_pool(a, d, sa, sd, op->ga);
        break;
    case SLICE:
        for (int i = 0; i < sd.w*sd.h; ++i)
            memcpy(d+i*sd.c, a+i*sa.c+op->offset, sd.c);
        break;
    case SHUFFLE:
        for (int i = 0; i < sd.w*sd.h*sa.c; ++i) {
            d[2*i] = clamp((a[i]*op->ga+32768)>>16, -127, 127);
            d[2*i+1] = clamp((b[i]*op->gb+32768)>>16, -127, 127);
        }
        break;
    case UP:
    case DOWN:
        resize_add(a, b, d, sb, sd, op->kind, op->ga, op->gb);
        break;
    }
}

static void forward_from(struct work *work, int8_t *raw, unsigned first)
{
    for (unsigned idx = first; idx < sizeof(operations)/sizeof(*operations); ++idx)
        execute_op(work, &operations[idx]);
    for (unsigned i = 0; i < sizeof(results_nodes)/sizeof(*results_nodes); ++i) {
        struct tensor t = shapes[results_nodes[i]];
        int count = t.h*t.w*t.c;
        memcpy(raw, work->arena+t.offset, count);
        raw += count;
    }
}

static void forward(struct work *work, int8_t *raw)
{
    forward_from(work, raw, 0);
}

API struct work *nx_alloc(void)
{
    return calloc(1, sizeof(struct work));
}

API void nx_free(struct work *work)
{
    free(work);
}

API void nx_bgr(struct work *work, const uint8_t *bgr, int8_t *raw)
{
    for (int i = 0; i < MODEL_W*MODEL_H; ++i)
        for (int c = 0; c < 3; ++c)
            work->arena[i*3+c] = bgr_input_lut[c*256 + bgr[i*3+c]];
    forward(work, raw);
}

static void input_nv12_region(struct work *work, const uint8_t *frame, int left, int top, int width, int height)
{
    const uint8_t *uv = frame + AF_W*AF_H;
    int xs[MODEL_W];
    for (int j = 0; j < MODEL_W; ++j)
        xs[j] = left + (2*j+1)*width/(2*MODEL_W);
    for (int i = 0; i < MODEL_H; ++i) {
        const int y = top + (2*i+1)*height/(2*MODEL_H);
        const int in_rows=(unsigned)y<AF_H;
        const uint8_t *row = in_rows?frame+y*AF_W:frame;
        const uint8_t *uvrow = in_rows?uv+(y/2)*AF_W:uv;
        for (int j = 0; j < MODEL_W; ++j) {
            const int x = xs[j];
            int8_t *pixel = work->arena+(i*MODEL_W+j)*3;
            if (!in_rows || (unsigned)x>=AF_W) {
                pixel[0] = bgr_input_lut[114];
                pixel[1] = bgr_input_lut[256+114];
                pixel[2] = bgr_input_lut[512+114];
                continue;
            }
            const int u = uvrow[x&~1]-128, v = uvrow[(x&~1)+1]-128;
            const int luma = clamp(row[x]-16, 0, 239)*298;
            const int b = clamp((luma+516*u+128)>>8, 0, 255);
            const int g = clamp((luma-100*u-208*v+128)>>8, 0, 255);
            const int r = clamp((luma+409*v+128)>>8, 0, 255);
            pixel[0] = bgr_input_lut[b];
            pixel[1] = bgr_input_lut[256+g];
            pixel[2] = bgr_input_lut[512+r];
        }
    }
}

static void input_nv12(struct work *work, const uint8_t *frame)
{
    input_nv12_region(work, frame, 0, 0, AF_W, AF_H);
}

API void nx_nv12(struct work *work, const uint8_t *frame, int8_t *raw)
{
    input_nv12(work, frame);
    forward(work, raw);
}

static int sort_score(const void *a, const void *b)
{
    const struct candidate *left = a, *right = b;
    if (left->score != right->score) return left->score > right->score ? -1 : 1;
    if (left->point != right->point) return left->point - right->point;
    return left->label - right->label;
}

static float iou(struct detection a, struct detection b)
{
    float inter = fmaxf(0, fminf(a.r,b.r)-fmaxf(a.x,b.x))*fmaxf(0,fminf(a.b,b.b)-fmaxf(a.y,b.y));
    return inter/fmaxf(1e-6f, (a.r-a.x)*(a.b-a.y)+(b.r-b.x)*(b.b-b.y)-inter);
}

static float edge(const int8_t *channel, float scale)
{
    float numerator = 0, denominator = 0;
    for (int i = 0; i < 8; ++i) {
        const float value = expf(channel[i]*scale);
        numerator += value*i;
        denominator += value;
    }
    return numerator/denominator;
}

static int decode(struct work *work, const int8_t *raw, const float *min_score)
{
    int limit[3][CLASSES];
    int candidates = 0, offset = 0, result = 0;
    for (int level = 0; level < 3; ++level) {
        const int width = MODEL_W/(8<<level), height = MODEL_H/(8<<level);
        const int points = width*height;
        for (int k = 0; k < CLASSES; ++k) {
            const float p = min_score[k];
            limit[level][k] = (int)ceilf(logf(p/(1.f-p))/result_scale[level]);
        }
        for (int i = 0; i < points; ++i) {
            const int8_t *value = raw+(offset+i)*(CLASSES+32);
            for (int k = 0; k < CLASSES; ++k) {
                if (value[k] >= limit[level][k])
                    work->candidates[candidates++] =
                        (struct candidate){value[k]*result_scale[level], offset+i, k};
            }
        }
        offset += points;
    }
    qsort(work->candidates, candidates, sizeof(struct candidate), sort_score);
    for (int i = 0; i < candidates && i < 128 && result < MAX_BOXES; ++i) {
        struct candidate c = work->candidates[i];
        int level = 0, step = 8, point = c.point;
        for (; point >= (MODEL_W/step)*(MODEL_H/step); ++level, step *= 2)
            point -= (MODEL_W/step)*(MODEL_H/step);
        const int w = MODEL_W/step;
        float px = (point%w+.5f)*step, py = (point/w+.5f)*step;
        const int8_t *r = raw+c.point*(CLASSES+32)+CLASSES;
        float s = result_scale[level];
        struct detection box = {fmaxf(0,px-step*edge(r,s)), fmaxf(0,py-step*edge(r+8,s)),
                                fminf(MODEL_W,px+step*edge(r+16,s)), fminf(MODEL_H,py+step*edge(r+24,s)),
                                1/(1+expf(-c.score)), c.label};
        int keep = 1;
        for (int j = 0; j < result; ++j) {
            if (work->boxes[j].label == box.label && iou(work->boxes[j], box) > .6f) {
                keep = 0;
                break;
            }
        }
        if (keep)
            work->boxes[result++] = box;
    }
    return result;
}

static int contains(struct detection parent, struct detection child)
{
    const float x = .5f*(child.x+child.r), y = .5f*(child.y+child.b);
    return x >= parent.x && x < parent.r && y >= parent.y && y < parent.b;
}

API struct focus_box nx_plan(const struct detection *boxes, int n)
{
    struct focus_box out = {0, 0, 0, 0, -1, 0};
    int main = -1, best_head = -1;
    float rank = 0;
    for (int i = 0; i < n; ++i) {
        struct detection box = boxes[i];
        if (box.label < 0 || box.label > 4) continue;
        float q = box.score * sqrtf((box.r-box.x)*(box.b-box.y));
        if (q > rank) { main = i; rank = q; }
    }
    if (main < 0) return out;
    struct detection target = boxes[main];
    int label = target.label;
    if (label >= 1 && label <= 3) {
        for (int i = 0; i < n; ++i) {
            if (boxes[i].label == label+4 && contains(target, boxes[i])
                && (best_head < 0 || boxes[i].score > boxes[best_head].score))
                best_head = i;
        }
        if (best_head >= 0) target = boxes[best_head];
    }
    const float sx = (float)AF_W/MODEL_W, sy = (float)AF_H/MODEL_H;
    out.w = clamp((int)ceilf((target.r-target.x)*sx), MIN_SIDE, AF_W);
    out.h = clamp((int)ceilf((target.b-target.y)*sy), MIN_SIDE, AF_H);
    out.x = clamp((int)lroundf((target.x+target.r)*.5f*sx-out.w*.5f), 0, AF_W-out.w);
    out.y = clamp((int)lroundf((target.y+target.b)*.5f*sy-out.h*.5f), 0, AF_H-out.h);
    out.label = label;
    out.head = best_head >= 0;
    return out;
}

API int nx_objects(struct work *work, const int8_t *raw, const float *threshold, struct detection *boxes)
{
    const int n = decode(work, raw, threshold);
    memcpy(boxes, work->boxes, n*sizeof(*boxes));
    return n;
}
