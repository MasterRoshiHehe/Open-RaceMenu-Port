/* her.c: the character while the menu is open.
 *
 * Protection: ENTITY::SET_ENTITY_INVINCIBLE, taken back when the menu closes, also when its script has stopped.
 * (PLAYER::SET_PLAYER_INVINCIBLE is something else in Leonida: it forces the fighting pose.)
 *
 * Moves: dances are scenarios of the game, or, where a scenario does not start, its clip; gestures are clips of the
 * game (a dictionary and a clip in it, played over and over). Walking and running is the game's own walk to a place far ahead. To stay
 * in front of the camera she is held in place: frozen; if her legs do not move then, put back on every frame; if they
 * do not move then either, she really walks and is put back after a while. What works is kept for the next time.
 *
 * At a wardrobe the game shows a copy of the player (vi_body says which, in the look). The moves are the copy's then.
 * Nobody knows how the game holds it in its place, so it is frozen for every move and stays so. The game makes a new
 * one now and then, and gives it moves of its own: what was chosen starts again then. The protection is the player's.
 */
#define WIN32_LEAN_AND_MEAN
#include "her.h"
#include <windows.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define N_PLAYER_PED_ID        0x6471F11FF69D8A77ull /* () -> ped */
#define N_INVINCIBLE           0x3BD903475A3C78C9ull /* (entity, on) */
#define N_EXISTS               0xD1F0E9882BD42914ull /* (entity) -> b */
#define N_COORDS               0x6C660BB25792A0F9ull /* (entity, b) -> vec3 */
#define N_SET_COORDS           0x53E25C7ADC65CCAEull /* (entity, vec3, b, b, b, f32) */
#define N_HEADING              0x91D0AAF83DCF226Aull /* (entity) -> f32, radians */
#define N_SET_HEADING          0xBA3B9AE430D463F9ull /* (entity, f32) */
#define N_FREEZE               0x294E68AB82610485ull /* (entity, on) */
#define N_CLEAR_TASKS          0x834CDF67555CB075ull /* (ped, b, b), at once */
#define N_SCENARIO_AT           0xCB50C32EB2E09E03ull /* (ped, u32, vec3, heading, ms, sit, put there, u32, f32, b) */
#define N_IN_SCENARIO          0x7D37D33C55ECA06Bull /* (ped, b) -> b */
#define N_GO                   0xB0E190742894A84Bull /* (ped, 80 bytes) */
#define N_DICT_THERE           0xF280EAF2AC80BB34ull /* (u32) -> b: the game has such a dictionary of clips */
#define N_DICT_LOAD            0xCDE06B4B579D5D52ull /* (u32) */
#define N_DICT_LOADED          0xFF64BF35D8009017ull /* (u32) -> b */
#define N_DICT_FREE            0xAC5CC2B9B89CEBAFull /* (u32) */
#define N_CLIP                 0xB818030E885E113Aull /* (entity, block of 0x90 bytes) */
#define N_MOOD                 0x59791CA11BEAE9E6ull /* (ped, u32, 4): of the face */
#define N_MOOD_OFF             0xCFD4D778F92C407Cull /* (ped) */
#define N_CLIP_AT              0x61D7758C9D8ADFC7ull /* (entity, dictionary, clip) -> f32, 0 to 1: where in the clip */
#define N_IN_CLIP              0x593B6EB7211B62A3ull /* (entity, dictionary, clip, 1) -> b */

typedef struct { uint64_t lo, hi; } ent_t;
typedef struct { float x, y, z; } v3;
enum { STILL, DANCE, WALK, CLIP, FACE };
enum { LOADING, STARTED, GOES, FAILED }; /* a clip */
enum { FROZEN = 1, PUT_BACK, REALLY };

static const vise_host_api_v1 *g_host;
static void (*g_log)(const char *);
void (*her_says)(const char *);
void (*her_tried)(const char *, const char *);
void (*her_at)(const char *, float);

