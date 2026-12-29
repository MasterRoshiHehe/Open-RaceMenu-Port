/* racemenu.asi: the wire between racemenu.luau and its engine (VISE native plugin, C).
 *
 * The menu is drawn by a Luau script, which cannot call another plugin. The
 * body, face and hair are changed by racemenu_core.asi, or by vi_body.asi (the body mod) in its place, which is loaded through
 * ViceHook and cannot send VISE events. This plugin carries lines of text
 * between the two:
 *
 *   event "racemenu.cmd"   {"c":"step\ts12\t1\t1"}         -> racemenu_send
 *   racemenu_read          -> event "racemenu.state" / "racemenu.list" / "racemenu.look"
 *                             {"n":number,"i":part,"of":parts,"t":text}
 *
 * While the menu is open it also reads mouse, keyboard and controller for the menu, and
 * keeps them from the game's window and from other mods' hotkeys (gate.c):
 *
 *   event "racemenu.input" {"m":moved,"x":0..1,"y":0..1,"dx":way,"dy":way,"b":buttons,"w":wheel,"k":"13 65",
 *                           "p":controller buttons or -1,"a":"lx ly rx ry"}
 *
 * And it keeps the character from harm and lets her dance, walk and run (her.c):
 *
 *   event "racemenu.move"  {"c":"walk"}                    asks for a move
 *   event "racemenu.said"  {"t":text}                      a line for the player
 *
 * No game hooks and no writes to the game's memory. The mouse is asked where it is; its
 * buttons and wheel come from the messages of the game's window (WH_GETMESSAGE on that
 * thread, gone when the menu is closed), keys and controller are asked for directly.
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
#include "gate.h"
#include "pointer.h"
#include "her.h"
#include "anims.h"
#include "pics.h"

#define RM_VERSION "0.8.1"
#define WIRE_VERSION 1
#define PART 12000    /* text bytes per event: VISE drops a text over 16 KB, and more than 32768 bytes escaped */
#define MOST 1000000  /* a text longer than this is a mistake */

typedef unsigned int (*fn_version)(void);
typedef void (*fn_send)(const unsigned char *text, size_t len);
typedef size_t (*fn_read)(unsigned int what, unsigned int *seen, unsigned char *out, size_t room);

