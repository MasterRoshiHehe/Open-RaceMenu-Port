/* racemenu.asi: the wire between racemenu.luau and vi_body.asi (VISE native plugin, C).
 *
 * The menu is drawn by a Luau script, which cannot call another plugin. The
 * body, face and hair are changed by vi_body.asi, which is loaded through
 * ViceHook and cannot send VISE events. This plugin carries lines of text
 * between the two:
 *
 *   event "racemenu.cmd"   {"c":"step\ts12\t1\t1"}         -> racemenu_send
 *   racemenu_read          -> event "racemenu.state" / "racemenu.list" / "racemenu.look"
 *                             {"n":number,"i":part,"of":parts,"t":text}
 *
 * No game hooks, no memory writes, no natives.
 */
#define WIN32_LEAN_AND_MEAN
#define PSAPI_VERSION 2
#include <windows.h>
#include <psapi.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "vise.h"

#define RM_VERSION "0.1.0"
#define WIRE_VERSION 1
#define PART 20000    /* text bytes per event; escaped it stays below VISE's 32768 */
#define MOST 1000000  /* a text longer than this is a mistake */

typedef unsigned int (*fn_version)(void);
typedef void (*fn_send)(const unsigned char *text, size_t len);
typedef size_t (*fn_read)(unsigned int what, unsigned int *seen, unsigned char *out, size_t room);

static const vise_host_api_v1 *g_host;
static vise_handle_t g_tick, g_sub;
static fn_send g_send;
static fn_read g_read;
static int g_wrong;          /* vi_body is there, but its interface is another one */
static double g_wait;
static unsigned int g_seen[3];
static unsigned char *g_buf;
static size_t g_room;

static void logf_(vise_log_level_t lvl, const char *fmt, ...)
{
    char buf[400];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    if (n < 0) return;
    if (n >= (int)sizeof buf) n = (int)sizeof buf - 1;
    vise_str_view_t v = { buf, (size_t)n };
    g_host->log(g_host->ctx, lvl, v);
}

/* The loader may give the file another name, so it is known by its exports. */
static void find_vi_body(void)
{
    HMODULE mods[1024];
    DWORD need = 0, i;
    if (!EnumProcessModules(GetCurrentProcess(), mods, sizeof mods, &need)) return;
    if (need > sizeof mods) need = sizeof mods;
    for (i = 0; i < need / sizeof mods[0]; i++) {
        fn_version version = (fn_version)(void *)GetProcAddress(mods[i], "racemenu_version");
        if (!version) continue;
        if (version() != WIRE_VERSION) {
            if (!g_wrong) logf_(VISE_LOG_ERROR, "racemenu: vi_body.asi speaks version %u, this is %u", version(), WIRE_VERSION);
            g_wrong = 1;
            return;
        }
        g_send = (fn_send)(void *)GetProcAddress(mods[i], "racemenu_send");
        g_read = (fn_read)(void *)GetProcAddress(mods[i], "racemenu_read");
        if (!g_send || !g_read) { g_send = NULL; g_read = NULL; return; }
        g_wrong = 0;
        logf_(VISE_LOG_INFO, "racemenu: found vi_body.asi");
        return;
    }
}

static int hex4(const char *s)
{
    int v = 0, i;
    for (i = 0; i < 4; i++) {
        char c = s[i];
        int d = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
        if (d < 0) return -1;
        v = v * 16 + d;
    }
    return v;
}

