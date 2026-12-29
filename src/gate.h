/* gate: keeps keyboard and controller from everything else in the process while the menu is open. See gate.c. */
#ifndef GATE_H
#define GATE_H
#include <windows.h>

enum { PAD_UP = 1, PAD_DOWN = 2, PAD_LEFT = 4, PAD_RIGHT = 8, PAD_START = 0x10, PAD_BACK = 0x20, PAD_LS = 0x40, PAD_RS = 0x80,
       PAD_LB = 0x100, PAD_RB = 0x200, PAD_A = 0x1000, PAD_B = 0x2000, PAD_X = 0x4000, PAD_Y = 0x8000,
       PAD_LT = 0x10000, PAD_RT = 0x20000, PAD_GUIDE = 0x40000, PAD_TOUCH = 0x80000 }; /* the first 16 bits as in XInput */
typedef struct { int buttons; double lx, ly, rx, ry; } pad_t; /* up and right are positive */

extern volatile LONG g_shut;         /* the menu takes all input */
extern volatile LONG g_pad_shut;     /* the controller too: only once the menu has read it itself */
extern volatile LONG g_sticks_free;  /* but its two sticks are for whoever has the camera */
extern volatile LONG g_key_shut[256]; /* still held since the menu closed: hidden until it is let go */

int gate_install(char *report, int room); /* once; what is not there is left out. Returns how many functions are hooked */
int gate_passes(unsigned int vk);    /* a key the menu leaves alone */
void gate_me(int which, int on);     /* this thread sees the real state. which: 0 or 1, one thread each */
int gate_key(int vk);                /* the real key, for a thread that is not one of these */
/* The way the mouse went and its wheel since the last question, as somebody in this process read them raw; count: how
 * many reports ever. For when the arrow itself is held in place. */
void gate_raw_mouse(int *dx, int *dy, int *wheel, int *count);
/* From the thread of the game's window: this pointer, whatever the game or a mod sets there; NULL: theirs again. */
void gate_pointer(HCURSOR c);
int gate_read_pad(pad_t *out);       /* the real controller. 0: none found */
#endif
