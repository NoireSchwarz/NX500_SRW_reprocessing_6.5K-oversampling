/* SPDX-License-Identifier: AGPL-3.0-only */
/* Single translation unit for the offline runner and host adapter. */
#include "acquire.c"
#include "async_follow.h"

enum { DEFAULT_WIDE_INTERVAL = 6, ACQUIRE_MAX_AGE = 6, REFRESH_MAX_AGE = 4, WEAK_FRAME_LIMIT = 3,
       STOCK_FACE_LIMIT = 10 };

struct view_stream {
    struct view_tracker track;
    struct view_job pending;
    struct aim_box seeds[VIEW_TRIES];
    uint64_t frame, captured, next_wide, last_confirmation, same_subject_until, ticket;
    uint32_t epoch;
    unsigned wide_interval;
    int started, seed_count, next_seed, misses;
    uint8_t snapshot[VIEW_BYTES];
};

ACQ_API int nxl_primary_index(const struct view *boxes, int count)
{
    if (count < 1 || count > STOCK_FACE_LIMIT) return -1;
    int distance[STOCK_FACE_LIMIT], area[STOCK_FACE_LIMIT];
    for (int i = 0; i < count; ++i) {
        struct view b = boxes[i];
        int x = b.x + b.w / 2 - VIEW_W / 2;
        int y = b.y + b.h / 2 - VIEW_H / 2;
        distance[i] = x * x + y * y;
        area[i] = b.w * b.h;
    }
    int best = 0, best_score = 0;
    for (int i = 0; i < count; ++i) {
        int centre_rank = 1, area_rank = 1;
        for (int j = 0; j < count; ++j) {
            centre_rank += distance[j] > distance[i] || (distance[j] == distance[i] && j < i);
            area_rank += area[j] < area[i] || (area[j] == area[i] && j > i);
        }
        int score = 2 * centre_rank + area_rank;
        if (score > best_score) {
            best = i;
            best_score = score;
        }
    }
    return best;
}

#ifdef NXL_RANK_ALL_PROPOSALS
static int select_candidates(struct aim_box boxes[VIEW_BOXES], int count, struct aim_box seeds[VIEW_TRIES])
{
    int distinct = 0;
    for (int i = 0; i < count; ++i) {
        int j = 0;
        while (j < distinct && overlap(boxes[i], boxes[j]) < .52f) ++j;
        if (j == distinct) boxes[distinct++] = boxes[i];
    }
    if (!distinct) return 0;

    /* Rank all distinct proposals in native coordinates. Cap the area bonus
       and leave oversized, weaker regions at their detector score. */
    const float top_score = boxes[0].score;
    const float top_area = (boxes[0].r - boxes[0].x) * (boxes[0].b - boxes[0].y);
    float priority[VIEW_TRIES] = {-1.f, -1.f};
    for (int i = 0; i < distinct; ++i) {
        struct aim_box b = boxes[i];
        float area = (b.r - b.x) * (b.b - b.y);
        float score = b.score;
        if (area <= 4.f * top_area || score >= top_score) {
            float dx = middle_x(b) - VIEW_W * .5f;
            float dy = middle_y(b) - VIEW_H * .5f;
            float centre = fmaxf(0, 1 - (dx * dx + dy * dy) / (100.f * 100.f));
            float size = fminf(1, area / (.12f * VIEW_W * VIEW_H));
            score += .32f * centre + .04f * size;
        }
        if (score > priority[0]) {
            if (priority[0] >= 0) seeds[1] = seeds[0];
            priority[1] = priority[0];
            seeds[0] = b;
            priority[0] = score;
        } else if (score > priority[1]) {
            seeds[1] = b;
            priority[1] = score;
        }
    }
    /* A centre promotion leaves the strongest distinct proposal available if
       the extra verification fails. */
    if (distinct >= VIEW_TRIES && seeds[0].score < top_score)
        seeds[1] = boxes[0];
    return distinct >= VIEW_TRIES ? VIEW_TRIES : distinct;
}
#else
static int select_candidates(struct aim_box boxes[VIEW_BOXES], int count, struct aim_box seeds[VIEW_TRIES])
{
    count = distinct_seeds(boxes, count, seeds);
    /* Give comparable proposals the stock geometry ordering. A much larger
       low-score region is often background surrounding the stronger seed. */
    if (count != VIEW_TRIES || seeds[1].score < .80f * seeds[0].score) return count;
    struct view geometry[VIEW_TRIES];
    for (int i = 0; i < count; ++i) {
        struct aim_box b = seeds[i];
        int x = (int)lroundf(b.x), y = (int)lroundf(b.y);
        geometry[i] = (struct view){x, y, (int)lroundf(b.r) - x, (int)lroundf(b.b) - y};
    }
    if (geometry[1].w * geometry[1].h > 4 * geometry[0].w * geometry[0].h) return count;
    if (nxl_primary_index(geometry, count) == 1) {
        struct aim_box first = seeds[0];
        seeds[0] = seeds[1];
        seeds[1] = first;
    }
    return count;
}
#endif