static struct {
    ent_t safe;                     /* who cannot be hurt now */
    ULONGLONG again;
    int mode, way, known, told, tries;
    uint32_t scenario;
    uint32_t dict, clip, held;      /* held: the dictionary that was asked for */
    int step;                       /* of the clip */
    int hold;                       /* a clip that walks: 0 not known, 1 she is held in place, 2 she goes, and starts again */
    char name[200];
    ent_t ped;                      /* who moves */
    ent_t copy;                     /* of the player, at a wardrobe; {0, 0} with `shop` until there is one */
    int shop;
    char asked[320];                /* the move that goes on with the next copy */
    float ratio, heading;
    v3 at, last;                    /* where she stood, and where she was a moment ago */
    ULONGLONG since, moved;
    float least, most;              /* of one foot before the other, along her way */
    int feet;
    v3 body, left, right;
    int looks;                      /* bits: body, left foot, right foot */
} h;

static void say(const char *fmt, ...)
{
    char b[400];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(b, sizeof b, fmt, ap);
    va_end(ap);
    if (g_log) g_log(b);
}

/* Calls a native. */
typedef struct { vise_native_ctx_v1 c; int ok; } call_t;
static void begin(call_t *k) { memset(k, 0, sizeof *k); k->c.size = sizeof k->c; }
static void u(call_t *k, uint64_t v) { k->c.args[k->c.arg_count++] = v; }
static void f(call_t *k, float v) { uint32_t b; memcpy(&b, &v, 4); u(k, b); }
static void e(call_t *k, ent_t v) { u(k, v.lo); u(k, v.hi); }
static void v(call_t *k, v3 p) { uint32_t b[4] = { 0, 0, 0, 0 }; memcpy(b, &p, 12); u(k, b[0] | (uint64_t)b[1] << 32); u(k, b[2]); }
static int go(call_t *k, uint64_t hash) { return k->ok = g_host->invoke_native(g_host->ctx, hash, &k->c) == VISE_OK; }

static ent_t player(void)
{
    call_t k;
    ent_t none = { 0, 0 }, p;
    begin(&k);
    if (!go(&k, N_PLAYER_PED_ID) || k.c.return_count < 2) return none;
    p.lo = k.c.returns[0]; p.hi = k.c.returns[1];
    return p;
}
static int same(ent_t a, ent_t b) { return a.lo == b.lo && a.hi == b.hi; }
static int is_copy(ent_t p) { return h.shop && same(p, h.copy); }
static int there(ent_t p)
{
    call_t k;
    if (!p.lo && !p.hi) return 0;
    begin(&k); e(&k, p);
    return go(&k, N_EXISTS) && k.c.returns[0] & 0xFF;
}
static void on_off(uint64_t hash, ent_t p, int on) { call_t k; begin(&k); e(&k, p); u(&k, on != 0); go(&k, hash); }
static v3 where(ent_t p)
{
    call_t k;
    v3 r = { 0, 0, 0 };
    uint32_t b[4];
    begin(&k); e(&k, p); u(&k, 1);
    if (go(&k, N_COORDS) && k.c.return_count >= 2) { memcpy(b, k.c.returns, 16); memcpy(&r, b, 12); }
    return r;
}
static float heading(ent_t p) { call_t k; float r = 0; begin(&k); e(&k, p); if (go(&k, N_HEADING)) memcpy(&r, k.c.returns, 4); return r; }
static void put(ent_t p, v3 at) { call_t k; begin(&k); e(&k, p); v(&k, at); u(&k, 0); u(&k, 0); u(&k, 0); f(&k, 0); go(&k, N_SET_COORDS); }
static void turn(ent_t p, float to) { call_t k; begin(&k); e(&k, p); f(&k, to); go(&k, N_SET_HEADING); }
static void clear_tasks(ent_t p) { call_t k; begin(&k); e(&k, p); u(&k, 0); u(&k, 0); go(&k, N_CLEAR_TASKS); }
static float apart(v3 a, v3 b) { return hypotf(a.x - b.x, a.y - b.y); }

