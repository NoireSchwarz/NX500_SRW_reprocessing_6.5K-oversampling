/* SPDX-License-Identifier: AGPL-3.0-only */
#include "acquire.h"

#include <math.h>
#include <string.h>

#include "../luma_match.h"

static int restrict_int(int value, int low, int high)
{
    return value < low ? low : value > high ? high : value;
}

static float middle_x(struct aim_box box) { return (box.x + box.r) * .5f; }
static float middle_y(struct aim_box box) { return (box.y + box.b) * .5f; }

static int animal(int label) { return label >= 1 && label <= 3; }

static struct view centred(struct aim_box box, int w, int h)
{
    w = restrict_int(w, 2, VIEW_W);
    h = restrict_int(h, 2, VIEW_H);
    return (struct view){
        restrict_int((int)lroundf(middle_x(box) - w * .5f), 0, VIEW_W - w),
        restrict_int((int)lroundf(middle_y(box) - h * .5f), 0, VIEW_H - h), w, h
    };
}

static struct view focus_on(struct aim_box box)
{
    return centred(box, (int)fmaxf(VIEW_MIN_FOCUS, ceilf(box.r - box.x)),
                        (int)fmaxf(VIEW_MIN_FOCUS, ceilf(box.b - box.y)));
}

ACQ_API struct view nxl_zoom(const struct aim_box *seed, int fixed, float context)
{
    if (fixed) return centred(*seed, 192, 128);
    float width = seed->r - seed->x, height = seed->b - seed->y;
    /* Leave extra context for small, less tightly localized proposals. */
    float small = fminf(1.f, fmaxf(0.f, (96.f - fmaxf(width, height)) / 32.f));
    float w = (context + .8f * small) * fmaxf(width, height * 4.f / 3.f);
    w = fmaxf(96, w);
    return centred(*seed, (int)ceilf(w), (int)ceilf(w * .75f));
}

static float overlap(struct aim_box a, struct aim_box b)
{
    float intersection = fmaxf(0, fminf(a.r, b.r) - fmaxf(a.x, b.x)) *
                         fmaxf(0, fminf(a.b, b.b) - fmaxf(a.y, b.y));
    return intersection / fmaxf(1e-6f, (a.r-a.x)*(a.b-a.y) + (b.r-b.x)*(b.b-b.y) - intersection);
}

static int inside(struct aim_box body, struct aim_box part, float slack)
{
    float x = middle_x(part), y = middle_y(part);
    float dx = (body.r-body.x)*slack, dy = (body.b-body.y)*slack;
    return x >= body.x-dx && x <= body.r+dx && y >= body.y-dy && y <= body.b+dy;
}

static int touches_internal_edge(struct aim_box body, struct view view)
{
    return (view.x > 0 && body.x <= view.x + 2) ||
           (view.y > 0 && body.y <= view.y + 2) ||
           (view.x + view.w < VIEW_W && body.r >= view.x + view.w - 2) ||
           (view.y + view.h < VIEW_H && body.b >= view.y + view.h - 2);
}

static void confirm(struct view_match *match, const struct aim_box *boxes, int n)
{
    float best = 0.f;
    for (int i = 0; i < n; ++i) {
        struct aim_box b = boxes[i];
        float relation = overlap(b, match->seed);
        if (b.label < 0 || b.label >= 5 ||
            (match->seed.label >= 0 && b.label != match->seed.label) ||
            relation < .20f || touches_internal_edge(b, match->crop))
            continue;
        float score = b.score * (.5f + relation);
        if (score > best) {
            match->subject = b;
            match->confirmed = 1;
            best = score;
        }
    }
    if (!match->confirmed) return;
    int label = match->subject.label;
    for (int i = 0; animal(label) && i < n; ++i) {
        struct aim_box head = boxes[i];
        if (head.label == label + 4 && inside(match->subject, head, .10f) && head.score > match->head.score) {
            match->head = head;
            match->head_found = 1;
        }
    }
    match->focus = focus_on(match->head_found ? match->head : match->subject);
}

