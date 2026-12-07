/* SPDX-License-Identifier: AGPL-3.0-only */
#include "tracking/full_view/async_follow.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

static const struct aim_box subject = {224, 144, 300, 204, .70f, 1};
static const struct aim_box head = {237, 153, 249, 165, .94f, 5};
static struct view search_region;

static int coarse_fixture(void *context, const uint8_t *frame, const struct view *region,
                          int filter, const float *scores, struct aim_box *out, uint32_t *hash)
{
    (void)context; (void)frame; (void)filter; (void)scores; (void)hash;
    search_region = *region;
    out[0] = (struct aim_box){372, 210, 448, 270, .86f, VIEW_UNCLASSIFIED};
    out[1] = subject;
    out[1].label = VIEW_UNCLASSIFIED;
    return 2;
}

static int refine_fixture(void *context, const uint8_t *frame, const struct view *region,
                           int filter, const float *scores, struct aim_box *out, uint32_t *hash)
{
    (void)context; (void)frame; (void)scores; (void)hash;
    CHECK(filter);
    CHECK(region->x < subject.x && region->x + region->w > subject.r);
    CHECK(region->y < subject.y && region->y + region->h > subject.b);
    out[0] = subject;
    out[1] = head;
    return 2;
}

int main(void)
{
    static uint8_t frame[VIEW_BYTES];
    for (int y = 0; y < VIEW_H; ++y) {
        double vertical = 45 * sin(.21 * y) + 18 * cos(.07 * y);
        for (int x = 0; x < VIEW_W; ++x) {
            double texture = 30 * cos(.17 * x) + 35 * sin(.087 * (x + y));
            frame[y * VIEW_W + x] = (uint8_t)(128 + vertical + texture);
        }
    }
    memset(frame + VIEW_W * VIEW_H, 128, sizeof(frame) - VIEW_W * VIEW_H);

    struct view_stream *stream = nxl_stream_open(6);
    CHECK(stream);
    struct view_observation result;
    struct view_job job;
    struct view_reply reply;
    const uint8_t *snapshot = nxl_stream_snapshot(stream);

    CHECK(nxl_stream_tick(stream, frame, 0, NULL, &result, &job) == 1);
    CHECK(job.kind == VIEW_JOB_WIDE);
    CHECK(nxl_stream_work(&job, snapshot, coarse_fixture, NULL, refine_fixture, NULL,
                           NULL, NULL, 1.6f, &reply) == 0);
    CHECK(search_region.x == 53 && search_region.y == 35);
    CHECK(search_region.w == 422 && search_region.h == 282);
    CHECK(reply.count == 2 && reply.seeds[0].x == subject.x);

    CHECK(nxl_stream_tick(stream, frame, 1, &reply, &result, &job) == 1);
    CHECK(job.kind == VIEW_JOB_CANDIDATE && job.frame == 0);
    CHECK(nxl_stream_work(&job, snapshot, coarse_fixture, NULL, refine_fixture, NULL,
                           NULL, NULL, 1.6f, &reply) == 0);
    CHECK(reply.match.confirmed && reply.match.head_found);
    CHECK(nxl_stream_tick(stream, frame, 2, &reply, &result, &job) == 0);
    CHECK(result.completion == VIEW_REPLY_ACCEPTED && result.has_focus);
    CHECK(result.focus.w == VIEW_MIN_FOCUS && result.focus.h == VIEW_MIN_FOCUS);
    printf("search %d,%d %dx%d; focus %d,%d %dx%d\n",
           search_region.x, search_region.y, search_region.w, search_region.h,
           result.focus.x, result.focus.y, result.focus.w, result.focus.h);

    nxl_stream_reset(stream);
    CHECK(nxl_stream_tick(stream, frame, 3, NULL, &result, &job) == 1);
    CHECK(nxl_stream_work(&job, snapshot, coarse_fixture, NULL, refine_fixture, NULL,
                           NULL, NULL, 1.6f, &reply) == 0);
    nxl_stream_reset(stream);
    CHECK(nxl_stream_tick(stream, frame, 4, &reply, &result, &job) == 1);
    CHECK(result.completion == VIEW_REPLY_STALE && job.kind == VIEW_JOB_WIDE);
    nxl_stream_close(stream);
    return 0;
}
