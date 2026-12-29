/* her: nobody can hurt the character while the menu is open, and moves to look at. See her.c. */
#ifndef HER_H
#define HER_H
#include <stddef.h>
#include "vise.h"

void her_bind(const vise_host_api_v1 *host, void (*log)(const char *text));
void her_tick(int open);             /* every tick; open: the menu is there and its script is alive */
void her_look(const char *text, size_t len); /* where her bones are, as vi_body says it */
int her_has_dict(unsigned int hash);  /* the game has such a dictionary of clips */
void her_move(const char *what);     /* "still", "walk", "run", "sprint", or a scenario, a dictionary, a clip and a name:
                                        "0xA9227024 1234abcd 44e21c90\tName"; 0x0: only the clip;
                                        or a mood of the face: "face 1234abcd\tName" */
extern void (*her_says)(const char *text); /* for the player */
extern void (*her_at)(const char *move, float at);   /* a clip of the lists: where in it she is, 0 to 1 */
extern void (*her_tried)(const char *name, const char *how); /* how a move went: "plays", "shown", "missing", "not loaded", "no start" */
#endif