/* The game's walk: a block of 80 bytes, by value. */
static void walk_on(void)
{
    struct { float x, y, z, zero, ratio; int32_t ms; uint32_t stop; float slide, heading; uint32_t rest[11]; } go_to;
    call_t k;
    _Static_assert(sizeof go_to == 80, "the game reads 80 bytes");
    memset(&go_to, 0, sizeof go_to);
    go_to.x = h.at.x - sinf(h.heading) * 400;
    go_to.y = h.at.y + cosf(h.heading) * 400;
    go_to.z = h.at.z;
    go_to.ratio = h.ratio;
    go_to.ms = -1;                  /* no end; 0 would do nothing at all */
    go_to.heading = 40000;          /* any */
    begin(&k);
    e(&k, h.ped);
    memcpy(&k.c.args[k.c.arg_count], &go_to, sizeof go_to);
    k.c.arg_count += 10;
    go(&k, N_GO);
}

static void start_way(int way)
{
    h.way = way;
    clear_tasks(h.ped);
    put(h.ped, h.at);
    turn(h.ped, h.heading);
    on_off(N_FREEZE, h.ped, way == FROZEN);
    walk_on();
    h.since = h.moved = GetTickCount64();
    h.last = h.at;
    h.feet = 0;
}

static void hash_call(uint64_t native, uint32_t x) { call_t k; begin(&k); u(&k, x); go(&k, native); }
static int hash_asks(uint64_t native, uint32_t x) { call_t k; begin(&k); u(&k, x); return go(&k, native) && k.c.return_count && k.c.returns[0] & 0xFF; }

static void let_go(void)
{
    if (h.held) hash_call(N_DICT_FREE, h.held);
    h.held = 0;
}

static void tried(const char *how) { if (her_tried) her_tried(h.name, how); }

static void mood_off(void)
{
    call_t k;
    if (h.mode != FACE || !there(h.ped)) return;
    begin(&k); e(&k, h.ped);
    go(&k, N_MOOD_OFF);
}

static void start_dance(void)
{
    call_t k;
    h.tries++;
    h.since = GetTickCount64();
    /* At a place, and she is put there. The native without a place started none in the game. */
    begin(&k);
    e(&k, h.ped); u(&k, h.scenario); v(&k, h.at); f(&k, h.heading); u(&k, (uint32_t)-1); u(&k, 0); u(&k, 1); u(&k, 0); f(&k, -1); u(&k, 0);
    go(&k, N_SCENARIO_AT);
}

static void start_clip(void)
{
    h.mode = CLIP;
    h.step = LOADING;
    h.since = GetTickCount64();
    if (!hash_asks(N_DICT_THERE, h.dict)) {
        h.step = FAILED;
        say("%s: the game has no such clips (%08X)", h.name, h.dict);
        tried("missing");
        if (her_says) her_says("The game has no such animation for this character.");
        return;
    }
    h.held = h.dict;
    hash_call(N_DICT_LOAD, h.dict);
}

/* The clip itself, once its dictionary is there. */
static void play_clip(void)
{
    static _Alignas(16) unsigned char room[8 + 0x90];
    uint32_t *w = (uint32_t *)(room + 8); /* 8 past 16, as the game's scripts have it; the game reads 0x90 bytes */
    float one = 1, blend = 0.3f, none = -1;
    call_t k;
    memset(room, 0, sizeof room);
    w[2] = h.dict;
    w[3] = h.clip;
    memcpy(&w[5], &one, 4);         /* speed */
    memcpy(&w[6], &one, 4);         /* weight */
    memcpy(&w[8], &blend, 4);
    memcpy(&w[9], &blend, 4);
    w[10] = (uint32_t)-1;           /* no end */
    w[14] = 1;                      /* over and over */
    memcpy(&w[20], &none, 4);
    begin(&k);
    e(&k, h.ped);
    u(&k, (uint64_t)(uintptr_t)w);
    go(&k, N_CLIP);
}

