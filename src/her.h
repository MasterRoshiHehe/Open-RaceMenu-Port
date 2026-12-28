/* her: nobody can hurt the character while the menu is open, and moves to look at. See her.c. */
#ifndef HER_H
#define HER_H
#include <stddef.h>
#include "vise.h"

void her_bind(const vise_host_api_v1 *host, void (*log)(const char *text));
void her_tick(int open);             /* every tick; open: the menu is there and its script is alive */
void her_look(const char *text, size_t len); /* where her bones are, as vi_body says it */
void her_move(const char *what);     /* "still", "walk", "run", "sprint", or a scenario, a dictionary, a clip and a name:
                                        "0xA9227024 1234abcd 44e21c90\tName"; 0x0: only the clip */
extern void (*her_says)(const char *text); /* for the player */
#endif