static int refine_candidate(view_detect refine, void *local, const uint8_t *frame, struct aim_box seed,
                            const float *scores, int mode, float context, struct view_match *match,
                            uint32_t *hash)
{
    memset(match, 0, sizeof(*match));
    match->seed = seed;
    match->crop = nxl_zoom(&seed, mode == FIXED_NEAREST, context);
    struct aim_box boxes[VIEW_BOXES];
    int count = refine(local, frame, &match->crop, mode == ADAPTIVE_FILTERED, scores, boxes, hash);
    if (count < 0 || count > VIEW_BOXES) return -1;
    confirm(match, boxes, count);
    return 0;
}

static int distinct_seeds(const struct aim_box *boxes, int count, struct aim_box seeds[VIEW_TRIES])
{
    int selected = 0;
    for (int i = 0; i < count && selected < VIEW_TRIES; ++i) {
        if (!selected || overlap(boxes[i], seeds[0]) < .36f)
            seeds[selected++] = boxes[i];
    }
    return selected;
}

ACQ_API int nxl_acquire(view_detect search, void *wide, view_detect refine, void *local,
                        const uint8_t *frame, const float *search_scores, const float *refine_scores,
                        int mode, float context, struct view_result *out)
{
    memset(out, 0, sizeof(*out));
    const struct view entire = {0, 0, VIEW_W, VIEW_H};
    out->count = search(wide, frame, &entire, 0, search_scores, out->boxes,
                        &out->model_hash[0]);
    if (out->count < 0 || out->count > VIEW_BOXES) return -1;
    if (mode == NO_REFINE) return 0;
    struct aim_box seeds[VIEW_TRIES];
    int count = distinct_seeds(out->boxes, out->count, seeds);
    for (int i = 0; i < count; ++i) {
        struct view_match *m = &out->matches[out->attempts++];
        if (refine_candidate(refine, local, frame, seeds[i], refine_scores, mode, context, m,
                             &out->model_hash[out->attempts]) != 0) return -1;
    }
    return 0;
}

ACQ_API uint32_t nxl_acquire_hash(const struct view_result *result)
{
    uint32_t hash = 2166136261u;
    for (int i = 0; i < VIEW_TRIES + 1; ++i)
        hash = (hash ^ result->model_hash[i]) * 16777619u;
    for (int i = 0; i < result->attempts; ++i) {
        const struct view_match *m = &result->matches[i];
        int data[] = {m->crop.x, m->crop.y, m->crop.w, m->crop.h, m->confirmed, m->subject.label,
                      m->head_found, m->focus.x, m->focus.y, m->focus.w, m->focus.h};
        for (unsigned k = 0; k < sizeof(data)/sizeof(*data); ++k)
            hash = (hash ^ (uint32_t)data[k]) * 16777619u;
    }
    return (hash ^ (uint32_t)result->count) * 16777619u;
}

enum { LOCAL_CONFIRM_EVERY = 10, REACQUIRE_SAME_SUBJECT = 12 };

struct view_tracker {
    enum view_phase phase;
    struct pattern pattern, body_pattern;
    struct aim_box subject, target;
    int vx, vy, since_confirm, reacquire;
};

ACQ_API struct view_tracker *nxl_follow_open(void)
{
    return calloc(1, sizeof(struct view_tracker));
}

ACQ_API void nxl_follow_close(struct view_tracker *state) { free(state); }

static int anchor(struct view_tracker *state, const uint8_t *frame, const struct view_match *match)
{
    if (!match->confirmed || (animal(match->subject.label) && !match->head_found)) return 0;
    struct aim_box target = match->head_found ? match->head : match->subject;
    struct pattern next = luma_pattern(frame, VIEW_W, VIEW_H, middle_x(target), middle_y(target),
                                       target.r - target.x, target.b - target.y);
    if (next.energy < T_N * T_N * 12) return 0;
    state->pattern = next;
    struct aim_box body = match->subject;
    state->body_pattern = luma_pattern(frame, VIEW_W, VIEW_H, middle_x(body), middle_y(body),
                                       body.r - body.x, body.b - body.y);
    state->subject = match->subject;
    state->target = target;
    state->since_confirm = 0;
    return 1;
}

