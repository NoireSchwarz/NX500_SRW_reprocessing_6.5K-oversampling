/* SPDX-License-Identifier: AGPL-3.0-only */
#pragma once

enum { INPUT_W = 256, INPUT_H = 160, CONV_W = 128, CONV_H = 80,
       POOL_W = 64, POOL_H = 40, CHANNELS = 24, GROUPS = CHANNELS / 4,
       PAD_ROW = 3 * (INPUT_W + 1), PAD_BYTES = PAD_ROW * (INPUT_H + 1),
       POOL_BYTES = POOL_W * POOL_H * CHANNELS };

static int stem_layout_matches(void)
{
    return MODEL_W == INPUT_W && MODEL_H == INPUT_H &&
           shapes[0].c == 3 && shapes[0].offset == 0 &&
           shapes[1].w == CONV_W && shapes[1].h == CONV_H && shapes[1].c == CHANNELS &&
           shapes[2].w == POOL_W && shapes[2].h == POOL_H && shapes[2].c == CHANNELS &&
           operations[0].kind == CONV && operations[0].a == 0 && operations[0].d == 1 &&
           operations[0].conv == &n1 && n1.kernel == 3 && n1.step == 2 &&
           n1.pad == 1 && n1.length == 32 &&
           operations[1].kind == POOL && operations[1].a == 1 && operations[1].d == 2 &&
           operations[1].ga > 0 && operations[1].ga < 65536;
}

static void stem_conv(const int8_t *input, int8_t *conv, int8_t *padding)
{
    /* The zero top row and the first pixel of each row are set by calloc. */
    for (int y = 0; y < INPUT_H; ++y)
        memcpy(padding + (y + 1) * PAD_ROW + 3, input + y * INPUT_W * 3, INPUT_W * 3);
    _Alignas(16) int8_t patch[32] = {0};
    for (int y = 0; y < CONV_H; ++y) {
        const int8_t *top = padding + y * 2 * PAD_ROW;
        for (int x = 0; x < CONV_W; ++x) {
            const int8_t *start = top + x * 6;
            memcpy(patch, start, 9);
            memcpy(patch + 9, start + PAD_ROW, 9);
            memcpy(patch + 18, start + 2 * PAD_ROW, 9);
            project(patch, conv + (y * CONV_W + x) * CHANNELS, 32, CHANNELS, &n1);
        }
    }
}

#ifdef __ARM_NEON
static int8x8_t pool_scale(int8x8_t values, int32x4_t gain)
{
    const int16x8_t wide = vmovl_s8(values);
    const int32x4_t low = vqrdmulhq_s32(vmovl_s16(vget_low_s16(wide)), gain);
    const int32x4_t high = vqrdmulhq_s32(vmovl_s16(vget_high_s16(wide)), gain);
    return vqmovn_s16(vcombine_s16(vqmovn_s32(low), vqmovn_s32(high)));
}
#endif

static void stem_pool(const int8_t *conv, int8_t *pool)
{
#ifdef __ARM_NEON
    const int32x4_t gain = vdupq_n_s32(operations[1].ga * 32768);
    for (int y = 0; y < POOL_H; ++y) {
        for (int x = 0; x < POOL_W; ++x) {
            int8x16_t first = vdupq_n_s8(-127);
            int8x8_t last = vdup_n_s8(-127);
            for (int dy = y ? -1 : 0; dy <= 1; ++dy) {
                for (int dx = x ? -1 : 0; dx <= 1; ++dx) {
                    const int8_t *p = conv + ((2*y + dy) * CONV_W + 2*x + dx) * CHANNELS;
                    first = vmaxq_s8(first, vld1q_s8(p));
                    last = vmax_s8(last, vld1_s8(p + 16));
                }
            }
            int8_t *d = pool + (y * POOL_W + x) * CHANNELS;
            vst1_s8(d, pool_scale(vget_low_s8(first), gain));
            vst1_s8(d + 8, pool_scale(vget_high_s8(first), gain));
            vst1_s8(d + 16, pool_scale(last, gain));
        }
    }
#else
    max_pool(conv, pool, shapes[1], shapes[2], operations[1].ga);
#endif
}
