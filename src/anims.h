/* anims: the animations to look at, from the lists in scripts\racemenu\animations. See anims.c. */
#ifndef ANIMS_H
#define ANIMS_H
void anims_bind(void (*log)(const char *text));
/* The lists: "id", the id, and then a line each: kind, group, name in the files, what for, how it went ("-": not tried).
 * NULL when nothing changed since the answer with the id `known`. free() it. */
char *anims_read(int (*has_dict)(unsigned int hash), unsigned int known);
void anims_tried(const char *name, const char *how); /* kept in tried.tsv beside the lists, when a list has the name */
#endif