static void move_box(struct aim_box *box, int dx, int dy)
{
    box->x += dx;
    box->r += dx;
    box->y += dy;
    box->b += dy;
}

static int track_motion(struct view_tracker *state, const uint8_t *frame,
                        int predict_x, int predict_y, int reach, float *quality)
{
    int x = state->pattern.x, y = state->pattern.y;
    *quality = luma_align(&state->pattern, frame, predict_x, predict_y, reach, &x, &y);
    int dx = x - state->pattern.x, dy = y - state->pattern.y;
    struct pattern *body = &state->body_pattern;
    int bx = restrict_int(body->x + dx, body->minx, body->maxx);
    int by = restrict_int(body->y + dy, body->miny, body->maxy);
    if (*quality < .64f ||
        (body->energy >= T_N * T_N * 12 && correlation(body, frame, bx, by) < .64f)) return 0;
    state->pattern.x = x;
    state->pattern.y = y;
    body->x = bx;
    body->y = by;
    move_box(&state->subject, dx, dy);
    move_box(&state->target, dx, dy);
    state->vx = restrict_int((state->vx + dx) / 2, -10, 10);
    state->vy = restrict_int((state->vy + dy) / 2, -10, 10);
    return 1;
}

static int matches_anchor(const struct view_tracker *state, const uint8_t *frame,
                          const struct view_match *match)
{
    if (!match->confirmed || match->subject.label != state->subject.label ||
        (animal(match->subject.label) && !match->head_found)) return 0;
    struct aim_box target = match->head_found ? match->head : match->subject;
    const struct pattern *ref = &state->pattern;
    int x = restrict_int((int)lroundf(middle_x(target)), ref->minx, ref->maxx);
    int y = restrict_int((int)lroundf(middle_y(target)), ref->miny, ref->maxy);
    return correlation(ref, frame, x, y) >= .50f;
}

ACQ_API int nxl_follow_step(struct view_tracker *state, view_detect search, void *wide,
                            view_detect refine, void *local, const uint8_t *frame,
                            const float *search_scores, const float *refine_scores,
                            float context, struct view_step *out)
{
    *out = (struct view_step){.phase = VIEW_SEARCH, .label = -1};
    if (state->phase == VIEW_SEARCH) {
        struct view_result candidates;
        int rc = nxl_acquire(search, wide, refine, local, frame, search_scores, refine_scores,
                             ADAPTIVE_FILTERED, context, &candidates);
        if (rc != 0) return rc;
        out->scans = 1;
        out->refines = candidates.attempts;
        for (int i = 0; i < candidates.attempts; ++i) {
            if (state->reacquire && !matches_anchor(state, frame, &candidates.matches[i])) continue;
            if (!anchor(state, frame, &candidates.matches[i])) continue;
            state->phase = VIEW_VERIFY;
            state->vx = state->vy = 0;
            state->reacquire = 0;
            break;
        }
        if (state->reacquire) --state->reacquire;
        out->phase = state->phase;
        return 0;
    }

    int reliable = track_motion(state, frame, state->vx, state->vy, 12, &out->correlation);

    if (!reliable || ++state->since_confirm >= LOCAL_CONFIRM_EVERY) {
        struct view_match match;
        if (refine_candidate(refine, local, frame, state->subject, refine_scores, ADAPTIVE_FILTERED,
                             context, &match, NULL) != 0) return -1;
        out->refines = 1;
        if (!anchor(state, frame, &match)) {
            if (state->phase == VIEW_TRACK) state->reacquire = REACQUIRE_SAME_SUBJECT;
            state->phase = VIEW_SEARCH;
            return 0;
        }
    }

    out->focus = focus_on(state->target);
    out->phase = state->phase = VIEW_TRACK;
    out->label = state->subject.label;
    out->has_focus = 1;
    return 0;
}
