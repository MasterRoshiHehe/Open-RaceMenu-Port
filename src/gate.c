/* gate.c: while the menu is open, other mods' hotkeys must not fire.
 *
 * Mods ask Windows, XInput or SDL directly whether a key or button is down, so no message and no low level
 * hook can keep it from them. Here the functions they ask are detoured (MinHook, BSD licence): while the menu
 * is open they answer "nothing is pressed". The menu itself reads the real state from its own threads.
 *
 * The detours go in when the menu opens for the first time and stay; with the menu closed they only pass on.
 *
 * Not covered: a mod that reads the controller as a USB device itself, or asks the game's own controls.
 */
#define WIN32_LEAN_AND_MEAN
#define PSAPI_VERSION 2
#include "gate.h"
#include <mmsystem.h>
#include <psapi.h>
#include <stdio.h>
#include <string.h>
#include "../third_party/minhook/include/MinHook.h"

volatile LONG g_shut, g_pad_shut, g_sticks_free, g_key_shut[256];
static volatile DWORD g_me[2];

void gate_me(int which, int on) { g_me[which] = on ? GetCurrentThreadId() : 0; }

static int is_me(void)
{
    DWORD t = GetCurrentThreadId();
    return t == g_me[0] || t == g_me[1];
}

/* Print Screen, Scroll Lock (the clip report's key) and the volume keys. */
int gate_passes(unsigned int vk) { return vk == VK_SNAPSHOT || vk == VK_SCROLL || (vk >= VK_VOLUME_MUTE && vk <= VK_LAUNCH_APP2); }

static int key_hidden(int vk)
{
    if (vk < 0 || vk > 255 || (!g_shut && !g_key_shut[vk])) return 0;
    return !gate_passes((unsigned int)vk) && !is_me();
}
static int pad_hidden(void) { return g_pad_shut && !is_me(); }

/* Keyboard ------------------------------------------------------------------- */

static SHORT(WINAPI *real_async)(int);
static SHORT(WINAPI *real_state)(int);
static BOOL(WINAPI *real_all)(PBYTE);
static UINT(WINAPI *real_raw)(HRAWINPUT, UINT, LPVOID, PUINT, UINT);
static UINT(WINAPI *real_raws)(PRAWINPUT, PUINT, UINT);

static SHORT WINAPI my_async(int vk) { return key_hidden(vk) ? 0 : real_async(vk); }
static SHORT WINAPI my_state(int vk) { SHORT s = real_state(vk); return key_hidden(vk) ? (SHORT)(s & 1) : s; } /* 1: Caps Lock is on */
static BOOL WINAPI my_all(PBYTE keys)
{
    BOOL ok = real_all(keys);
    int i;
    if (ok && keys) for (i = 0; i < 256; i++) if ((keys[i] & 0x80) && key_hidden(i)) keys[i] &= 1;
    return ok;
}

int gate_key(int vk) { return ((real_async ? real_async(vk) : GetAsyncKeyState(vk)) & 0x8000) != 0; }

/* The menu's pointer: the game takes the pointer away each time the mouse moves. */
static HCURSOR (WINAPI *real_pointer)(HCURSOR);
static HCURSOR volatile pointer, pointer_theirs;
static volatile DWORD pointer_thread;
static HCURSOR WINAPI my_pointer(HCURSOR c)
{
    if (pointer && GetCurrentThreadId() == pointer_thread) {
        HCURSOR was = pointer_theirs;
        pointer_theirs = c;
        real_pointer(pointer);
        return was;
    }
    return real_pointer(c);
}
void gate_pointer(HCURSOR c)
{
    if (!real_pointer) return;
    if (c) {
        HCURSOR was = real_pointer(c);
        if (!pointer) pointer_theirs = was;
        pointer_thread = GetCurrentThreadId();
        pointer = c;
    } else if (pointer) {
        pointer = NULL;
        real_pointer(pointer_theirs);
    }
}