/* The string behind "c" in {"c":"..."}. Returns its length, or -1. */
int rm_parse_cmd(const char *s, size_t len, char *out, size_t room)
{
    size_t i = 0, n = 0;
    while (i + 3 <= len && memcmp(s + i, "\"c\"", 3) != 0) i++;
    if (i + 3 > len) return -1;
    i += 3;
    while (i < len && (s[i] == ' ' || s[i] == ':')) i++;
    if (i >= len || s[i] != '"') return -1;
    for (i++; i < len && s[i] != '"'; i++) {
        unsigned int c = (unsigned char)s[i];
        if (c == '\\') {
            if (++i >= len) return -1;
            switch (s[i]) {
            case 'n': c = '\n'; break;
            case 't': c = '\t'; break;
            case 'r': c = '\r'; break;
            case 'b': c = '\b'; break;
            case 'f': c = '\f'; break;
            case 'u': {
                int v = i + 4 < len ? hex4(s + i + 1) : -1;
                if (v < 0) return -1;
                i += 4;
                if (v >= 0x80) {
                    if (n + 3 >= room) return -1;
                    if (v >= 0x800) {
                        out[n++] = (char)(0xE0 | v >> 12);
                        out[n++] = (char)(0x80 | (v >> 6 & 0x3F));
                    } else {
                        out[n++] = (char)(0xC0 | v >> 6);
                    }
                    c = 0x80 | (v & 0x3F);
                } else {
                    c = (unsigned int)v;
                }
                break;
            }
            default: c = (unsigned char)s[i];
            }
        }
        if (n + 1 >= room) return -1;
        out[n++] = (char)c;
    }
    return i < len ? (int)n : -1;
}

/* One event's payload. Returns its length. `out` holds 6 bytes for each byte of text, and 100 more. */
size_t rm_payload(char *out, unsigned int number, unsigned int part, unsigned int parts, const unsigned char *t, size_t len)
{
    size_t n = (size_t)sprintf(out, "{\"n\":%u,\"i\":%u,\"of\":%u,\"t\":\"", number, part, parts), i;
    for (i = 0; i < len; i++) {
        unsigned char c = t[i];
        if (c == '"' || c == '\\') { out[n++] = '\\'; out[n++] = (char)c; }
        else if (c == '\n') { out[n++] = '\\'; out[n++] = 'n'; }
        else if (c == '\t') { out[n++] = '\\'; out[n++] = 't'; }
        else if (c < 0x20) n += (size_t)sprintf(out + n, "\\u%04x", c);
        else out[n++] = (char)c;
    }
    memcpy(out + n, "\"}", 3);
    return n + 2;
}

/* The end of the part that starts at `at`: at a line's end where there is one, so no letter is cut. */
size_t rm_part_end(const unsigned char *t, size_t len, size_t at)
{
    size_t end = at + PART;
    if (end >= len) return len;
    size_t e = end;
    while (e > at && t[e - 1] != '\n') e--;
    if (e > at) return e;
    while (end > at + 1 && (t[end] & 0xC0) == 0x80) end--;
    return end;
}

static void carry(unsigned int what)
{
    unsigned int seen = g_seen[what];
    size_t len = g_read(what, &seen, g_buf, g_room);
    if (len == 0) return;
    if (len > g_room) {
        if (len > MOST) return;
        unsigned char *more = (unsigned char *)realloc(g_buf, len + 4096);
        if (!more) return;
        g_buf = more;
        g_room = len + 4096;
        len = g_read(what, &seen, g_buf, g_room);
        if (len == 0 || len > g_room) return;
    }
    unsigned int parts = 0, part = 0;
    size_t at;
    for (at = 0; at < len; at = rm_part_end(g_buf, len, at)) parts++;
    char *json = (char *)malloc(PART * 6 + 100);
    if (!json) return;
    vise_str_view_t name = { "racemenu.state", 14 };
    if (what == 1) { name.data = "racemenu.list"; name.len = 13; }
    if (what == 2) { name.data = "racemenu.look"; name.len = 13; }
    for (at = 0; at < len;) {
        size_t end = rm_part_end(g_buf, len, at);
        vise_str_view_t payload = { json, rm_payload(json, seen, ++part, parts, g_buf + at, end - at) };
        vise_status_t st = g_host->emit_event(g_host->ctx, name, payload, VISE_EVENT_EMIT_DEFERRED);
        if (st != VISE_OK) logf_(VISE_LOG_WARN, "racemenu: a part of %u bytes was not taken, status %d", (unsigned)payload.len, (int)st);
        at = end;
    }
    free(json);
    g_seen[what] = seen;
}

