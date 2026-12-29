/* The animations to look at. Every *.txt in scripts\racemenu\animations is a list, read anew each time the menu's list
 * opens, so that a mod can bring one of its own:
 *
 *   # a remark
 *   [Undressing > Swim bag]                       the group that the lines below are in
 *   clip      dictionary/clip     what for        a clip of the game
 *   scenario  name                what for        a scenario of the game
 *   face      name                what for        a mood of the face
 *
 * A clip whose text ends with its length, "takes a top off [28.467 s]", gets a timer in the menu while it plays.
 *
 * How each one went is kept beside them in tried.tsv: the name and "plays", "shown", "missing", "not loaded" or "no start";
 * the last line of a name counts.
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "anims.h"

#define MOST 600000                 /* bytes of one file, and of the whole answer */
static void (*g_log)(const char *);
static wchar_t g_dir[MAX_PATH + 40];
static char *g_last;                /* the last answer */
static char *g_tried;               /* tried.tsv, with a line end before the first line */

static wchar_t *tried_path(void)
{
    static wchar_t path[MAX_PATH + 60];
    swprintf(path, sizeof path / sizeof *path, L"%ls\\tried.tsv", g_dir);
    return path;
}

static void read_tried(void)
{
    FILE *f = _wfopen(tried_path(), L"rb");
    size_t n = 0;
    free(g_tried);
    g_tried = (char *)malloc(MOST + 2);
    if (g_tried) {
        g_tried[0] = '\n';
        if (f) n = fread(g_tried + 1, 1, MOST, f);
        g_tried[n + 1] = 0;
    }
    if (f) fclose(f);
}

/* How it went the last time, "-" when it was not tried. */
static void how_of(const char *name, char *how, size_t room)
{
    char find[200];
    const char *at = g_tried, *got = NULL;
    size_t n;
    int len = snprintf(find, sizeof find, "\n%s\t", name);
    strcpy(how, "-");
    if (!at || len <= 0 || (size_t)len >= sizeof find) return;
    while ((at = strstr(at, find)) != NULL) { at += len; got = at; at--; }
    if (!got) return;
    n = strcspn(got, "\r\n\t");
    if (n && n < room) { memcpy(how, got, n); how[n] = 0; }
}

void anims_tried(const char *name, const char *how)
{
    char find[260], old[24];
    FILE *f;
    int n = snprintf(find, sizeof find, "\t%s\t", name);
    if (!g_last || n <= 0 || (size_t)n >= sizeof find || !strstr(g_last, find)) return; /* one of the menu's own */
    how_of(name, old, sizeof old);
    if (!strcmp(old, how)) return;
    f = _wfopen(tried_path(), L"ab");
    if (!f) return;
    fprintf(f, "%s\t%s\n", name, how);
    fclose(f);
    read_tried();
}

static unsigned int joaat(const char *s, size_t n)
{
    unsigned int h = 0;
    while (n--) {
        unsigned char c = (unsigned char)*s++;
        h += c >= 'A' && c <= 'Z' ? c + 32 : c;
        h += h << 10; h ^= h >> 6;
    }
    h += h << 3; h ^= h >> 11; h += h << 15;
    return h;
}

void anims_bind(void (*log)(const char *text))
{
    HMODULE self = NULL;
    wchar_t *cut;
    int up;
    g_log = log;
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, (LPCWSTR)(void *)&anims_bind, &self);
    GetModuleFileNameW(self, g_dir, MAX_PATH);
    for (up = 0; up < 2 && (cut = wcsrchr(g_dir, L'\\')) != NULL; up++) *cut = 0; /* the file, and plugins */
    if (wcslen(g_dir) + 30 < MAX_PATH) wcscat(g_dir, L"\\scripts\\racemenu\\animations");
}

static char *trim(char *s)
{
    size_t n;
    while (*s == ' ' || *s == '\t') s++;
    n = strlen(s);
    while (n && strchr(" \t\r", s[n - 1])) s[--n] = 0;
    return s;
}

/* "A > B" as the menu has it: "A>B". */
static void tidy(const char *from, char *to, size_t room)
{
    size_t n = 0;
    while (*from && n + 1 < room) {
        if (*from == '>') {
            while (n && to[n - 1] == ' ') n--;
            to[n++] = *from++;
            while (*from == ' ') from++;
        } else to[n++] = *from++;
    }
    to[n] = 0;
}