/* What the raw reports say of the mouse, for the menu. Several may read the same report, by its handle. */
static volatile LONG raw_dx, raw_dy, raw_wheel, raw_count;
static void note_mouse(const RAWINPUT *r, HRAWINPUT h)
{
    static volatile LONG64 seen[4];
    static volatile LONG at;
    const RAWMOUSE *m = &r->data.mouse;
    int i;
    if (r->header.dwType != RIM_TYPEMOUSE) return;
    if (h) { /* Windows gives a handle again later, so the time of the message belongs to it */
        LONG64 who = (LONG64)(ULONG_PTR)h ^ (LONG64)GetMessageTime() << 32;
        for (i = 0; i < 4; i++) if (seen[i] == who) return;
        InterlockedExchange64(&seen[InterlockedIncrement(&at) & 3], who);
    }
    InterlockedIncrement(&raw_count);
    if (!(m->usFlags & MOUSE_MOVE_ABSOLUTE)) {
        InterlockedExchangeAdd(&raw_dx, m->lLastX);
        InterlockedExchangeAdd(&raw_dy, m->lLastY);
    }
    if (m->usButtonFlags & RI_MOUSE_WHEEL) InterlockedExchangeAdd(&raw_wheel, (SHORT)m->usButtonData);
}
void gate_raw_mouse(int *dx, int *dy, int *wheel, int *count)
{
    *dx = InterlockedExchange(&raw_dx, 0);
    *dy = InterlockedExchange(&raw_dy, 0);
    *wheel = InterlockedExchange(&raw_wheel, 0);
    *count = raw_count;
}

/* Presses become releases, the way becomes none. Releases stay, so nothing hangs. */
static void quiet(RAWINPUT *r)
{
    if (r->header.dwType == RIM_TYPEKEYBOARD) {
        RAWKEYBOARD *k = &r->data.keyboard;
        if (gate_passes(k->VKey)) return;
        k->Flags |= RI_KEY_BREAK;
        k->Message = k->Message == WM_SYSKEYDOWN ? WM_SYSKEYUP : k->Message == WM_KEYDOWN ? WM_KEYUP : k->Message;
    } else if (r->header.dwType == RIM_TYPEMOUSE) {
        RAWMOUSE *m = &r->data.mouse;
        m->usButtonFlags &= (USHORT)~(RI_MOUSE_LEFT_BUTTON_DOWN | RI_MOUSE_RIGHT_BUTTON_DOWN | RI_MOUSE_MIDDLE_BUTTON_DOWN
                                      | RI_MOUSE_BUTTON_4_DOWN | RI_MOUSE_BUTTON_5_DOWN | RI_MOUSE_WHEEL | 0x0800);
        if (!(m->usFlags & MOUSE_MOVE_ABSOLUTE)) m->lLastX = m->lLastY = 0;
    }
}
static UINT WINAPI my_raw(HRAWINPUT h, UINT what, LPVOID out, PUINT size, UINT header)
{
    UINT n = real_raw(h, what, out, size, header);
    if (g_shut && what == RID_INPUT && out && n != (UINT)-1 && n >= sizeof(RAWINPUTHEADER) + sizeof(RAWKEYBOARD)) {
        note_mouse((RAWINPUT *)out, h);
        quiet((RAWINPUT *)out);
    }
    return n;
}
static UINT WINAPI my_raws(PRAWINPUT out, PUINT size, UINT header)
{
    UINT n = real_raws(out, size, header), i;
    RAWINPUT *r = out;
    if (g_shut && out && n != (UINT)-1)
        for (i = 0; i < n; i++) {
            note_mouse(r, NULL);
            quiet(r);
            r = (RAWINPUT *)(((ULONG_PTR)r + r->header.dwSize + 7) & ~(ULONG_PTR)7);
        }
    return n;
}

/* Controller ----------------------------------------------------------------- */

typedef struct { DWORD packet; WORD buttons; BYTE lt, rt; SHORT lx, ly, rx, ry; } xstate_t;
typedef DWORD(WINAPI *fn_xget)(DWORD, xstate_t *);
typedef DWORD(WINAPI *fn_xkey)(DWORD, DWORD, void *);