static int in_clip(void)
{
    call_t k;
    begin(&k); e(&k, h.ped); u(&k, h.dict); u(&k, h.clip); u(&k, 1);
    return go(&k, N_IN_CLIP) && k.c.return_count && k.c.returns[0] & 0xFF;
}

/* Where in the clip she is, for the menu's timer: the game's own position, each picture. -1: the game did not say. */
static void tell_at(void)
{
    call_t k;
    float at = -1;
    if (!her_at || h.mode != CLIP || (h.step != STARTED && h.step != GOES) || !strchr(h.name, '/') || !in_clip()) return;
    begin(&k); e(&k, h.ped); u(&k, h.dict); u(&k, h.clip);
    if (go(&k, N_CLIP_AT) && k.c.return_count) memcpy(&at, k.c.returns, 4);
    her_at(h.name, at);
}

/* The clip once more, from where she stood. Putting her back ends a clip in the game, so it always starts again after it. */
static void clip_again(int hold, ULONGLONG now)
{
    if (hold != h.hold) say("%s: %s", h.name, hold == 1 ? "it walks, she is held in place" : "it does not go in place, she walks and starts again");
    h.hold = hold;
    clear_tasks(h.ped);
    put(h.ped, h.at);
    turn(h.ped, h.heading);
    on_off(N_FREEZE, h.ped, hold == 1);
    h.step = LOADING;
    h.since = now;
}

static void clipping(ULONGLONG now)
{
    ULONGLONG t = now - h.since;
    if (h.step == LOADING) {
        if (hash_asks(N_DICT_LOADED, h.dict)) {
            play_clip();
            h.step = STARTED;
            h.since = now;
        } else if (t > 6000) {
            h.step = FAILED;
            say("%s: its clips did not load", h.name);
            tried("not loaded");
            if (her_says) her_says("This one did not load. Try it again.");
        }
    } else if (h.step == STARTED) {
        if (in_clip()) {
            h.step = GOES;
            h.since = now;
            if (h.hold < 2 || !h.told) say("%s goes (clip %08X of %08X)", h.name, h.clip, h.dict);
            h.told = h.hold == 2;
            tried("plays");
        } else if (t > 1500 && h.hold == 1) clip_again(2, now);
        else if (t > 1500) {
            h.step = FAILED;
            say("%s: the clip did not start", h.name);
            tried("no start");
            if (her_says) her_says("This one does not start here. Try another, or a place with more room.");
        }
    } else if (h.step == GOES && is_copy(h.ped)) {
        if (t > 1000) {             /* the wardrobe has moves of its own for it */
            h.since = now;
            if (!in_clip()) play_clip();
        }
    } else if (h.step == GOES) {    /* some take a step, or walk: the clip itself moves her */
        if (apart(where(h.ped), h.at) > (h.hold == 2 ? 8 : 0.4f)) clip_again(h.hold < 2 ? h.hold + 1 : 2, now);
        else if (t > 1000) {
            h.since = now;
            if (!in_clip()) clip_again(h.hold == 1 ? 2 : h.hold, now);
        }
    }
}

static void stop_move(int freeze)
{
    if (h.mode == STILL) return;
    if (h.mode != WALK) say("%s ends", h.name);
    mood_off();
    h.mode = STILL;
    if (!there(h.ped)) { let_go(); return; }
    clear_tasks(h.ped);
    if (apart(where(h.ped), h.at) > 0.25f) put(h.ped, h.at);
    turn(h.ped, h.heading);
    on_off(N_FREEZE, h.ped, freeze || is_copy(h.ped));
    let_go();
}

