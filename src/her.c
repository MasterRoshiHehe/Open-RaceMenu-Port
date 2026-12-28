/* her.c: the character while the menu is open.
 *
 * Protection: ENTITY::SET_ENTITY_INVINCIBLE, taken back when the menu closes, also when its script has stopped.
 * (PLAYER::SET_PLAYER_INVINCIBLE is something else in Leonida: it forces the fighting pose.)
 *
 * Moves: dances are scenarios of the game. Walking and running is the game's own walk to a place far ahead. To stay
 * in front of the camera she is held in place: frozen; if her legs do not move then, put back on every frame; if they
 * do not move then either, she really walks and is put back after a while. What works is kept for the next time.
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
#define N_SCENARIO             0xEDD6EAB0ADB4ABC9ull /* (ped, u32, ms, enter, u32, heading, b) */
#define N_SCENARIO_AT           0xCB50C32EB2E09E03ull /* (ped, u32, vec3, heading, ms, sit, put there, u32, f32, b) */
#define N_IN_SCENARIO          0x7D37D33C55ECA06Bull /* (ped, b) -> b */
#define N_GO                   0xB0E190742894A84Bull /* (ped, 80 bytes) */

typedef struct { uint64_t lo, hi; } ent_t;
typedef struct { float x, y, z; } v3;
enum { STILL, DANCE, WALK };
enum { FROZEN = 1, PUT_BACK, REALLY };

static const vise_host_api_v1 *g_host;
static void (*g_log)(const char *);
void (*her_says)(const char *);

static struct {
    ent_t safe;                     /* who cannot be hurt now */
    ULONGLONG again;
    int mode, way, known, told, second;
    uint32_t scenario;
    ent_t ped;                      /* who moves */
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
    char b[200];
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

static void stop_move(int freeze)
{
    if (h.mode == STILL) return;
    h.mode = STILL;
    if (!there(h.ped)) return;
    clear_tasks(h.ped);
    if (apart(where(h.ped), h.at) > 0.25f) put(h.ped, h.at);
    turn(h.ped, h.heading);
    on_off(N_FREEZE, h.ped, freeze);
}

void her_move(const char *what)
{
    ent_t p;
    unsigned long scenario = what[0] == '0' ? strtoul(what, NULL, 16) : 0;
    float ratio = !strcmp(what, "walk") ? 1 : !strcmp(what, "run") ? 2 : !strcmp(what, "sprint") ? 3 : 0;
    if (!g_host) return;
    if (!scenario && ratio == 0) { stop_move(1); return; }
    p = player();
    if (!there(p)) return;
    if (h.mode == STILL || !same(p, h.ped)) {
        h.ped = p;
        h.at = where(p);
        h.heading = heading(p);
    } else {
        clear_tasks(p);
        if (apart(where(p), h.at) > 0.25f) put(p, h.at);
        turn(p, h.heading);
    }
    h.told = h.second = 0;
    h.scenario = (uint32_t)scenario;
    if (scenario) {
        call_t k;
        h.mode = DANCE;
        on_off(N_FREEZE, p, 0);
        clear_tasks(p);
        begin(&k);
        e(&k, p); u(&k, (uint32_t)scenario); u(&k, (uint32_t)-1); u(&k, 1); u(&k, 0); f(&k, h.heading); u(&k, 0);
        go(&k, N_SCENARIO);
        h.since = GetTickCount64();
        say("move 0x%08lX%s", scenario, k.ok ? "" : ": the game did not take it");
        return;
    }
    h.mode = WALK;
    h.ratio = ratio;
    start_way(h.known ? h.known : FROZEN);
    say("move %s, way %d", what, h.way);
}

void her_look(const char *t, size_t len)
{
    char line[96];
    size_t i = 0, n;
    h.looks = 0;
    while (i < len) {
        for (n = 0; i + n < len && t[i + n] != '\n'; n++) { }
        if (n < sizeof line) {
            v3 p;
            char name[16];
            memcpy(line, t + i, n);
            line[n] = 0;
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
    if (h.known || t < 900) return;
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
    if (h.mode != STILL && !same(p, h.ped)) { h.mode = STILL; return; }
    if (h.mode == WALK) walking(now);
    if (h.mode == DANCE && !h.told && now - h.since > 2000) {
        call_t k;
        begin(&k); e(&k, p); u(&k, 0);
        if (!go(&k, N_IN_SCENARIO) || k.c.returns[0] & 0xFF) {
            h.told = 1;
            say("the dance goes, way %d", h.second + 1);
        } else if (!h.second) {     /* the other native for it: at a place, and she is put there */
            h.second = 1;
            h.since = now;
            clear_tasks(p);
            begin(&k);
            e(&k, p); u(&k, h.scenario); v(&k, h.at); f(&k, h.heading); u(&k, (uint32_t)-1); u(&k, 0); u(&k, 1); u(&k, 0); f(&k, -1); u(&k, 0);
            go(&k, N_SCENARIO_AT);
        } else {
            h.told = 1;
            say("the dance did not start either way");
            if (her_says) her_says("This one does not start here. Try another, or a place with more room.");
        }
    }
}

void her_bind(const vise_host_api_v1 *host, void (*log)(const char *)) { g_host = host; g_log = log; }