/* Several XInput libraries can be loaded, and each needs its own way back. */
#define SLOTS 8
static void *real_x[SLOTS];
static DWORD x_answer(int i, DWORD pad, xstate_t *s)
{
    DWORD r = ((fn_xget)real_x[i])(pad, s);
    if (r == ERROR_SUCCESS && s && pad_hidden()) {
        s->buttons = 0;
        s->lt = s->rt = 0;
        if (!g_sticks_free) s->lx = s->ly = s->rx = s->ry = 0;
    }
    return r;
}
#define X(i) static DWORD WINAPI my_x##i(DWORD pad, xstate_t *s) { return x_answer(i, pad, s); }
X(0) X(1) X(2) X(3) X(4) X(5) X(6) X(7)
static void *const my_x[SLOTS] = { my_x0, my_x1, my_x2, my_x3, my_x4, my_x5, my_x6, my_x7 };

static fn_xkey real_xkey;
static DWORD WINAPI my_xkey(DWORD pad, DWORD zero, void *out) { return pad_hidden() ? ERROR_EMPTY : real_xkey(pad, zero, out); }

typedef unsigned char sdl_bool;
static sdl_bool (*real_gp_button)(void *, int);
static SHORT (*real_gp_axis)(void *, int);
static sdl_bool (*real_joy_button)(void *, int);
static SHORT (*real_joy_axis)(void *, int);
static unsigned char (*real_joy_hat)(void *, int);
static const sdl_bool *(*real_sdl_keys)(int *);
static sdl_bool my_gp_button(void *p, int b) { return pad_hidden() ? 0 : real_gp_button(p, b); }
static SHORT my_gp_axis(void *p, int a) { return pad_hidden() && !(g_sticks_free && a >= 0 && a <= 3) ? 0 : real_gp_axis(p, a); } /* 4 and 5: the triggers */
static sdl_bool my_joy_button(void *p, int b) { return pad_hidden() ? 0 : real_joy_button(p, b); }
static unsigned char my_joy_hat(void *p, int h) { return pad_hidden() ? 0 : real_joy_hat(p, h); }
/* A plain joystick does not say which axis is a stick and which a trigger, so here and in winmm all stay hidden. */
static SHORT my_joy_axis(void *p, int a) { return pad_hidden() ? 0 : real_joy_axis(p, a); }
static const sdl_bool *my_sdl_keys(int *n)
{
    static const sdl_bool none[512];
    const sdl_bool *k = real_sdl_keys(n);
    return g_shut && (!n || *n <= 512) ? none : k;
}

static MMRESULT(WINAPI *real_joy)(UINT, LPJOYINFO);
static MMRESULT(WINAPI *real_joyex)(UINT, LPJOYINFOEX);
static MMRESULT WINAPI my_joy(UINT id, LPJOYINFO j)
{
    MMRESULT r = real_joy(id, j);
    if (r == JOYERR_NOERROR && j && pad_hidden()) { j->wXpos = j->wYpos = j->wZpos = 32767; j->wButtons = 0; }
    return r;
}
static MMRESULT WINAPI my_joyex(UINT id, LPJOYINFOEX j)
{
    MMRESULT r = real_joyex(id, j);
    if (r == JOYERR_NOERROR && j && pad_hidden()) {
        if (j->dwFlags & JOY_RETURNX) j->dwXpos = 32767;
        if (j->dwFlags & JOY_RETURNY) j->dwYpos = 32767;
        if (j->dwFlags & JOY_RETURNZ) j->dwZpos = 32767;
        if (j->dwFlags & JOY_RETURNR) j->dwRpos = 32767;
        if (j->dwFlags & JOY_RETURNU) j->dwUpos = 0; /* the triggers of a PlayStation controller rest at 0 */
        if (j->dwFlags & JOY_RETURNV) j->dwVpos = 0;
        j->dwButtons = j->dwButtonNumber = 0;
        j->dwPOV = JOY_POVCENTERED;
    }
    return r;
}

/* Putting them in ------------------------------------------------------------ */

