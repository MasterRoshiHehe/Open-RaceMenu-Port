/* pointer: the menu's own arrow as a Windows mouse pointer. */
#ifndef POINTER_H
#define POINTER_H
#include <windows.h>
/* scripts\racemenu\pointer.png, as high as the menu draws it on a window that is `window_height` high; its tip points.
 * NULL: not to be had. Slow the first time, so not for the game's thread. */
HCURSOR pointer_make(int window_height);
#endif