ACQ_API struct view_stream *nxl_stream_open(unsigned wide_interval_frames)
{
    struct view_stream *state = calloc(1, sizeof(*state));
    if (state) state->wide_interval = wide_interval_frames ? wide_interval_frames : DEFAULT_WIDE_INTERVAL;
    return state;
}

ACQ_API void nxl_stream_close(struct view_stream *state) { free(state); }

ACQ_API void nxl_stream_reset(struct view_stream *state)
{
    /* A retired ticket still owns the buffer until its worker returns. */
    ++state->epoch;
    state->track = (struct view_tracker){0};
    state->started = state->seed_count = state->next_seed = state->misses = 0;
    state->next_wide = state->last_confirmation = state->same_subject_until = 0;
}

ACQ_API const uint8_t *nxl_stream_snapshot(const struct view_stream *state) { return state->snapshot; }

static void lose_target(struct view_stream *state)
{
    if (state->track.phase == VIEW_TRACK)
        state->same_subject_until = state->frame + REACQUIRE_SAME_SUBJECT;
    state->track.phase = VIEW_SEARCH;
    state->misses = state->seed_count = state->next_seed = 0;
}

static int apply_match(struct view_stream *state, const struct view_match *match,
                       const uint8_t *live, unsigned age, int refresh, float *quality)
{
    if (!refresh && state->same_subject_until > state->frame &&
        !matches_anchor(&state->track, state->snapshot, match)) return 0;
    if (refresh && match->subject.label != state->track.subject.label) return 0;
    struct view_tracker next = state->track;
    if (!anchor(&next, state->snapshot, match)) return 0;
    int px = 0, py = 0;
    int reach = restrict_int(12 + (int)age * 4, 12, 36);
    if (refresh) {
        px = restrict_int((int)lroundf(middle_x(state->track.target) - middle_x(next.target)), -reach, reach);
        py = restrict_int((int)lroundf(middle_y(state->track.target) - middle_y(next.target)), -reach, reach);
        reach = 12;
    } else {
        next.vx = next.vy = 0;
    }
    if (age && !track_motion(&next, live, px, py, reach, quality)) return 0;
    if (refresh) {
        next.vx = state->track.vx;
        next.vy = state->track.vy;
    }
    /* A delayed result was measured on the snapshot and verified on this frame. */
    next.phase = refresh || age ? VIEW_TRACK : VIEW_VERIFY;
    state->track = next;
    state->last_confirmation = state->frame;
    state->same_subject_until = 0;
    state->misses = state->seed_count = state->next_seed = 0;
    return 1;
}

static int consume(struct view_stream *state, const struct view_reply *reply,
                   const uint8_t *live, float *quality)
{
    const struct view_job done = state->pending;
    if (!done.ticket || reply->job.ticket != done.ticket || reply->job.frame != done.frame ||
        reply->job.epoch != done.epoch || reply->job.kind != done.kind) return VIEW_REPLY_IGNORED;
    state->pending = (struct view_job){0};
    if (done.epoch != state->epoch) return VIEW_REPLY_STALE;
    int refresh = done.kind == VIEW_JOB_REFRESH;
    uint64_t age = state->frame - done.frame;
    if (age > (refresh ? REFRESH_MAX_AGE : ACQUIRE_MAX_AGE) || (refresh && state->track.phase == VIEW_SEARCH)) {
        state->seed_count = state->next_seed = 0;
        return VIEW_REPLY_STALE;
    }
    if (done.kind == VIEW_JOB_WIDE) {
        if (reply->status || reply->count <= 0 || reply->count > VIEW_TRIES) return VIEW_REPLY_MISS;
        state->seed_count = reply->count;
        memcpy(state->seeds, reply->seeds, (size_t)reply->count * sizeof(*state->seeds));
        return VIEW_REPLY_PROPOSALS;
    }
    if (!reply->status && apply_match(state, &reply->match, live, (unsigned)age, refresh, quality))
        return VIEW_REPLY_ACCEPTED;
    if (refresh) lose_target(state);
    return VIEW_REPLY_MISS;
}