void her_move(const char *what)
{
    ent_t p;
    unsigned int scenario = 0, dict = 0, clip = 0, mood = 0;
    int moves = sscanf(what, "0x%x %x %x", &scenario, &dict, &clip); /* 0 for a scenario that is none: only the clip */
    const char *name = strrchr(what, '\t');
    float ratio = !strcmp(what, "walk") ? 1 : !strcmp(what, "run") ? 2 : !strcmp(what, "sprint") ? 3 : 0;
    if (!g_host) return;
    if (sscanf(what, "face %x", &mood) != 1) mood = 0;
    if (moves < 3 || !clip) dict = clip = 0;
    if (!scenario && !clip && !mood && ratio == 0) { h.asked[0] = 0; stop_move(1); return; }
    if (what != h.asked) snprintf(h.asked, sizeof h.asked, "%s", what);
    p = h.shop ? h.copy : player();
    if (!there(p)) {                /* a copy may still come */
        if (h.shop) say("the wardrobe does not show anyone yet");
        return;
    }
    if (h.mode == STILL || !same(p, h.ped)) {
        h.ped = p;
        h.at = where(p);
        h.heading = heading(p);
    } else {
        mood_off();
        clear_tasks(p);
        if (apart(where(p), h.at) > 0.25f) put(p, h.at);
        turn(p, h.heading);
        let_go();
    }
    h.told = h.tries = h.hold = 0;
    h.scenario = scenario;
    h.dict = dict;
    h.clip = clip;
    snprintf(h.name, sizeof h.name, "%s", name ? name + 1 : what);
    if (mood) {
        call_t k;
        h.mode = FACE;
        on_off(N_FREEZE, p, 1);
        begin(&k); e(&k, p); u(&k, mood); u(&k, 4);
        if (go(&k, N_MOOD)) { say("%s shown (mood %08X)", h.name, mood); tried("shown"); }
        else { say("%s: the mood was not taken", h.name); tried("no start"); }
        return;
    }
    if (scenario || clip) {
        on_off(N_FREEZE, p, is_copy(p));
        clear_tasks(p);
        say("%s asked for%s", h.name, is_copy(p) ? ", at the wardrobe" : "");
        if (scenario) { h.mode = DANCE; start_dance(); }
        else start_clip();
        return;
    }
    h.mode = WALK;
    h.ratio = ratio;
    start_way(h.known && !is_copy(p) ? h.known : FROZEN);
    say("move %s, way %d%s", what, h.way, is_copy(p) ? ", at the wardrobe" : "");
}

void her_look(const char *t, size_t len)
{
    char line[96];
    size_t i = 0, n;
    h.looks = h.shop = 0;
    while (i < len) {
        for (n = 0; i + n < len && t[i + n] != '\n'; n++) { }
        if (n < sizeof line) {
            v3 p;
            char name[16];
            memcpy(line, t + i, n);
            line[n] = 0;
            {
                unsigned long long lo, hi;
                if (sscanf(line, "id\t%llx\t%llx", &lo, &hi) == 2) { h.copy.lo = lo; h.copy.hi = hi; h.shop = 1; }
            }
            if (sscanf(line, "%15s %f %f %f", name, &p.x, &p.y, &p.z) == 4) {
                if (!strcmp(name, "body")) { h.body = p; h.looks |= 1; }
                if (!strcmp(name, "lfoot")) { h.left = p; h.looks |= 2; }
                if (!strcmp(name, "rfoot")) { h.right = p; h.looks |= 4; }
                if (!strcmp(name, "other")) h.looks |= 8; /* that is somebody else */
            }
        }
        i += n + 1;
    }
}