static const vise_host_api_v1 *g_host;
static vise_handle_t g_tick, g_sub, g_sub_move, g_sub_pics, g_sub_pointer, g_sub_anims;
static fn_send g_send;
static fn_read g_read;
static int g_wrong;          /* an engine is there, but its interface is another one */
static double g_wait;
static unsigned int g_seen[3];
static unsigned char *g_buf;
static size_t g_room;
static volatile LONG g_open;  /* the menu is open */
static int g_solo;             /* it is another mod's own menu: the engine has no part in it, and she is left alone */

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
static void find_engine(void)
{
    HMODULE mods[1024];
    DWORD need = 0, i;
    if (!EnumProcessModules(GetCurrentProcess(), mods, sizeof mods, &need)) return;
    if (need > sizeof mods) need = sizeof mods;
    for (i = 0; i < need / sizeof mods[0]; i++) {
        fn_version version = (fn_version)(void *)GetProcAddress(mods[i], "racemenu_version");
        char path[MAX_PATH];
        const char *file = path;
        if (!version || version() == 0) continue; /* 0: it stands aside for another one, or has not started yet */
        path[0] = 0;
        GetModuleFileNameA(mods[i], path, sizeof path - 1);
        path[sizeof path - 1] = 0;
        if (strrchr(path, '\\')) file = strrchr(path, '\\') + 1;
        if (version() != WIRE_VERSION) {
            if (!g_wrong) logf_(VISE_LOG_ERROR, "racemenu: %s speaks version %u, this is %u", file, version(), WIRE_VERSION);
            g_wrong = 1;
            continue;
        }
        g_send = (fn_send)(void *)GetProcAddress(mods[i], "racemenu_send");
        g_read = (fn_read)(void *)GetProcAddress(mods[i], "racemenu_read");
        if (!g_send || !g_read) { g_send = NULL; g_read = NULL; return; }
        g_wrong = 0;
        logf_(VISE_LOG_INFO, "racemenu: found %s", file);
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

/* Mouse and keyboard --------------------------------------------------------- */

static volatile LONG g_running;     /* the thread with the hooks is there */
static volatile LONG64 g_beat;      /* when the last tick was, and the last word of the menu, which says something every */
static volatile LONG64 g_word;      /* second: a game that hangs or a script that is gone gets no input taken away */
static SRWLOCK g_lock = SRWLOCK_INIT;
static struct {
    int placed, moved, buttons, tapped, wheel;
    double x, y, dx, dy;            /* parts of the game's window */
    POINT last;                     /* where the mouse was, in the window */
    int pulls;                      /* how often it was put back to the middle, one after the other */
    LONG64 pulled, up_since[3];
    unsigned char key[256];         /* 1: down, 2: pressed since it was last told */
} g_in;                             /* only what was kept from the game */
static struct counts { int moves, clicks, wheel, keys, pads, polled, held, arrow; DWORD deaf; } g_count; /* since the menu came, for the log */
static char g_told[900];
static unsigned char g_before[256]; /* down since before the menu came: nothing to the menu until it is let go */
static ULONGLONG g_new[256];         /* when its last press was noticed */
static unsigned char g_ate[256];    /* its press was taken out of the game's messages */
static int g_pad_before, g_pad_was, g_pad_ok;
static ULONGLONG g_pad_end;

static int is_down(int k) { return (GetAsyncKeyState(k) & 0x8000) != 0; }

/* The game's window if it is in front, and the menu is open and alive. */
static HWND input_window(void)
{
    DWORD pid = 0;
    HWND w;
    if (!g_open || (LONG64)GetTickCount64() - g_beat > 1500 || (LONG64)GetTickCount64() - g_word > 4000) return NULL;
    w = GetForegroundWindow();
    if (w) GetWindowThreadProcessId(w, &pid);
    return pid == GetCurrentProcessId() ? w : NULL;
}

/* Looks where the mouse is. Windows does not call a low level mouse hook of a process that also reads the raw mouse
 * (some runtimes do) while its own window is in front, so the place is asked for instead. The game keeps the arrow hidden and
 * inside the window; where it also puts it back to the middle all the time, only the way from there counts. */
static void look_at_mouse(void)
{
    POINT p;
    RECT c;
    HWND w = input_window();
    LONG64 now = (LONG64)GetTickCount64();
    int way_x, way_y, middle;
    if (!w || !GetCursorPos(&p) || !ScreenToClient(w, &p) || !GetClientRect(w, &c) || c.right <= 0 || c.bottom <= 0) return;
    AcquireSRWLockExclusive(&g_lock);
    way_x = p.x - g_in.last.x;
    way_y = p.y - g_in.last.y;
    g_in.last = p;
    if (!g_in.placed) {
        g_in.placed = 1;
        g_in.x = g_in.y = 0.5;
        g_in.pulls = 0;
    } else if (way_x || way_y) {
        middle = abs((int)(p.x - c.right / 2)) <= 1 && abs((int)(p.y - c.bottom / 2)) <= 1;
        if (now - g_in.pulled > 1000) g_in.pulls = 0;
        if (middle) {               /* put back, or there by chance: then the next one is not */
            g_in.pulls++;
            g_in.pulled = now;
        }
        if (g_in.pulls < 3) {
            g_in.x = (double)p.x / c.right;
            g_in.y = (double)p.y / c.bottom;
        } else if (!middle) {
            g_in.x += (double)way_x / c.right;
            g_in.y += (double)way_y / c.bottom;
        }
        if (!middle) {
            g_in.dx += (double)way_x / c.right;
            g_in.dy += (double)way_y / c.bottom;
            g_in.moved = 1;
            g_count.moves++;
        }
        if (g_in.x < 0) g_in.x = 0;
        if (g_in.x > 1) g_in.x = 1;
        if (g_in.y < 0) g_in.y = 0;
        if (g_in.y > 1) g_in.y = 1;
    }
    /* A button let go outside the window: no message comes for it. */
    for (int i = 0; i < 3; i++) {
        static const int key[3] = { VK_LBUTTON, VK_RBUTTON, VK_MBUTTON };
        int k = i < 2 && GetSystemMetrics(SM_SWAPBUTTON) ? key[1 - i] : key[i];
        if (!(g_in.buttons & (1 << i)) || is_down(k)) g_in.up_since[i] = now;
        else if (now - g_in.up_since[i] > 150) g_in.buttons &= ~(1 << i);
    }
    ReleaseSRWLockExclusive(&g_lock);
}

/* Where the arrow is held in place, or the game's window hears of no buttons: the raw reports and a look at the buttons. */
static void look_beside(void)
{
    static int far_x, far_y, was, raw_before, wheel;
    static int told_click, told_wheel; /* messages do come here: they are enough */
    static ULONGLONG moved, down_at[3], wheel_at;
    static int moves;
    ULONGLONG now = GetTickCount64();
    HWND w = input_window();
    RECT c;
    int dx, dy, dw, count, i;
    gate_raw_mouse(&dx, &dy, &dw, &count);
    if (!w || !GetClientRect(w, &c) || c.right <= 0 || c.bottom <= 0) { far_x = far_y = wheel = 0; was = ~0; moved = now; raw_before = count; return; }
    AcquireSRWLockExclusive(&g_lock);
    if (g_count.moves != moves) { moves = g_count.moves; moved = now; far_x = far_y = 0; }
    if (count != raw_before) { g_count.held += count - raw_before; raw_before = count; }
    far_x += abs(dx); far_y += abs(dy);
    if (now - moved > 250 && far_x + far_y > 20 && g_in.placed && (dx || dy)
        && g_in.last.x > 3 && g_in.last.y > 3 && g_in.last.x < c.right - 4 && g_in.last.y < c.bottom - 4) { /* at an edge it can not go on */
        g_in.x += (double)dx / c.right; g_in.y += (double)dy / c.bottom;
        g_in.dx += (double)dx / c.right; g_in.dy += (double)dy / c.bottom;
        if (g_in.x < 0) g_in.x = 0;
        if (g_in.x > 1) g_in.x = 1;
        if (g_in.y < 0) g_in.y = 0;
        if (g_in.y > 1) g_in.y = 1;
        g_in.moved = 1;
        g_count.polled++;
    }
    if (g_count.clicks) told_click = 1;
    if (g_count.wheel) told_wheel = 1;
    /* A press that no message told of for a moment. */
    for (i = 0; i < 3; i++) {
        static const int key[3] = { VK_LBUTTON, VK_RBUTTON, VK_MBUTTON };
        int down = is_down(i < 2 && GetSystemMetrics(SM_SWAPBUTTON) ? key[1 - i] : key[i]), bit = 1 << i;
        if (down && !(was & bit) && !(g_in.buttons & bit)) down_at[i] = now;
        was = down ? was | bit : was & ~bit;
        if (told_click) down_at[i] = 0;
        if (down_at[i] && now - down_at[i] > 120) {
            down_at[i] = 0;
            g_in.tapped |= bit;
            if (down) { g_in.buttons |= bit; g_in.up_since[i] = (LONG64)now; }
            g_count.polled++;
        }
    }
    if (told_wheel) wheel = 0;
    else if (dw) { if (!wheel) wheel_at = now; wheel += dw; }
    if (wheel && now - wheel_at > 120) { g_in.wheel += wheel; wheel = 0; g_count.polled++; }
    ReleaseSRWLockExclusive(&g_lock);
}

/* Asks for every key. The menu gets them, and nobody else does (gate.c). With Ctrl, Alt or Windows held down a key is
 * not for the menu. Mouse buttons come as messages. */
static void look_at_keys(void)
{
    int shut = input_window() != NULL, i, chord;
    if (shut && !g_shut) {          /* what is down now was pressed before */
        for (i = 8; i < 256; i++) g_before[i] = (unsigned char)is_down(i);
        InterlockedExchange(&g_shut, 1);
    } else if (!shut && g_shut) {   /* what is down now stays hidden until it is let go */
        for (i = 1; i < 256; i++) InterlockedExchange(&g_key_shut[i], is_down(i));
        InterlockedExchange(&g_shut, 0);
    }
    if (!shut) {
        for (i = 1; i < 256; i++) if (g_key_shut[i] && !is_down(i)) InterlockedExchange(&g_key_shut[i], 0);
        return;
    }
    chord = is_down(VK_CONTROL) || is_down(VK_MENU) || is_down(VK_LWIN) || is_down(VK_RWIN);
    AcquireSRWLockExclusive(&g_lock);
    for (i = 8; i < 0xFF; i++) {
        int down = is_down(i);
        if (!down) { g_before[i] = 0; g_in.key[i] &= 2; continue; }
        if (g_before[i] || (g_in.key[i] & 1) || gate_passes((unsigned)i) || (i >= VK_LSHIFT && i <= VK_RMENU)) continue;
        if (chord) { g_before[i] = 1; continue; }
        g_in.key[i] = 3;
        g_new[i] = GetTickCount64();
        g_count.keys++;
    }
    ReleaseSRWLockExclusive(&g_lock);
}

/* The menu's arrow as Windows' own pointer --------------------------------------
 * The script says whether the mouse is in use, the window's own thread shows it, and the script draws the arrow itself
 * where Windows does not show this one. */
static volatile LONG g_point;       /* the script wants it */
static HCURSOR volatile g_pointer;
static volatile LONG g_point_up, g_point_seen;

/* In the thread of the game's window. */
static void show_pointer(void)
{
    static int raised;
    static ULONGLONG looked;
    if (g_point && g_pointer && input_window()) {
        ULONGLONG now = GetTickCount64();
        if (!g_point_up || GetCursor() != g_pointer) gate_pointer(g_pointer);
        if (!g_point_up || now - looked > 100) {
            CURSORINFO info = { sizeof info, 0, NULL, { 0, 0 } };
            looked = now;
            /* The game counted it down to hide it; what is added here is taken off again. */
            if (!GetCursorInfo(&info) || !(info.flags & CURSOR_SHOWING)) {
                int count = -1;
                while (count < 0 && raised < 32) { count = ShowCursor(TRUE); raised++; }
            }
        }
        InterlockedExchange(&g_point_up, 1);
    } else if (g_point_up) {
        for (; raised > 0; raised--) ShowCursor(FALSE);
        gate_pointer(NULL);
        InterlockedExchange(&g_point_up, 0);
    }
}

/* In the input thread: has it shown or taken away, and sees whether it is there. */
static void look_at_pointer(HWND w)
{
    static HWND last;
    static int high;
    static ULONGLONG posted;
    ULONGLONG now = GetTickCount64();
    CURSORINFO info = { sizeof info, 0, NULL, { 0, 0 } };
    RECT c;
    if (w) last = w;
    if (g_point && w && GetClientRect(w, &c) && c.bottom > 0 && c.bottom != high) {
        high = c.bottom;            /* the old one may be on the screen: it stays */
        InterlockedExchangePointer((void *volatile *)&g_pointer, pointer_make(high));
        if (!g_pointer) logf_(VISE_LOG_WARN, "racemenu: no pointer of Windows, the menu draws its own");
    }
    InterlockedExchange(&g_point_seen, g_point_up && GetCursorInfo(&info) && (info.flags & CURSOR_SHOWING) && info.hCursor == g_pointer);
    if (g_point_seen) g_count.arrow = 1;
    if (last && now - posted > 50 && ((g_point && g_pointer && w) ? !g_point_seen : g_point_up)) {
        posted = now;
        PostMessageW(last, WM_NULL, 0, 0); /* wakes show_pointer */
    }
}

/* Buttons and wheel, as the game's window is about to get them: the menu's are taken out. */
static LRESULT CALLBACK on_message(int code, WPARAM removed, LPARAM lp)
{
    MSG *m = (MSG *)lp;
    int bit = 0, down = 0, keep = 0;
    if (code == HC_ACTION) show_pointer();
    if (code == HC_ACTION && removed == PM_REMOVE && m->message >= WM_KEYFIRST && m->message <= WM_KEYLAST) {
        unsigned int vk = (unsigned int)m->wParam & 0xFF;
        if (m->message == WM_KEYUP || m->message == WM_SYSKEYUP) { /* the game hears of it only if it heard of the press */
            keep = g_ate[vk];
            g_ate[vk] = 0;
        } else if (m->message == WM_KEYDOWN) {
            keep = (g_shut || g_ate[vk]) && !gate_passes(vk);
            if (keep && !(m->lParam & 0x40000000)) { /* a repeat of one the game has: its end is the game's too */
                g_ate[vk] = 1;
                AcquireSRWLockExclusive(&g_lock);
                /* Pressed and let go between two looks: only the message tells. */
                if (g_shut && !g_before[vk] && !(g_in.key[vk] & 1) && GetTickCount64() - g_new[vk] > 250
                    && !(gate_key(VK_CONTROL) | gate_key(VK_MENU))) {
                    g_in.key[vk] = 3;
                    g_new[vk] = GetTickCount64();
                    g_count.keys++;
                }
                ReleaseSRWLockExclusive(&g_lock);
            }
        } else if (m->message != WM_SYSKEYDOWN) {
            keep = g_shut != 0;     /* letters; Alt with a key goes through: Alt+F4 */
        }
        if (keep) m->message = WM_NULL;
        return CallNextHookEx(NULL, code, removed, lp);
    }
    if (code != HC_ACTION || removed != PM_REMOVE || m->message < WM_MOUSEFIRST || m->message > WM_MOUSELAST)
        return CallNextHookEx(NULL, code, removed, lp);
    switch (m->message) {
    case WM_LBUTTONDOWN: case WM_LBUTTONDBLCLK: down = 1; /* fall through */
    case WM_LBUTTONUP: bit = 1; break;
    case WM_RBUTTONDOWN: case WM_RBUTTONDBLCLK: down = 1; /* fall through */
    case WM_RBUTTONUP: bit = 2; break;
    case WM_MBUTTONDOWN: case WM_MBUTTONDBLCLK: down = 1; /* fall through */
    case WM_MBUTTONUP: bit = 4; break;
    }
    AcquireSRWLockExclusive(&g_lock);
    if (bit && !down) {             /* let go: the game hears of it only if it heard of the press */
        keep = (g_in.buttons & bit) != 0;
        g_in.buttons &= ~bit;
    } else if ((bit || m->message == WM_MOUSEWHEEL) && input_window()) {
        keep = 1;
        if (bit) {
            g_in.buttons |= bit;
            g_in.tapped |= bit;
            g_in.up_since[bit >> 1] = (LONG64)GetTickCount64();
            g_count.clicks++;
        } else {
            g_in.wheel += (short)HIWORD(m->wParam);
            g_count.wheel++;
        }
    }
    ReleaseSRWLockExclusive(&g_lock);
    if (keep) m->message = WM_NULL;
    return CallNextHookEx(NULL, code, removed, lp);
}

/* Something that was kept from the game is still held down. */
static int holding(void)
{
    int i;
    for (i = 0; i < 256; i++) if (g_key_shut[i] || g_ate[i]) return 1;
    return g_in.buttons != 0;
}

static DWORD WINAPI input_thread(void *self)
{
    typedef HANDLE (WINAPI *fn_dpi)(HANDLE);
    fn_dpi dpi = (fn_dpi)(void *)GetProcAddress(GetModuleHandleA("user32.dll"), "SetThreadDpiAwarenessContext");
    MSG msg;
    if (dpi) dpi((HANDLE)(INT_PTR)-4); /* real pixels, per monitor */
    static int hooked;
    char report[160];
    if (!hooked) {                  /* once, and for good: with the menu closed the detours only pass on */
        hooked = 1;
        gate_install(report, sizeof report);
        logf_(VISE_LOG_INFO, "racemenu: other mods' hotkeys: %s", report);
    }
    gate_me(0, 1);
    HHOOK messages = NULL;
    DWORD of = 0;
    ULONGLONG end = 0;
    for (;;) {
        MsgWaitForMultipleObjects(0, NULL, FALSE, 4, QS_ALLINPUT);
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageW(&msg);
        HWND w = input_window();
        DWORD owner = w ? GetWindowThreadProcessId(w, NULL) : 0;
        if (owner && owner != of) {
            if (messages) UnhookWindowsHookEx(messages);
            messages = SetWindowsHookExW(WH_GETMESSAGE, on_message, (HINSTANCE)self, owner);
            of = owner;             /* where it does not go in, the log says so when the menu closes */
            g_count.deaf = messages ? 0 : GetLastError();
        }
        look_at_mouse();
        look_beside();
        look_at_keys();
        look_at_pointer(w);
        if (g_open) end = 0;
        else if (!end) end = GetTickCount64() + 3000;
        if (end && !g_shut && ((!holding() && !g_point_up) || GetTickCount64() > end)) break;
    }
    for (int i = 0; i < 256; i++) { g_key_shut[i] = 0; g_ate[i] = 0; }
    gate_me(0, 0);
    if (messages) UnhookWindowsHookEx(messages);
    Sleep(100);                     /* on_message may still be on its way out in the game's thread */
    InterlockedExchange(&g_running, 0);
    FreeLibraryAndExitThread((HMODULE)self, 0);
    return 0;
}

static void start_input(void)
{
    HMODULE self = NULL;
    HANDLE t;
    if (InterlockedExchange(&g_running, 1)) return;
    /* The thread holds the plugin, so it can not be unloaded under it. */
    if (!GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, (const char *)(void *)&input_thread, &self)) return;
    t = CreateThread(NULL, 0, input_thread, self, 0, NULL);
    if (t) { CloseHandle(t); return; }
    logf_(VISE_LOG_WARN, "racemenu: no mouse, the thread did not start (%lu)", GetLastError());
    FreeLibrary(self);              /* g_running stays set: said once */
}

/* The controller for the menu. 0: none was found here, then VISE's scripts have to look themselves. */
static int look_at_pad(pad_t *p)
{
    int down;
    if (!g_shut) { p->buttons = 0; return g_pad_ok; }
    if (!gate_read_pad(p)) {
        InterlockedExchange(&g_pad_shut, 0);
        return g_pad_ok = 0;
    }
    down = p->buttons;
    if (!g_pad_shut) g_pad_before = ~0;
    g_pad_before &= down;            /* pressed before the menu came */
    p->buttons = down & ~g_pad_before;
    if (p->buttons & ~g_pad_was) g_count.pads++;
    g_pad_was = p->buttons;
    InterlockedExchange(&g_pad_shut, 1);
    g_pad_end = 0;
    return g_pad_ok = 1;
}

/* The menu does not take the controller any more: others get it once everything on it was let go. */
static void free_pad(void)
{
    pad_t p;
    if (!g_pad_shut) return;
    if (!g_pad_end) g_pad_end = GetTickCount64() + 2000;
    if (!gate_read_pad(&p) || p.buttons == 0 || GetTickCount64() > g_pad_end) {
        InterlockedExchange(&g_pad_shut, 0);
        g_pad_end = 0;
    }
}

static void tell_input(void)
{
    char out[sizeof g_told];
    int n, i, news, held = 0;
    pad_t pad = { 0, 0, 0, 0, 0 };
    int have = look_at_pad(&pad);
    AcquireSRWLockExclusive(&g_lock);
    if (!input_window()) {          /* another window is in front: what is let go there is not heard here */
        g_in.buttons = g_in.tapped = g_in.wheel = g_in.placed = 0;
        memset(g_in.key, 0, sizeof g_in.key);
    }
    news = g_in.moved || g_in.wheel;
    held |= g_in.buttons | g_in.tapped;
    n = sprintf(out, "{\"m\":%d,\"x\":%.5f,\"y\":%.5f,\"dx\":%.5f,\"dy\":%.5f,\"b\":%d,\"w\":%d,\"p\":%d,\"a\":\"%.2f %.2f %.2f %.2f\",\"k\":\"",
                g_in.moved, g_in.x, g_in.y, g_in.dx, g_in.dy, g_in.buttons | g_in.tapped, g_in.wheel,
                have ? pad.buttons : -1, pad.lx, pad.ly, pad.rx, pad.ry);
    if (have) held = 1;
    for (i = 0; i < 256; i++) {
        held |= g_in.key[i];
        if (g_in.key[i] && n < (int)sizeof out - 20) n += sprintf(out + n, "%d ", i);
        g_in.key[i] &= 1;
    }
    g_in.moved = g_in.tapped = g_in.wheel = 0;
    g_in.dx = g_in.dy = 0;
    ReleaseSRWLockExclusive(&g_lock);
    n += sprintf(out + n, "\",\"c\":%d}", (int)g_point_seen);
    if (!news && (g_told[0] ? strcmp(out, g_told) == 0 : !held)) return;
    memcpy(g_told, out, sizeof g_told);
    vise_str_view_t name = { "racemenu.input", 14 }, payload = { out, (size_t)n };
    /* At once: this plugin ticks before the scripts do, so they have it one picture earlier. */
    g_host->emit_event(g_host->ctx, name, payload, VISE_EVENT_EMIT_NONE);
}

static void tick_input(void)
{
    InterlockedExchange64(&g_beat, (LONG64)GetTickCount64());
    if (!g_shut) free_pad();
    if (!g_open) return;
    start_input();
    tell_input();
}

static void set_open(int open)
{
    if (open == g_open) return;
    AcquireSRWLockExclusive(&g_lock);
    g_in.placed = g_in.moved = g_in.tapped = g_in.wheel = 0;
    g_in.dx = g_in.dy = 0;
    if (!g_running) { g_in.buttons = 0; memset(g_in.key, 0, sizeof g_in.key); }
    ReleaseSRWLockExclusive(&g_lock);
    g_told[0] = 0;
    g_pad_ok = g_pad_was = 0;
    g_pad_before = ~0;
    if (open) memset(&g_count, 0, offsetof(struct counts, deaf));
    else logf_(VISE_LOG_INFO, "racemenu: input: %d moves, %d clicks, %d wheel, %d keys, %d controller presses, %d raw reports, %d ways round, pointer of %s%s; button hook %lu",
               g_count.moves, g_count.clicks, g_count.wheel, g_count.keys, g_count.pads, g_count.held, g_count.polled, g_count.arrow ? "Windows" : "the menu",
               g_in.pulls >= 3 ? ", the game holds the mouse in the middle" : "", g_count.deaf);
    InterlockedExchange(&g_point, 0);
    InterlockedExchange(&g_open, open);
}

/* A text as events, in parts where it is long. */
static int send_parts(vise_str_view_t name, unsigned int number, const unsigned char *text, size_t len, unsigned int how)
{
    unsigned int parts = 0, part = 0;
    size_t at;
    char *json = (char *)malloc(PART * 6 + 100);
    if (!json) return 0;
    for (at = 0; at < len; at = rm_part_end(text, len, at)) parts++;
    for (at = 0; at < len;) {
        size_t end = rm_part_end(text, len, at);
        vise_str_view_t payload = { json, rm_payload(json, number, ++part, parts, text + at, end - at) };
        vise_status_t st = g_host->emit_event(g_host->ctx, name, payload, how);
        if (st != VISE_OK) logf_(VISE_LOG_WARN, "racemenu: a part of %u bytes was not taken, status %d", (unsigned)payload.len, (int)st);
        at = end;
    }
    free(json);
    return 1;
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
    vise_str_view_t name = { "racemenu.state", 14 };
    if (what == 1) { name.data = "racemenu.list"; name.len = 13; }
    if (what == 2) { name.data = "racemenu.look"; name.len = 13; }
    g_seen[what] = seen;            /* before it is told: the script may answer at once */
    if (!send_parts(name, seen, g_buf, len, what == 0 ? VISE_EVENT_EMIT_NONE : VISE_EVENT_EMIT_DEFERRED)) return;
    if (what == 2) her_look((const char *)g_buf, len);
    if (what == 0) set_open(len > 6 && memcmp(g_buf, "open\t1", 6) == 0);
}

/* A mod's own menu needs the input from here and nothing else, so it is opened and closed here, also without an engine. */
static void solo(int open)
{
    char json[80];
    const char *t = open ? "open\t1\n" : "open\t0\n";
    vise_str_view_t name = { "racemenu.state", 14 };
    vise_str_view_t out = { json, rm_payload(json, 0, 1, 1, (const unsigned char *)t, strlen(t)) };
    g_solo = open;
    InterlockedExchange(&g_sticks_free, 0); /* each time it is asked for again */
    set_open(open);
    g_host->emit_event(g_host->ctx, name, out, VISE_EVENT_EMIT_DEFERRED);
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
    InterlockedExchange64(&g_word, (LONG64)GetTickCount64());
    if (g_solo && n == 5 && memcmp(line, "hello", 5) == 0) solo(0); /* the script was loaded again */
    if (n == 10 && memcmp(line, "open\talone", 10) == 0 && !g_open) { solo(1); return; }
    if (g_solo) {
        if (n >= 5 && memcmp(line, "close", 5) == 0) solo(0);
        if (n == 8 && memcmp(line, "sticks\t", 7) == 0) InterlockedExchange(&g_sticks_free, line[7] == '1');
        return;
    }
    if (!g_send) find_engine();
    if (g_send) {
        /* A script that starts again has seen nothing yet. */
        if (n == 5 && memcmp(line, "hello", 5) == 0) g_seen[0] = g_seen[1] = g_seen[2] = 0;
        else g_send((const unsigned char *)line, (size_t)n);
    } else {
        const char *t = g_wrong ? "open\t0\nnotice\t1 This menu and its engine (racemenu_core.asi or vi_body.asi) are not the same version.\n"
                                : "open\t0\nnotice\t1 The menu's engine is not running. It is racemenu_core.asi in plugins, or vi_body.asi with the body mod.\n";
        char json[400];
        vise_str_view_t ev = { "racemenu.state", 14 };
        vise_str_view_t out = { json, rm_payload(json, 0, 1, 1, (const unsigned char *)t, strlen(t)) };
        if (n >= 4 && memcmp(line, "open", 4) == 0) g_host->emit_event(g_host->ctx, ev, out, VISE_EVENT_EMIT_DEFERRED);
    }
}

static char g_move[320];           /* the last move that was asked for; the tick starts it */
static void VISE_CALL on_move(void *user, vise_str_view_t name, vise_str_view_t payload)
{
    (void)user; (void)name;
    int n = payload.data ? rm_parse_cmd(payload.data, payload.len, g_move, sizeof g_move - 1) : -1;
    g_move[n > 0 && g_open ? n : 0] = 0;
}
static unsigned int g_anims_known;
static int g_anims;                 /* the lists of animations are asked for; the tick reads them */
static void VISE_CALL on_anims(void *user, vise_str_view_t name, vise_str_view_t payload)
{
    char line[16];
    (void)user; (void)name;
    int n = payload.data ? rm_parse_cmd(payload.data, payload.len, line, sizeof line - 1) : -1;
    line[n > 0 ? n : 0] = 0;
    g_anims_known = (unsigned int)strtoul(line, NULL, 16);
    g_anims = 1;
}
static void tell_anims(void)
{
    static unsigned int number;
    vise_str_view_t name = { "racemenu.anims", 14 };
    char *text = anims_read(her_has_dict, g_anims_known);
    if (!text) return;
    send_parts(name, ++number, (const unsigned char *)text, strlen(text), VISE_EVENT_EMIT_DEFERRED);
    free(text);
}
static void tell_tried(const char *move, const char *how) /* names of the game's files: plain letters, checked when read */
{
    anims_tried(move, how);
    char json[300];
    int n = snprintf(json, sizeof json, "{\"n\":\"%s\",\"h\":\"%s\"}", move, how);
    vise_str_view_t name = { "racemenu.tried", 14 }, p = { json, (size_t)n };
    if (n > 0 && (size_t)n < sizeof json && !strpbrk(move, "\\\"")) g_host->emit_event(g_host->ctx, name, p, VISE_EVENT_EMIT_DEFERRED);
}
static void tell_at(const char *move, float at)
{
    char json[260];
    int n = snprintf(json, sizeof json, "{\"n\":\"%s\",\"p\":%.5f}", move, at == at ? at : -1);
    vise_str_view_t name = { "racemenu.clip", 13 }, p = { json, (size_t)n };
    if (n > 0 && (size_t)n < sizeof json && !strpbrk(move, "\\\"")) g_host->emit_event(g_host->ctx, name, p, VISE_EVENT_EMIT_NONE);
}
static void VISE_CALL on_pointer(void *user, vise_str_view_t name, vise_str_view_t payload)
{
    char line[8];
    (void)user; (void)name;
    int n = payload.data ? rm_parse_cmd(payload.data, payload.len, line, sizeof line) : -1;
    InterlockedExchange(&g_point, n == 1 && line[0] == '1');
}
static void her_log(const char *t) { logf_(VISE_LOG_INFO, "racemenu: %s", t); }
static void tell_player(const char *t) /* plain words only */
{
    char json[300];
    vise_str_view_t name = { "racemenu.said", 13 }, p = { json, (size_t)snprintf(json, sizeof json, "{\"t\":\"%s\"}", t) };
    g_host->emit_event(g_host->ctx, name, p, VISE_EVENT_EMIT_DEFERRED);
}

static void VISE_CALL on_pics(void *user, vise_str_view_t name, vise_str_view_t payload)
{
    char line[1024];
    (void)user; (void)name;
    int n = payload.data ? rm_parse_cmd(payload.data, payload.len, line, sizeof line - 1) : -1;
    if (n <= 0) return;
    line[n] = 0;
    pics_cmd(line);
}
static void tell_pics(void)
{
    static unsigned int number;
    vise_str_view_t name = { "racemenu.pics", 13 };
    char *text;
    while ((text = pics_answer()) != NULL) {
        send_parts(name, ++number, (const unsigned char *)text, strlen(text), VISE_EVENT_EMIT_DEFERRED);
        free(text);
    }
}

static void VISE_CALL on_tick(void *user, double dt)
{
    (void)user;
    if (g_solo) {
        if ((LONG64)GetTickCount64() - g_word > 4000) solo(0);
        tell_pics();
        tick_input();
        her_tick(0);
        return;
    }
    if (!g_read) {
        if (g_wrong || !(dt > 0)) return;
        g_wait += dt;
        if (g_wait < 3.0) return;
        g_wait = 0;
        find_engine();
        return;
    }
    carry(0);
    carry(1);
    carry(2);
    tell_pics();
    if (g_anims) { g_anims = 0; tell_anims(); }
    tick_input();
    if (g_move[0]) { her_move(g_move); g_move[0] = 0; }
    her_tick(g_open && (LONG64)GetTickCount64() - g_word <= 4000);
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
    info->author.data = "Open RaceMenu Port"; info->author.len = 18;
    g_room = 65536;
    g_buf = (unsigned char *)malloc(g_room);
    if (!g_buf) return VISE_ERR_NOT_SUPPORTED;
    g_host = host;
    vise_str_view_t ev = { "racemenu.cmd", 12 }, ev_move = { "racemenu.move", 13 };
    if (HAS(invoke_native)) her_bind(host, her_log);
    else logf_(VISE_LOG_WARN, "racemenu: this VISE has no natives: no protection and no moves");
    her_says = tell_player;
    her_tried = tell_tried;
    her_at = tell_at;
    anims_bind(her_log);
    pics_bind(her_log, input_window);
    vise_str_view_t ev_pics = { "racemenu.pics.cmd", 17 };
    host->subscribe_event(host->ctx, ev_pics, on_pics, NULL, &g_sub_pics);
    vise_str_view_t ev_pointer = { "racemenu.pointer", 16 };
    host->subscribe_event(host->ctx, ev_pointer, on_pointer, NULL, &g_sub_pointer);
    vise_str_view_t ev_anims = { "racemenu.anims.ask", 18 };
    host->subscribe_event(host->ctx, ev_anims, on_anims, NULL, &g_sub_anims);
    host->subscribe_event(host->ctx, ev_move, on_move, NULL, &g_sub_move);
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
    if (HAS(unsubscribe_event) && vise_handle_valid(g_sub_move)) host->unsubscribe_event(host->ctx, g_sub_move);
    if (HAS(unsubscribe_event) && vise_handle_valid(g_sub_pics)) host->unsubscribe_event(host->ctx, g_sub_pics);
    if (HAS(unsubscribe_event) && vise_handle_valid(g_sub_pointer)) host->unsubscribe_event(host->ctx, g_sub_pointer);
    if (HAS(unsubscribe_event) && vise_handle_valid(g_sub_anims)) host->unsubscribe_event(host->ctx, g_sub_anims);
    if (HAS(unregister_tick) && vise_handle_valid(g_tick)) host->unregister_tick(host->ctx, g_tick);
    set_open(0);
    her_tick(0);
    InterlockedExchange(&g_pad_shut, 0);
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