static int read_list(const wchar_t *path, const char *file, char **out, size_t *len, int (*has_dict)(unsigned int))
{
    static char text[MOST + 1];
    char group[160] = "", say[300], *line, *next;
    int number = 0, good = 0, last_there = 1;
    unsigned int last = 0;
    size_t n;
    FILE *f = _wfopen(path, L"rb");
    if (!f) return 0;
    n = fread(text, 1, MOST, f);
    fclose(f);
    text[n] = 0;
    line = text;
    if (!strncmp(line, "\xEF\xBB\xBF", 3)) line += 3;
    for (; line; line = next) {
        char *kind, *name, *what, *slash, *more;
        int there = 1, clip;
        char how[24];
        next = strchr(line, '\n');
        if (next) *next++ = 0;
        number++;
        kind = trim(line);
        if (!*kind || *kind == '#') continue;
        n = strlen(kind);
        if (*kind == '[' && kind[n - 1] == ']') { kind[n - 1] = 0; tidy(trim(kind + 1), group, sizeof group); continue; }
        name = kind + strcspn(kind, " \t");
        if (*name) *name++ = 0;
        name = trim(name);
        what = name + strcspn(name, " \t");
        if (*what) *what++ = 0;
        what = trim(what);
        for (more = what; *more; more++) if (*more == '\t') *more = ' ';
        clip = !strcmp(kind, "clip");
        slash = strchr(name, '/');
        if ((!clip && strcmp(kind, "scenario") && strcmp(kind, "face")) || !*name || strlen(name) > 180 || strlen(what) > 200
            || (clip && (!slash || !slash[1]))) {
            snprintf(say, sizeof say, "animations: line %d of %s is left out", number, file);
            if (g_log) g_log(say);
            continue;
        }
        if (clip && has_dict) {     /* asked once for the clips of one dictionary */
            unsigned int hash = joaat(name, (size_t)(slash - name));
            if (hash != last) { last = hash; last_there = has_dict(hash) != 0; }
            there = last_there;
        }
        how_of(name, how, sizeof how);
        if (!there) strcpy(how, "missing");
        else if (!strcmp(how, "missing")) strcpy(how, "-");
        if (*len > MOST * 4) break;
        more = (char *)realloc(*out, *len + strlen(group) + strlen(name) + strlen(what) + 64);
        if (!more) break;
        *out = more;
        *len += (size_t)sprintf(*out + *len, "%s\t%s\t%s\t%s\t%s\n", kind, group, name, what, how);
        good++;
    }
    return good;
}

char *anims_read(int (*has_dict)(unsigned int hash), unsigned int known)
{
    wchar_t path[MAX_PATH * 2 + 60];
    WIN32_FIND_DATAW d;
    HANDLE h;
    char *out = _strdup("id\t00000000\n"), say[300], file[200], id[9];
    size_t len = 12, i;
    unsigned int sum = 2166136261u;
    if (!out) return NULL;
    read_tried();
    swprintf(path, sizeof path / sizeof *path, L"%ls\\*.txt", g_dir);
    h = FindFirstFileW(path, &d);
    if (h != INVALID_HANDLE_VALUE) do {
        int n;
        if (d.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
        swprintf(path, sizeof path / sizeof *path, L"%ls\\%ls", g_dir, d.cFileName);
        if (!WideCharToMultiByte(CP_UTF8, 0, d.cFileName, -1, file, sizeof file, NULL, NULL)) strcpy(file, "a list");
        n = read_list(path, file, &out, &len, has_dict);
        snprintf(say, sizeof say, "animations: %d of %s", n, file);
        if (g_log) g_log(say);
    } while (FindNextFileW(h, &d));
    if (h != INVALID_HANDLE_VALUE) FindClose(h);
    for (i = 12; i < len; i++) sum = (sum ^ (unsigned char)out[i]) * 16777619u;
    snprintf(id, sizeof id, "%08x", sum | 1);
    memcpy(out + 3, id, 8);
    free(g_last);
    g_last = _strdup(out);
    if (known == (sum | 1)) { free(out); return NULL; }
    return out;
}
