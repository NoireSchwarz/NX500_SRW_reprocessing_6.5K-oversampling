/* SPDX-License-Identifier: AGPL-3.0-only */
/* Separable area reduction and bilinear enlargement of the NV12 planes. */

struct span {
    int first, last, lo_weight, hi_weight, inner_weight, total;
};

static void sampling_axis(struct span *table, int count, int origin, int extent, int subsample)
{
    int unit = count * subsample;
    for (int i = 0; i < count; ++i) {
        int start = origin * count + i * extent;
        int end = start + extent;
        if (extent >= unit) {
            int first = start / unit, last = (end - 1) / unit;
            table[i] = (struct span){first, last, (first + 1) * unit - start,
                                     end - last * unit, unit, extent};
        } else {
            /* Treat chroma as centred within its 2x2 luma footprint. */
            int lower = origin / subsample;
            int upper = (origin + extent - 1) / subsample;
            int total = 2 * unit;
            int pos = clamp(2 * start + extent - unit, lower * total, upper * total);
            int first = pos / total;
            int next = pos % total;
            table[i] = (struct span){first, first + (next != 0), total - next, next, 0, total};
        }
    }
}

static inline int weight(struct span s, int position)
{
    if (s.first == s.last) return s.total;
    if (position == s.first) return s.lo_weight;
    if (position == s.last) return s.hi_weight;
    return s.inner_weight;
}

struct normalization { unsigned divisor, reciprocal; };

static struct normalization normalization_for(struct span x, struct span y)
{
    unsigned n = x.total * y.total;
    return (struct normalization){n, (unsigned)((UINT64_C(1) << 32) / n) + 1};
}

static inline int sample_plane(const uint8_t *plane, int step, struct span x, struct span y,
                               struct normalization norm)
{
    int sum = 0;
    for (int j = y.first; j <= y.last; ++j) {
        const uint8_t *row = plane + j * AF_W;
        int horizontal = 0;
        for (int i = x.first; i <= x.last; ++i)
            horizontal += row[i * step] * weight(x, i);
        sum += horizontal * weight(y, j);
    }
    /* Correct the reciprocal rounding so this equals integer division. */
    unsigned value = sum + norm.divisor / 2;
    unsigned q = (unsigned)(((uint64_t)value * norm.reciprocal) >> 32);
    return q - (q * norm.divisor > value);
}

static void filtered_input(struct work *work, const uint8_t *frame, const struct view *src,
                           const struct view *dst)
{
    struct span yx[MODEL_W], yy[MODEL_H], uvx[MODEL_W], uvy[MODEL_H];
    sampling_axis(yx, dst->w, src->x, src->w, 1);
    sampling_axis(yy, dst->h, src->y, src->h, 1);
    sampling_axis(uvx, dst->w, src->x, src->w, 2);
    sampling_axis(uvy, dst->h, src->y, src->h, 2);
    const struct normalization luminance = normalization_for(yx[0], yy[0]);
    const struct normalization chroma = normalization_for(uvx[0], uvy[0]);

    const uint8_t *uv = frame + AF_W * AF_H;
    for (int y = 0; y < MODEL_H; ++y) {
        for (int x = 0; x < MODEL_W; ++x) {
            int8_t *out = work->arena + (y * MODEL_W + x) * 3;
            int ix = x - dst->x, iy = y - dst->y;
            int b = 114, g = 114, r = 114;
            if ((unsigned)ix < (unsigned)dst->w && (unsigned)iy < (unsigned)dst->h) {
                int luma = clamp(sample_plane(frame, 1, yx[ix], yy[iy], luminance) - 16, 0, 239) * 298;
                int u = sample_plane(uv, 2, uvx[ix], uvy[iy], chroma) - 128;
                int v = sample_plane(uv + 1, 2, uvx[ix], uvy[iy], chroma) - 128;
                b = clamp((luma + 516 * u + 128) >> 8, 0, 255);
                g = clamp((luma - 100 * u - 208 * v + 128) >> 8, 0, 255);
                r = clamp((luma + 409 * v + 128) >> 8, 0, 255);
            }
            out[0] = bgr_input_lut[b];
            out[1] = bgr_input_lut[256 + g];
            out[2] = bgr_input_lut[512 + r];
        }
    }
}