static void VISE_CALL on_cmd(void *user, vise_str_view_t name, vise_str_view_t payload)
{
    char line[1024];
    (void)user; (void)name;
    int n = payload.data ? rm_parse_cmd(payload.data, payload.len, line, sizeof line) : -1;
    if (n <= 0) {
        logf_(VISE_LOG_WARN, "racemenu: a command was not understood (%u bytes)", (unsigned)payload.len);
        return;
    }
    if (!g_send && !g_wrong) find_vi_body();
    if (g_send) {
        /* A script that starts again has seen nothing yet. */
        if (n == 5 && memcmp(line, "hello", 5) == 0) g_seen[0] = g_seen[1] = g_seen[2] = 0;
        else g_send((const unsigned char *)line, (size_t)n);
    } else {
        const char *t = g_wrong ? "open\t0\nnotice\t1 The body mod (vi_body.asi) is another version than this menu.\n"
                                : "open\t0\nnotice\t1 The body mod (vi_body.asi) is not running.\n";
        char json[400];
        vise_str_view_t ev = { "racemenu.state", 14 };
        vise_str_view_t out = { json, rm_payload(json, 0, 1, 1, (const unsigned char *)t, strlen(t)) };
        if (n >= 4 && memcmp(line, "open", 4) == 0) g_host->emit_event(g_host->ctx, ev, out, VISE_EVENT_EMIT_DEFERRED);
    }
}

static void VISE_CALL on_tick(void *user, double dt)
{
    (void)user;
    if (!g_read) {
        if (g_wrong || !(dt > 0)) return;
        g_wait += dt;
        if (g_wait < 3.0) return;
        g_wait = 0;
        find_vi_body();
        return;
    }
    carry(0);
    carry(1);
    carry(2);
}

#define HAS(field) (host->size >= offsetof(vise_host_api_v1, field) + sizeof(host->field) && host->field)

__declspec(dllexport) vise_status_t VISE_CALL vise_plugin_init(const vise_host_api_v1 *host, vise_plugin_info_v1 *info)
{
    if (!host || !info) return VISE_ERR_INVALID_ARG;
    if (host->abi_major != 1 || host->abi_minor < 3) return VISE_ERR_ABI_MISMATCH;
    if (!HAS(log) || !HAS(register_tick) || !HAS(subscribe_event) || !HAS(emit_event)) return VISE_ERR_NOT_SUPPORTED;
    if (g_host) return VISE_ERR_ALREADY_REGISTERED;
    info->size = sizeof *info;
    info->abi_major = 1;
    info->abi_minor = 3;
    info->name.data = "racemenu"; info->name.len = 8;
    info->version.data = RM_VERSION; info->version.len = sizeof RM_VERSION - 1;
    info->author.data = "GTA Modding project"; info->author.len = 19;
    g_room = 65536;
    g_buf = (unsigned char *)malloc(g_room);
    if (!g_buf) return VISE_ERR_NOT_SUPPORTED;
    g_host = host;
    vise_str_view_t ev = { "racemenu.cmd", 12 };
    vise_status_t a = host->subscribe_event(host->ctx, ev, on_cmd, NULL, &g_sub);
    vise_status_t b = a == VISE_OK ? host->register_tick(host->ctx, on_tick, NULL, &g_tick) : a;
    if (b != VISE_OK) {
        logf_(VISE_LOG_ERROR, "racemenu: could not start (%d %d)", (int)a, (int)b);
        if (a == VISE_OK && HAS(unsubscribe_event)) host->unsubscribe_event(host->ctx, g_sub);
        g_host = NULL;
        return b;
    }
    logf_(VISE_LOG_INFO, "racemenu %s: ready", RM_VERSION);
    return VISE_OK;
}

__declspec(dllexport) void VISE_CALL vise_plugin_shutdown(const vise_host_api_v1 *host)
{
    if (!g_host || host != g_host) return;
    if (HAS(unsubscribe_event) && vise_handle_valid(g_sub)) host->unsubscribe_event(host->ctx, g_sub);
    if (HAS(unregister_tick) && vise_handle_valid(g_tick)) host->unregister_tick(host->ctx, g_tick);
    g_host = NULL;
    g_send = NULL;
    g_read = NULL;
}

BOOL WINAPI DllMain(HINSTANCE h, DWORD reason, LPVOID r)
{
    (void)r;
    if (reason == DLL_PROCESS_ATTACH) DisableThreadLibraryCalls(h);
    return TRUE;
}
