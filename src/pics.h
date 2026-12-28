/* The small pictures of the menu's lists: taken from the screen while the script puts one choice after the other on. */
#ifndef RM_PICS_H
#define RM_PICS_H
#include <windows.h>

/* log: a line for VISE's log. front: the game's window if it is in front, else NULL. Both from any thread. */
void pics_bind(void (*log)(const char *), HWND (*front)(void));
/* Fields parted by tabs:
 *   index <list>                                              what pictures there are
 *   take <list> <name> <x> <y> <w> <h> <least ms> <most ms>   the place as parts of the window, 0 to 1
 *   end                                                       writes what was taken */
void pics_cmd(const char *line);
/* The next answer, or NULL; the caller frees it. The first line says what it is:
 *   index <list>, then lines <name> <file> <column> <row> <columns> <rows>
 *   took <list> <name> <ok | front | fail>
 *   ended <how many> */
char *pics_answer(void);
#endif