static void capture(struct view_stream *state, const uint8_t *frame)
{
    state->seed_count = state->next_seed = 0;
    state->captured = state->frame;
    memcpy(state->snapshot, frame, sizeof(state->snapshot));
}

ACQ_API int nxl_stream_tick(struct view_stream *state, const uint8_t *frame, uint64_t sequence,
                             const struct view_reply *reply, struct view_observation *out,
                             struct view_job *job)
{
    *job = (struct view_job){0};
    *out = (struct view_observation){.subject = {.label = -1}};
    if (state->started && sequence <= state->frame) return -1;
    state->started = 1;
    state->frame = sequence;

    int reliable = 0;
    if (state->track.phase != VIEW_SEARCH) {
        reliable = track_motion(&state->track, frame, state->track.vx, state->track.vy, 12, &out->correlation);
        state->misses = reliable ? 0 : state->misses + 1;
        if (reliable) state->track.phase = VIEW_TRACK;
    }
    if (reply) {
        out->completion = consume(state, reply, frame, &out->correlation);
        if (out->completion == VIEW_REPLY_ACCEPTED) reliable = 1;
    }
    if (state->misses >= WEAK_FRAME_LIMIT) lose_target(state);
    out->phase = state->track.phase;
    if (reliable && out->phase == VIEW_TRACK) {
        out->has_focus = 1;
        out->focus = focus_on(state->track.target);
        out->subject = state->track.subject;
        out->subject.x = fmaxf(0, out->subject.x);
        out->subject.y = fmaxf(0, out->subject.y);
        out->subject.r = fminf(VIEW_W, out->subject.r);
        out->subject.b = fminf(VIEW_H, out->subject.b);
    }
    if (state->pending.ticket) return 0;

    if (state->track.phase == VIEW_SEARCH) {
        if (state->next_seed < state->seed_count && sequence - state->captured < ACQUIRE_MAX_AGE) {
            job->kind = VIEW_JOB_CANDIDATE;
            job->seed = state->seeds[state->next_seed++];
        } else if (sequence >= state->next_wide) {
            capture(state, frame);
            job->kind = VIEW_JOB_WIDE;
            state->next_wide = sequence + state->wide_interval;
        }
    } else if (!reliable || sequence - state->last_confirmation >= LOCAL_CONFIRM_EVERY) {
        capture(state, frame);
        job->kind = VIEW_JOB_REFRESH;
        job->seed = state->track.subject;
    }
    if (!job->kind) return 0;
    job->ticket = ++state->ticket;
    job->epoch = state->epoch;
    job->frame = state->captured;
    state->pending = *job;
    return 1;
}

ACQ_API int nxl_stream_work(const struct view_job *job, const uint8_t *snapshot,
                             view_detect search, void *wide, view_detect refine, void *local,
                             const float *search_scores, const float *refine_scores, float context,
                             struct view_reply *out)
{
    *out = (struct view_reply){.job = *job, .status = -1};
    if (job->kind == VIEW_JOB_WIDE) {
#ifdef NXL_CENTERED_COARSE_SEARCH
        /* All coarse passes, including reacquisition, use this window in native coordinates. */
        enum { SEARCH_W = (4 * VIEW_W + 2) / 5, SEARCH_H = (4 * VIEW_H + 2) / 5 };
        const struct view region = {(VIEW_W - SEARCH_W) / 2, (VIEW_H - SEARCH_H) / 2, SEARCH_W, SEARCH_H};
#else
        const struct view region = {0, 0, VIEW_W, VIEW_H};
#endif
        struct aim_box boxes[VIEW_BOXES];
        int count = search(wide, snapshot, &region, 0, search_scores, boxes, NULL);
        if (count < 0 || count > VIEW_BOXES) return -1;
        out->count = select_candidates(boxes, count, out->seeds);
        out->status = 0;
    } else if (job->kind == VIEW_JOB_CANDIDATE || job->kind == VIEW_JOB_REFRESH) {
        out->status = refine_candidate(refine, local, snapshot, job->seed, refine_scores,
                                       ADAPTIVE_FILTERED, context, &out->match, NULL);
    }
    return out->status;
}