static int g_hooks, g_missed;
static void *hook(void *target, void *mine, void **real)
{
    MH_STATUS s;
    if (!target) return NULL;
    s = MH_CreateHook(target, mine, real);
    if (s == MH_ERROR_ALREADY_CREATED) return NULL; /* two names for one function */
    if (s == MH_OK) s = MH_QueueEnableHook(target);
    if (s != MH_OK) { g_missed++; return NULL; }
    g_hooks++;
    return target;
}
static void *of(HMODULE m, const char *name) { return m ? (void *)GetProcAddress(m, name) : NULL; }

int gate_install(char *report, int room)
{
    HMODULE user = GetModuleHandleA("user32.dll"), sdl = GetModuleHandleA("SDL3.dll"), mm = GetModuleHandleA("winmm.dll"), mods[1024];
    DWORD need = 0, i;
    int slot = 0;
    MH_STATUS s;
    HMODULE self;                   /* the detours lead into this plugin, so it stays */
    if (!GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_PIN | GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, (const char *)(void *)&gate_install, &self)) {
        snprintf(report, (size_t)room, "the plugin could not be pinned");
        return 0;
    }
    s = MH_Initialize();
    if (s != MH_OK) { snprintf(report, (size_t)room, "%s", MH_StatusToString(s)); return 0; }
#define HOOK(m, name, mine, real) hook(of(m, name), (void *)(mine), (void **)&(real))
    HOOK(user, "GetAsyncKeyState", my_async, real_async);
    HOOK(user, "GetKeyState", my_state, real_state);
    HOOK(user, "GetKeyboardState", my_all, real_all);
    HOOK(user, "GetRawInputData", my_raw, real_raw);
    HOOK(user, "GetRawInputBuffer", my_raws, real_raws);
    HOOK(user, "SetCursor", my_pointer, real_pointer);
    HOOK(sdl, "SDL_GetGamepadButton", my_gp_button, real_gp_button);
    HOOK(sdl, "SDL_GetGamepadAxis", my_gp_axis, real_gp_axis);
    HOOK(sdl, "SDL_GetJoystickButton", my_joy_button, real_joy_button);
    HOOK(sdl, "SDL_GetJoystickAxis", my_joy_axis, real_joy_axis);
    HOOK(sdl, "SDL_GetJoystickHat", my_joy_hat, real_joy_hat);
    HOOK(sdl, "SDL_GetKeyboardState", my_sdl_keys, real_sdl_keys);
    HOOK(mm, "joyGetPos", my_joy, real_joy);
    HOOK(mm, "joyGetPosEx", my_joyex, real_joyex);
    if (EnumProcessModules(GetCurrentProcess(), mods, sizeof mods, &need)) {
        if (need > sizeof mods) need = sizeof mods;
        for (i = 0; i < need / sizeof mods[0]; i++) {
            char name[64];
            if (!GetModuleBaseNameA(GetCurrentProcess(), mods[i], name, sizeof name) || _strnicmp(name, "xinput", 6) != 0) continue;
            if (slot < SLOTS && hook(of(mods[i], "XInputGetState"), my_x[slot], &real_x[slot])) slot++;
            if (slot < SLOTS && hook(of(mods[i], MAKEINTRESOURCEA(100)), my_x[slot], &real_x[slot])) slot++; /* XInputGetStateEx */
            if (!real_xkey) HOOK(mods[i], "XInputGetKeystroke", my_xkey, real_xkey);
        }
    }
    s = MH_ApplyQueued();
    snprintf(report, (size_t)room, "%d functions, %d missed, SDL %s, XInput %d, %s", g_hooks, g_missed, sdl ? "yes" : "no", slot,
             MH_StatusToString(s));
    return s == MH_OK ? g_hooks : 0;
}

/* The menu's own look at the controller --------------------------------------- */

static double stick(int v, int dead)
{
    int a = v < 0 ? -v : v;
    double r = a <= dead ? 0 : (double)(a - dead) / (32767 - dead);
    if (r > 1) r = 1;
    return v < 0 ? -r : r;
}
static void sticks(pad_t *p, int lx, int ly, int rx, int ry)
{
    p->lx = stick(lx, 7849); p->ly = stick(ly, 7849);
    p->rx = stick(rx, 8689); p->ry = stick(ry, 8689);
}