static void walking(ULONGLONG now)
{
    ULONGLONG t = now - h.since;
    v3 at = where(h.ped);
    float gone = apart(at, h.at);
    if (h.way == PUT_BACK) put(h.ped, h.at);
    if (h.way == REALLY) {
        if (apart(at, h.last) > 0.5f) { h.last = at; h.moved = now; }
        /* Far enough, or something is in the way. */
        if (gone > 25 || (now - h.moved > 1500 && gone > 1)) { put(h.ped, h.at); turn(h.ped, h.heading); walk_on(); h.last = h.at; h.moved = now; }
        return;
    }
    if (is_copy(h.ped) || h.known || t < 900) return;
    if ((h.looks & 14) == 6) {
        float s = (h.right.y - h.left.y) * cosf(h.heading) - (h.right.x - h.left.x) * sinf(h.heading);
        if (!h.feet || s < h.least) h.least = s;
        if (!h.feet || s > h.most) h.most = s;
        h.feet++;
    }
    if (t < 2400) return;
    {
        float stride = h.feet > 5 ? h.most - h.least : 0;
        int good = stride > 0.25f && (h.way == PUT_BACK || gone < 1);
        say("walking, way %d: a foot goes %.2f m, she went %.1f m: %s", h.way, stride, gone, good ? "good" : "no");
        if (good) h.known = h.way;
        else {
            start_way(h.way + 1);
            if (h.way == REALLY) h.known = REALLY;
        }
    }
}

void her_tick(int open)
{
    ULONGLONG now = GetTickCount64();
    ent_t p;
    if (!g_host) return;
    if (!open) {
        stop_move(0);
        h.asked[0] = 0;
        if (h.safe.lo || h.safe.hi) {
            if (there(h.safe)) on_off(N_INVINCIBLE, h.safe, 0);
            memset(&h.safe, 0, sizeof h.safe);
            say("protection off");
        }
        return;
    }
    p = player();
    if (!p.lo && !p.hi) return;
    if (!same(p, h.safe)) {
        if (there(h.safe)) on_off(N_INVINCIBLE, h.safe, 0);
        else if (!h.safe.lo && !h.safe.hi) say("protection on");
        h.safe = p;
        h.again = 0;
    }
    if (now >= h.again) {           /* now and then again: a script of the game may take it back */
        h.again = now + 1000;
        on_off(N_INVINCIBLE, p, 1);
    }
    if (h.shop) {
        if (h.asked[0] && !same(h.copy, h.ped) && there(h.copy)) { h.mode = STILL; let_go(); her_move(h.asked); return; }
        p = h.copy;
    }
    if (h.mode != STILL && !same(p, h.ped)) { h.mode = STILL; let_go(); return; }
    if (h.mode == WALK) walking(now);
    if (h.mode == CLIP) { clipping(now); tell_at(); }
    if (h.mode == DANCE && h.told == 2 && is_copy(p) && now - h.since > 1000) { /* as with clips */
        call_t k;
        h.since = now;
        begin(&k); e(&k, p); u(&k, 0);
        if (h.tries < 20 && go(&k, N_IN_SCENARIO) && !(k.c.returns[0] & 0xFF)) start_dance();
    }
    if (h.mode == DANCE && !h.told && now - h.since > 2000) {
        call_t k;
        begin(&k); e(&k, p); u(&k, 0);
        if (!go(&k, N_IN_SCENARIO) || k.c.returns[0] & 0xFF) {
            h.told = 2;
            h.since = now;
            say("%s goes (scenario %08X, try %d)", h.name, h.scenario, h.tries);
            tried("plays");
        } else if (h.tries < 2) {   /* the first time only loads it, at times */
            clear_tasks(p);
            start_dance();
        } else if (h.clip) {
            clear_tasks(p);
            start_clip();
        } else {
            h.told = 1;
            say("%s: the scenario did not start", h.name);
            tried("no start");
            if (her_says) her_says("This one does not start here. Try another, or a place with more room.");
        }
    }
}

int her_has_dict(unsigned int hash) { return !g_host || hash_asks(N_DICT_THERE, hash); }

void her_bind(const vise_host_api_v1 *host, void (*log)(const char *)) { g_host = host; g_log = log; }
