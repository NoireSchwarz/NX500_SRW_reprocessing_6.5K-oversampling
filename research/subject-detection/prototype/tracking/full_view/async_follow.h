/* SPDX-License-Identifier: AGPL-3.0-only */
#pragma once

#include "acquire.h"

enum view_job_kind { VIEW_JOB_NONE, VIEW_JOB_WIDE, VIEW_JOB_CANDIDATE, VIEW_JOB_REFRESH };
enum view_completion { VIEW_REPLY_NONE, VIEW_REPLY_PROPOSALS, VIEW_REPLY_ACCEPTED, VIEW_REPLY_MISS,
                       VIEW_REPLY_STALE, VIEW_REPLY_IGNORED };

struct view_job {
    uint64_t ticket, frame;
    uint32_t epoch;
    int kind;
    struct aim_box seed;
};

struct view_reply {
    struct view_job job;
    int status, count;
    struct aim_box seeds[VIEW_TRIES];
    struct view_match match;
};

struct view_observation {
    struct view focus;
    struct aim_box subject;
    float correlation;
    int phase, has_focus, completion;
};

struct view_stream;

/* Match SelectMainFace's geometry ordering on 1..10 native-coordinate boxes. */
ACQ_API int nxl_primary_index(const struct view *boxes, int count);

/* One owner calls tick/reset. A worker reads the borrowed snapshot and owns its
   models and reply. Keep the stream open until the worker has returned. */
ACQ_API struct view_stream *nxl_stream_open(unsigned wide_interval_frames);
ACQ_API void nxl_stream_close(struct view_stream *state);
ACQ_API void nxl_stream_reset(struct view_stream *state);
ACQ_API const uint8_t *nxl_stream_snapshot(const struct view_stream *state);

/* Returns 1 for a new job, 0 for no job and -1 for a repeated/older frame.
   Consume replies only on a newly accepted frame. Pass a negative job status
   with the same ticket if the dispatcher cannot schedule the offered job. */
ACQ_API int nxl_stream_tick(struct view_stream *state, const uint8_t *frame, uint64_t sequence,
                             const struct view_reply *reply, struct view_observation *out,
                             struct view_job *job);

ACQ_API int nxl_stream_work(const struct view_job *job, const uint8_t *snapshot,
                             view_detect search, void *wide, view_detect refine, void *local,
                             const float *search_scores, const float *refine_scores, float context,
                             struct view_reply *reply);