/* As VISE's scripts do: the SDL that the runtime has loaded, a PlayStation controller before the others. */
static int read_sdl(pad_t *out)
{
    static HMODULE sdl;
    static unsigned int (*was_init)(unsigned int), *(*pads)(int *);
    static void *(*from_id)(unsigned int), (*release)(void *), (*lock)(void), (*unlock)(void);
    static int (*type)(void *);
    static sdl_bool (*button)(void *, int);
    static SHORT (*axis)(void *, int);
    static const int bits[21] = { PAD_A, PAD_B, PAD_X, PAD_Y, PAD_BACK, PAD_GUIDE, PAD_START, PAD_LS, PAD_RS, PAD_LB, PAD_RB,
                                  PAD_UP, PAD_DOWN, PAD_LEFT, PAD_RIGHT, 0, 0, 0, 0, 0, PAD_TOUCH };
    int n = 0, i, best = -1;
    void *pad = NULL;
    if (!sdl) {
        HMODULE m = GetModuleHandleA("SDL3.dll");
        if (!m) return 0;
#define GET(f, name) (*(void **)&(f) = of(m, name))
        if (!GET(was_init, "SDL_WasInit") || !GET(pads, "SDL_GetGamepads") || !GET(from_id, "SDL_GetGamepadFromID")
            || !GET(release, "SDL_free") || !GET(lock, "SDL_LockJoysticks") || !GET(unlock, "SDL_UnlockJoysticks")
            || !GET(type, "SDL_GetGamepadType") || !GET(button, "SDL_GetGamepadButton") || !GET(axis, "SDL_GetGamepadAxis")) return 0;
        sdl = m;
    }
    if (!(was_init(0x2000) & 0x2000)) return 0;
    lock();
    unsigned int *ids = pads(&n);
    for (i = 0; ids && i < n; i++) {
        void *p = ids[i] ? from_id(ids[i]) : NULL;
        int t = p ? type(p) : 0, rank = t >= 4 && t <= 6 ? 3 : t >= 7 ? 2 : 1;
        if (p && rank > best) { best = rank; pad = p; }
    }
    if (ids) release(ids);
    if (pad) {
        memset(out, 0, sizeof *out);
        for (i = 0; i < 21; i++) if (bits[i] && button(pad, i)) out->buttons |= bits[i];
        if (axis(pad, 4) > 3855) out->buttons |= PAD_LT;
        if (axis(pad, 5) > 3855) out->buttons |= PAD_RT;
        sticks(out, axis(pad, 0), -axis(pad, 1), axis(pad, 2), -axis(pad, 3));
    }
    unlock();
    return pad != NULL;
}

static int read_xinput(pad_t *out)
{
    static const char *const names[3] = { "xinput1_4.dll", "xinput9_1_0.dll", "xinput1_3.dll" };
    static fn_xget get;
    static DWORD at = 4;
    static ULONGLONG next;
    xstate_t s;
    DWORD i;
    if (!get) for (i = 0; i < 3 && !get; i++) get = (fn_xget)of(GetModuleHandleA(names[i]), "XInputGetState");
    if (!get) return 0;
    memset(&s, 0, sizeof s);
    if (at >= 4 || get(at, &s) != ERROR_SUCCESS) {
        at = 4;                     /* asking for one that is not there is slow */
        if (GetTickCount64() < next) return 0;
        next = GetTickCount64() + 1000;
        for (i = 0; i < 4 && at == 4; i++) if (get(i, &s) == ERROR_SUCCESS) at = i;
        if (at == 4) return 0;
    }
    memset(out, 0, sizeof *out);
    out->buttons = s.buttons & 0xF3FF;
    if (s.lt > 30) out->buttons |= PAD_LT;
    if (s.rt > 30) out->buttons |= PAD_RT;
    sticks(out, s.lx, s.ly, s.rx, s.ry);
    return 1;
}

int gate_read_pad(pad_t *out)
{
    int ok;
    gate_me(1, 1);
    ok = read_sdl(out) || read_xinput(out);
    gate_me(1, 0);
    return ok;
}
