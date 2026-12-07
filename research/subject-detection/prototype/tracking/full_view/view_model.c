/* SPDX-License-Identifier: AGPL-3.0-only */
/* The same adapter is built against each calibrated INT8 profile. */
#define JOIN_RAW(a,b) a##b
#define JOIN(a,b) JOIN_RAW(a,b)
#ifndef MODEL_PREFIX
#define MODEL_PREFIX
#endif
#define NAME(symbol) JOIN(MODEL_PREFIX,symbol)
#define nx_alloc NAME(nx_alloc)
#define nx_free NAME(nx_free)
#define nx_bgr NAME(nx_bgr)
#define nx_nv12 NAME(nx_nv12)
#define nx_objects NAME(nx_objects)
#define nx_plan NAME(nx_plan)
#include "../../int8_runtime.c"
#include "acquire.h"
#include "scale_nv12.h"

struct view_work { struct work graph; int8_t raw[RAW_COUNT]; };

ACQ_API void *NAME(nxl_model_open)(void)
{
    return calloc(1, sizeof(struct view_work));
}

ACQ_API void NAME(nxl_model_close)(void *work)
{
    free(work);
}

static int decode_view(struct view_work *work, const struct view *src, struct view dst,
                       const float *scores, struct aim_box *out, uint32_t *hash)
{
    int count = decode(&work->graph, work->raw, scores);
    float sx = (float)src->w / dst.w, sy = (float)src->h / dst.h;
    int kept = 0;
    for (int i = 0; i < count; ++i) {
        struct detection b = work->graph.boxes[i];
        float cx = (b.x + b.r) * .5f, cy = (b.y + b.b) * .5f;
        if (cx < dst.x || cx >= dst.x + dst.w || cy < dst.y || cy >= dst.y + dst.h)
            continue;
        out[kept++] = (struct aim_box){
            src->x + fmaxf(0, b.x - dst.x) * sx,
            src->y + fmaxf(0, b.y - dst.y) * sy,
            src->x + fminf(dst.w, b.r - dst.x) * sx,
            src->y + fminf(dst.h, b.b - dst.y) * sy,
            b.score, CLASSES == 1 ? VIEW_UNCLASSIFIED : b.label,
        };
    }
    if (hash) {
        uint32_t key = 2166136261u;
        for (int i = 0; i < RAW_COUNT; ++i)
            key = (key ^ (uint8_t)work->raw[i]) * 16777619u;
        *hash = key;
    }
    return kept;
}

ACQ_API int NAME(nxl_model_scan)(void *handle, const uint8_t *frame, const struct view *src,
                            int filter, const float *scores, struct aim_box *out, uint32_t *hash)
{
    if (src->x < 0 || src->y < 0 || src->w < 2 || src->h < 2 ||
        src->w > AF_W - src->x || src->h > AF_H - src->y)
        return -1;
    struct view_work *work = handle;
    struct view dst = {0, 0, MODEL_W, MODEL_H};
    if (filter) {
        /* Keep the 128x96 graph aligned to its stride. The finer ROI has 92 active rows. */
        int height = MODEL_H == 96 ? 92 : MODEL_H;
        dst.h = height;
        if (MODEL_W * src->h > height * src->w)
            dst.w = clamp((height * src->w + src->h / 2) / src->h, 1, MODEL_W);
        else
            dst.h = clamp((MODEL_W * src->h + src->w / 2) / src->w, 1, height);
        dst.x = (MODEL_W - dst.w) / 2;
        dst.y = (MODEL_H - dst.h) / 2;
        filtered_input(&work->graph, frame, src, &dst);
    } else {
        input_nv12_region(&work->graph, frame, src->x, src->y, src->w, src->h);
    }
    forward(&work->graph, work->raw);
    return decode_view(work, src, dst, scores, out, hash);
}
