/* The pictures of the menu's lists, see pics.h.
 *
 * They lie in scripts\racemenu\previews, beside the menu's icons: sheets of up to 8 x 8 pictures (JPEG) and index.txt with
 * a line per picture. VISE keeps an image for as long as the game runs, by its name, so a sheet is never written twice:
 * new pictures come in new sheets, and the last line about a name counts. Sheets that no line names any more are deleted
 * when the list is read the first time.
 *
 * Reading the screen (DXGI desktop duplication, else GDI) and writing the files run on a thread of their own, which ends
 * when there is nothing to do.
 */
#define COBJMACROS
#define CINTERFACE
#include <windows.h>
#include <objbase.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <wincodec.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "pics.h"

enum { CELL_W = 200, CELL_H = 240, ACROSS = 8, SHEET = 64, SIG_W = 20, SIG_H = 24, SIG = SIG_W * SIG_H, QUALITY = 88 };

static void (*g_log)(const char *);
static HWND (*g_front)(void);
static CRITICAL_SECTION g_cs;       /* all below, but the sheet and the screen, which are the thread's */
static HANDLE g_wake;
static wchar_t g_dir[MAX_PATH];

typedef struct { char list[48], name[128], file[32]; int at, cols, rows; } pic_t;
static pic_t *g_pics;
static int g_n, g_room, g_read;

typedef struct job { struct job *next; char line[1]; } job_t;
static job_t *g_jobs, *g_said;
static int g_running;

static void say_(const char *fmt, ...)
{
    char buf[300];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    if (g_log) g_log(buf);
}

static void push(job_t **list, const char *line)
{
    size_t n = strlen(line);
    job_t *j = (job_t *)malloc(sizeof *j + n);
    if (!j) return;
    j->next = NULL;
    memcpy(j->line, line, n + 1);
    EnterCriticalSection(&g_cs);
    while (*list) list = &(*list)->next;
    *list = j;
    LeaveCriticalSection(&g_cs);
}
static char *pop(job_t **list)
{
    job_t *j;
    size_t n;
    EnterCriticalSection(&g_cs);
    j = *list;
    if (j) *list = j->next;
    LeaveCriticalSection(&g_cs);
    if (!j) return NULL;
    n = strlen(j->line);
    memmove(j, j->line, n + 1);     /* one block to free for the caller */
    return (char *)j;
}

/* The next field of a line. */
static char *field(char **s)
{
    char *at = *s, *end = strchr(at, '\t');
    if (end) { *end = 0; *s = end + 1; } else *s = at + strlen(at);
    return at;
}

/* The list of pictures -------------------------------------------------------- */

static void path_of(wchar_t *out, const char *file)
{
    _snwprintf(out, MAX_PATH, L"%ls\\%hs", g_dir, file);
    out[MAX_PATH - 1] = 0;
}

/* Only names this file gives: p-<8 hex>-<number>.jpg */
static int is_sheet(const char *f)
{
    unsigned int a;
    int b, n = 0;
    return sscanf(f, "p-%8x-%d.jpg%n", &a, &b, &n) == 2 && n > 0 && f[n] == 0;
}

static void keep(const pic_t *p)
{
    int i;
    for (i = 0; i < g_n; i++) if (!strcmp(g_pics[i].list, p->list) && !strcmp(g_pics[i].name, p->name)) { g_pics[i] = *p; return; }
    if (g_n == g_room) {
        int room = g_room ? g_room * 2 : 512;
        pic_t *more = (pic_t *)realloc(g_pics, sizeof *more * (size_t)room);
        if (!more) return;
        g_pics = more;
        g_room = room;
    }
    g_pics[g_n++] = *p;
}

static int print(FILE *f, const pic_t *p)
{
    return fprintf(f, "%s\t%s\t%s\t%d\t%d\t%d\n", p->list, p->name, p->file, p->at, p->cols, p->rows) > 0;
}

static void read_all(void)
{
    char line[400];
    wchar_t path[MAX_PATH], all[MAX_PATH];
    FILE *f;
    int lines = 0, i, gone = 0;
    WIN32_FIND_DATAW d;
    HANDLE h;
    if (g_read) return;
    g_read = 1;
    path_of(path, "index.txt");
    f = _wfopen(path, L"rb");
    if (!f) return;
    while (fgets(line, sizeof line, f)) {
        char *s = line, *list, *name, *file;
        pic_t p;
        line[strcspn(line, "\r\n")] = 0;
        memset(&p, 0, sizeof p);
        list = field(&s); name = field(&s); file = field(&s);
        p.at = atoi(field(&s)); p.cols = atoi(field(&s)); p.rows = atoi(field(&s));
        lines++;
        if (!*list || !*name || !is_sheet(file) || strlen(list) >= sizeof p.list || strlen(name) >= sizeof p.name
            || strlen(file) >= sizeof p.file || p.cols < 1 || p.cols > ACROSS || p.rows < 1 || p.at < 0 || p.at >= p.cols * p.rows) continue;
        strcpy(p.list, list); strcpy(p.name, name); strcpy(p.file, file);
        keep(&p);
    }
    fclose(f);
    /* A sheet that somebody deleted. */
    for (i = 0; i < g_n;) {
        wchar_t sheet[MAX_PATH];
        path_of(sheet, g_pics[i].file);
        if (GetFileAttributesW(sheet) == INVALID_FILE_ATTRIBUTES) { g_pics[i] = g_pics[--g_n]; gone++; } else i++;
    }
    path_of(all, "p-*.jpg");
    h = FindFirstFileW(all, &d);
    if (h != INVALID_HANDLE_VALUE) {
        do {
            char name[64];
            wchar_t sheet[MAX_PATH];
            snprintf(name, sizeof name, "%ls", d.cFileName);
            if (!is_sheet(name)) continue;
            for (i = 0; i < g_n && strcmp(g_pics[i].file, name) != 0; i++) {}
            path_of(sheet, name);
            if (i == g_n && DeleteFileW(sheet)) gone++;
        } while (FindNextFileW(h, &d));
        FindClose(h);
    }
    if (lines != g_n) {             /* written anew, without what does not count any more */
        wchar_t tmp[MAX_PATH];
        int ok = 1;
        path_of(tmp, "index.tmp");
        f = _wfopen(tmp, L"wb");
        for (i = 0; f && ok && i < g_n; i++) ok = print(f, &g_pics[i]);
        if (f && fclose(f) == 0 && ok) MoveFileExW(tmp, path, MOVEFILE_REPLACE_EXISTING);
    }
    say_("previews: %d pictures, %d old files or lines cleared", g_n, gone);
}

static void answer_index(const char *list)
{
    size_t room = 200, n;
    char *out;
    int i;
    EnterCriticalSection(&g_cs);
    read_all();
    for (i = 0; i < g_n; i++) if (!strcmp(g_pics[i].list, list)) room += strlen(g_pics[i].name) + sizeof g_pics[i].file + 40;
    out = (char *)malloc(room);
    if (out) {
        n = (size_t)snprintf(out, room, "index\t%.60s\n", list);
        for (i = 0; i < g_n; i++) {
            const pic_t *p = &g_pics[i];
            if (strcmp(p->list, list) != 0) continue;
            n += (size_t)snprintf(out + n, room - n, "%s\t%s\t%d\t%d\t%d\t%d\n", p->name, p->file, p->at % p->cols, p->at / p->cols, p->cols, p->rows);
        }
    }
    LeaveCriticalSection(&g_cs);
    if (out) push(&g_said, out);
    free(out);
}

/* The screen ------------------------------------------------------------------ */

typedef struct { BYTE *px; int w, h; } image_t; /* BGRA, from the top */

static struct {
    IDXGIOutputDuplication *dup;
    ID3D11Device *dev;
    ID3D11DeviceContext *ctx;
    RECT monitor;
    int gdi;                        /* the other way does not work here */
} s;

static void screen_close(void)
{
    if (s.dup) IDXGIOutputDuplication_Release(s.dup);
    if (s.ctx) ID3D11DeviceContext_Release(s.ctx);
    if (s.dev) ID3D11Device_Release(s.dev);
    s.dup = NULL; s.ctx = NULL; s.dev = NULL;
}

/* Nothing at all in the picture: some screens can not be read this way. */
static int black(const BYTE *sig)
{
    int i, sum = 0;
    for (i = 0; i < SIG * 4; i++) if ((i & 3) != 3) sum += sig[i];
    return sum < SIG * 3;
}

static HRESULT screen_open(POINT c)
{
    IDXGIFactory1 *fac = NULL;
    IDXGIAdapter1 *ad = NULL;
    IDXGIOutput *op = NULL;
    IDXGIOutput1 *op1 = NULL;
    DXGI_OUTPUT_DESC od;
    UINT ai, oi;
    HRESULT hr = CreateDXGIFactory1(&IID_IDXGIFactory1, (void **)&fac);
    if (FAILED(hr)) return hr;
    hr = DXGI_ERROR_NOT_FOUND;
    for (ai = 0; !op && IDXGIFactory1_EnumAdapters1(fac, ai, &ad) == S_OK; ai++) {
        for (oi = 0; IDXGIAdapter1_EnumOutputs(ad, oi, &op) == S_OK; oi++) {
            if (SUCCEEDED(IDXGIOutput_GetDesc(op, &od)) && od.AttachedToDesktop && PtInRect(&od.DesktopCoordinates, c)) break;
            IDXGIOutput_Release(op); op = NULL;
        }
        if (!op) { IDXGIAdapter1_Release(ad); ad = NULL; }
    }
    if (op && (od.Rotation == DXGI_MODE_ROTATION_IDENTITY || od.Rotation == DXGI_MODE_ROTATION_UNSPECIFIED)) {
        s.monitor = od.DesktopCoordinates;
        hr = D3D11CreateDevice((IDXGIAdapter *)ad, D3D_DRIVER_TYPE_UNKNOWN, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &s.dev, NULL, &s.ctx);
        if (SUCCEEDED(hr)) hr = IDXGIOutput_QueryInterface(op, &IID_IDXGIOutput1, (void **)&op1);
        if (SUCCEEDED(hr)) hr = IDXGIOutput1_DuplicateOutput(op1, (IUnknown *)s.dev, &s.dup);
    }
    if (op1) IDXGIOutput1_Release(op1);
    if (op) IDXGIOutput_Release(op);
    if (ad) IDXGIAdapter1_Release(ad);
    IDXGIFactory1_Release(fac);
    if (FAILED(hr)) screen_close();
    return hr;
}

/* The part of a frame that was asked for. 1: there it is. 0: nothing new on the screen. */
static HRESULT frame_part(RECT r, BYTE *out, int *news)
{
    DXGI_OUTDUPL_FRAME_INFO fi;
    IDXGIResource *res = NULL;
    ID3D11Texture2D *tex = NULL, *stage = NULL;
    D3D11_TEXTURE2D_DESC d;
    D3D11_MAPPED_SUBRESOURCE m;
    D3D11_BOX box = { (UINT)(r.left - s.monitor.left), (UINT)(r.top - s.monitor.top), 0, (UINT)(r.right - s.monitor.left), (UINT)(r.bottom - s.monitor.top), 1 };
    int w = r.right - r.left, h = r.bottom - r.top, y;
    HRESULT hr = IDXGIOutputDuplication_AcquireNextFrame(s.dup, 60, &fi, &res);
    *news = 0;
    if (hr == DXGI_ERROR_WAIT_TIMEOUT) return S_OK;
    if (FAILED(hr)) return hr;
    if (fi.LastPresentTime.QuadPart != 0) {
        hr = IDXGIResource_QueryInterface(res, &IID_ID3D11Texture2D, (void **)&tex);
        if (SUCCEEDED(hr)) {
            ID3D11Texture2D_GetDesc(tex, &d);
            if ((d.Format != DXGI_FORMAT_B8G8R8A8_UNORM && d.Format != DXGI_FORMAT_B8G8R8A8_UNORM_SRGB) || box.right > d.Width || box.bottom > d.Height)
                hr = DXGI_ERROR_UNSUPPORTED;
        }
        if (SUCCEEDED(hr)) {
            d.Width = (UINT)w; d.Height = (UINT)h;
            d.Usage = D3D11_USAGE_STAGING; d.BindFlags = 0; d.CPUAccessFlags = D3D11_CPU_ACCESS_READ; d.MiscFlags = 0;
            d.MipLevels = 1; d.ArraySize = 1; d.SampleDesc.Count = 1; d.SampleDesc.Quality = 0;
            hr = ID3D11Device_CreateTexture2D(s.dev, &d, NULL, &stage);
        }
        if (SUCCEEDED(hr)) {
            ID3D11DeviceContext_CopySubresourceRegion(s.ctx, (ID3D11Resource *)stage, 0, 0, 0, 0, (ID3D11Resource *)tex, 0, &box);
            hr = ID3D11DeviceContext_Map(s.ctx, (ID3D11Resource *)stage, 0, D3D11_MAP_READ, 0, &m);
        }
        if (SUCCEEDED(hr)) {
            for (y = 0; y < h; y++) memcpy(out + (size_t)y * w * 4, (BYTE *)m.pData + (size_t)y * m.RowPitch, (size_t)w * 4);
            ID3D11DeviceContext_Unmap(s.ctx, (ID3D11Resource *)stage, 0);
            *news = 1;
        }
    }
    if (stage) ID3D11Texture2D_Release(stage);
    if (tex) ID3D11Texture2D_Release(tex);
    IDXGIResource_Release(res);
    IDXGIOutputDuplication_ReleaseFrame(s.dup);
    return hr;
}

static int gdi_part(RECT r, BYTE *out)
{
    int w = r.right - r.left, h = r.bottom - r.top, ok;
    HDC scr = GetDC(NULL), mem = CreateCompatibleDC(scr);
    HBITMAP bmp = CreateCompatibleBitmap(scr, w, h);
    HGDIOBJ old = SelectObject(mem, bmp);
    BITMAPINFO bi;
    ok = BitBlt(mem, 0, 0, w, h, scr, r.left, r.top, SRCCOPY);
    SelectObject(mem, old);
    memset(&bi, 0, sizeof bi);
    bi.bmiHeader.biSize = sizeof bi.bmiHeader;
    bi.bmiHeader.biWidth = w; bi.bmiHeader.biHeight = -h;
    bi.bmiHeader.biPlanes = 1; bi.bmiHeader.biBitCount = 32; bi.bmiHeader.biCompression = BI_RGB;
    ok = ok && GetDIBits(mem, bmp, 0, (UINT)h, out, &bi, DIB_RGB_COLORS) == h;
    DeleteObject(bmp); DeleteDC(mem); ReleaseDC(NULL, scr);
    return ok;
}

/* A new look at that part of the screen. */
static int look(RECT r, BYTE *out)
{
    int tries, news;
    for (tries = 0; tries < 12 && !s.gdi; tries++) {
        POINT c = { (r.left + r.right) / 2, (r.top + r.bottom) / 2 };
        HRESULT hr = S_OK;
        if (s.dup && !PtInRect(&s.monitor, c)) screen_close();
        if (!s.dup) hr = screen_open(c);
        if (SUCCEEDED(hr) && (r.left < s.monitor.left || r.top < s.monitor.top || r.right > s.monitor.right || r.bottom > s.monitor.bottom)) return 0;
        if (SUCCEEDED(hr)) hr = frame_part(r, out, &news);
        if (SUCCEEDED(hr)) { if (news) return 1; continue; }
        screen_close();
        if (hr == DXGI_ERROR_ACCESS_LOST || hr == E_ACCESSDENIED) { Sleep(50); continue; } /* another picture mode */
        say_("previews: the screen is read the slow way (%08lx)", (unsigned long)hr);
        s.gdi = 1;
    }
    return s.gdi && gdi_part(r, out);
}

/* Smaller, each point the mean of what it covers. */
static void shrink(const image_t *im, BYTE *out, int w, int h, size_t stride)
{
    int x, y, xx, yy;
    for (y = 0; y < h; y++) {
        int y0 = y * im->h / h, y1 = (y + 1) * im->h / h;
        if (y1 <= y0) y1 = y0 + 1;
        for (x = 0; x < w; x++) {
            int x0 = x * im->w / w, x1 = (x + 1) * im->w / w;
            unsigned int a = 0, b = 0, c = 0, n;
            BYTE *q = out + (size_t)y * stride + (size_t)x * 4;
            if (x1 <= x0) x1 = x0 + 1;
            for (yy = y0; yy < y1; yy++) for (xx = x0; xx < x1; xx++) {
                const BYTE *p = im->px + ((size_t)yy * im->w + xx) * 4;
                a += p[0]; b += p[1]; c += p[2];
            }
            n = (unsigned int)((y1 - y0) * (x1 - x0));
            q[0] = (BYTE)(a / n); q[1] = (BYTE)(b / n); q[2] = (BYTE)(c / n); q[3] = 255;
        }
    }
}

/* Mean difference of two small pictures, 0 to 255. */
static double apart(const BYTE *a, const BYTE *b)
{
    long long sum = 0;
    int i;
    for (i = 0; i < SIG * 4; i++) if ((i & 3) != 3) sum += abs(a[i] - b[i]);
    return (double)sum / (SIG * 3);
}

/* The sheet that is being filled ----------------------------------------------- */

static BYTE *g_sheet;
static pic_t g_new[SHEET];
static int g_new_n, g_total;
static BYTE g_last[SIG * 4];        /* the picture before */
static int g_has_last;

static HRESULT write_jpeg(const wchar_t *path, const BYTE *px, int w, int h, int across)
{
    IWICImagingFactory *fac = NULL;
    IWICStream *st = NULL;
    IWICBitmapEncoder *enc = NULL;
    IWICBitmapFrameEncode *fr = NULL;
    IPropertyBag2 *props = NULL;
    WICPixelFormatGUID fmt = GUID_WICPixelFormat24bppBGR;
    int x, y, stride = (w * 3 + 3) & ~3;
    BYTE *bgr = (BYTE *)calloc((size_t)stride, (size_t)h);
    HRESULT hr = bgr ? S_OK : E_OUTOFMEMORY;
    for (y = 0; bgr && y < h; y++) for (x = 0; x < w; x++) memcpy(bgr + (size_t)y * stride + x * 3, px + ((size_t)y * across + x) * 4, 3);
    if (SUCCEEDED(hr)) hr = CoCreateInstance(&CLSID_WICImagingFactory, NULL, CLSCTX_INPROC_SERVER, &IID_IWICImagingFactory, (void **)&fac);
    if (SUCCEEDED(hr)) hr = IWICImagingFactory_CreateStream(fac, &st);
    if (SUCCEEDED(hr)) hr = IWICStream_InitializeFromFilename(st, path, GENERIC_WRITE);
    if (SUCCEEDED(hr)) hr = IWICImagingFactory_CreateEncoder(fac, &GUID_ContainerFormatJpeg, NULL, &enc);
    if (SUCCEEDED(hr)) hr = IWICBitmapEncoder_Initialize(enc, (IStream *)st, WICBitmapEncoderNoCache);
    if (SUCCEEDED(hr)) hr = IWICBitmapEncoder_CreateNewFrame(enc, &fr, &props);
    if (SUCCEEDED(hr) && props) {
        PROPBAG2 opt;
        VARIANT v;
        memset(&opt, 0, sizeof opt);
        opt.pstrName = (LPOLESTR)L"ImageQuality";
        VariantInit(&v);
        v.vt = VT_R4;
        v.fltVal = QUALITY / 100.0f;
        IPropertyBag2_Write(props, 1, &opt, &v);
    }
    if (SUCCEEDED(hr)) hr = IWICBitmapFrameEncode_Initialize(fr, props);
    if (SUCCEEDED(hr)) hr = IWICBitmapFrameEncode_SetSize(fr, (UINT)w, (UINT)h);
    if (SUCCEEDED(hr)) hr = IWICBitmapFrameEncode_SetPixelFormat(fr, &fmt);
    if (SUCCEEDED(hr) && !IsEqualGUID(&fmt, &GUID_WICPixelFormat24bppBGR)) hr = E_FAIL;
    if (SUCCEEDED(hr)) hr = IWICBitmapFrameEncode_WritePixels(fr, (UINT)h, (UINT)stride, (UINT)(stride * h), bgr);
    if (SUCCEEDED(hr)) hr = IWICBitmapFrameEncode_Commit(fr);
    if (SUCCEEDED(hr)) hr = IWICBitmapEncoder_Commit(enc);
    free(bgr);
    if (props) IPropertyBag2_Release(props);
    if (fr) IWICBitmapFrameEncode_Release(fr);
    if (enc) IWICBitmapEncoder_Release(enc);
    if (st) IWICStream_Release(st);
    if (fac) IWICImagingFactory_Release(fac);
    return hr;
}

static void flush(void)
{
    static int number;
    wchar_t path[MAX_PATH], index[MAX_PATH];
    char file[32];
    FILETIME t;
    HRESULT hr;
    FILE *f;
    int cols = g_new_n < ACROSS ? g_new_n : ACROSS, rows = (g_new_n + ACROSS - 1) / ACROSS, i, ok;
    if (!g_new_n) return;
    CreateDirectoryW(g_dir, NULL);
    do {
        GetSystemTimeAsFileTime(&t);
        snprintf(file, sizeof file, "p-%08lx-%d.jpg", (unsigned long)(t.dwHighDateTime << 12 | t.dwLowDateTime >> 20), ++number % 1000);
        path_of(path, file);
    } while (GetFileAttributesW(path) != INVALID_FILE_ATTRIBUTES);
    hr = write_jpeg(path, g_sheet, cols * CELL_W, rows * CELL_H, ACROSS * CELL_W);
    if (FAILED(hr)) {
        say_("previews: %d pictures could not be written (%08lx)", g_new_n, (unsigned long)hr);
        DeleteFileW(path);
        g_new_n = 0;
        return;
    }
    path_of(index, "index.txt");
    f = _wfopen(index, L"ab");
    ok = f != NULL;
    EnterCriticalSection(&g_cs);
    for (i = 0; i < g_new_n; i++) {
        pic_t *p = &g_new[i];
        strcpy(p->file, file);
        p->cols = cols; p->rows = rows;
        if (f) ok = print(f, p) && ok;
        keep(p);
    }
    LeaveCriticalSection(&g_cs);
    if (f) ok = fclose(f) == 0 && ok;
    if (!ok) say_("previews: index.txt could not be written, the pictures are gone at the next start");
    g_total += g_new_n;
    g_new_n = 0;
    memset(g_sheet, 0, (size_t)ACROSS * CELL_W * SHEET / ACROSS * CELL_H * 4);
}

/* Waits until the picture stands still, and is another one than the last, for at most `most` ms. */
static const char *take(char *line)
{
    const char *list = field(&line), *name = field(&line);
    double x = atof(field(&line)), y = atof(field(&line)), w = atof(field(&line)), h = atof(field(&line));
    int least = atoi(field(&line)), most = atoi(field(&line)), i;
    ULONGLONG start = GetTickCount64(), last_at = 0;
    BYTE now[SIG * 4], before[SIG * 4];
    int have = 0;
    image_t im = { NULL, 0, 0 };
    const char *said = "fail";
    pic_t *p;
    if (!*list || !*name || strlen(list) >= sizeof p->list || strlen(name) >= sizeof p->name || !(w > 0 && h > 0)) return "fail";
    if (!g_sheet) g_sheet = (BYTE *)calloc((size_t)ACROSS * CELL_W * SHEET / ACROSS * CELL_H, 4);
    if (!g_sheet) return "fail";
    if (most > 5000) most = 5000;
    for (;;) {
        HWND win = g_front();
        RECT c, r;
        POINT o = { 0, 0 };
        ULONGLONG t;
        if (!win || !GetClientRect(win, &c) || !ClientToScreen(win, &o)) { said = "front"; break; }
        r.left = o.x + (LONG)(x * c.right); r.top = o.y + (LONG)(y * c.bottom);
        r.right = r.left + (LONG)(w * c.right); r.bottom = r.top + (LONG)(h * c.bottom);
        if (r.left < o.x || r.top < o.y || r.right > o.x + c.right || r.bottom > o.y + c.bottom || r.right - r.left < 40 || r.bottom - r.top < 48) break;
        if (r.right - r.left != im.w || r.bottom - r.top != im.h) {
            free(im.px);
            im.w = r.right - r.left; im.h = r.bottom - r.top;
            im.px = (BYTE *)malloc((size_t)im.w * im.h * 4);
            have = 0;
            if (!im.px) break;
        }
        if (!look(r, im.px)) break;
        t = GetTickCount64();
        shrink(&im, now, SIG_W, SIG_H, SIG_W * 4);
        if (!s.gdi && t - start > 700 && black(now)) {
            say_("previews: the screen is read the slow way (black)");
            screen_close();
            s.gdi = 1;
            start = GetTickCount64();
            have = 0;
            continue;
        }
        if (t - start >= (ULONGLONG)least && have) {
            int still = apart(now, before) < 2.5, other = !g_has_last || apart(now, g_last) > 1.0;
            if ((still && (other || t - start > (ULONGLONG)most)) || t - start > (ULONGLONG)most + 1500) { said = "ok"; break; }
        }
        if (!have || t - last_at >= 90) { memcpy(before, now, sizeof before); have = 1; last_at = t; }
        Sleep(30);
    }
    if (*said == 'o') {
        i = g_new_n++;
        p = &g_new[i];
        memset(p, 0, sizeof *p);
        strcpy(p->list, list); strcpy(p->name, name);
        p->at = i;
        shrink(&im, g_sheet + ((size_t)(i / ACROSS) * CELL_H * ACROSS * CELL_W + (size_t)(i % ACROSS) * CELL_W) * 4, CELL_W, CELL_H, (size_t)ACROSS * CELL_W * 4);
        memcpy(g_last, now, sizeof g_last);
        g_has_last = 1;
        if (g_new_n == SHEET) flush();
    }
    free(im.px);
    return said;
}

static void finish(void)
{
    char out[40];
    flush();
    screen_close();
    snprintf(out, sizeof out, "ended\t%d", g_total);
    say_("previews: %d new pictures", g_total);
    g_total = g_has_last = 0;
    push(&g_said, out);
}

static DWORD WINAPI work(void *self)
{
    typedef HANDLE (WINAPI *fn_dpi)(HANDLE);
    fn_dpi dpi = (fn_dpi)(void *)GetProcAddress(GetModuleHandleA("user32.dll"), "SetThreadDpiAwarenessContext");
    HRESULT com = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    int open = 0;
    if (dpi) dpi((HANDLE)(INT_PTR)-4); /* real pixels, per monitor */
    for (;;) {
        char *job = pop(&g_jobs);
        if (!job) {
            if (WaitForSingleObject(g_wake, 8000) != WAIT_TIMEOUT) continue;
            if (open) finish();     /* the script went away */
            open = 0;
            EnterCriticalSection(&g_cs);
            if (!g_jobs) { g_running = 0; LeaveCriticalSection(&g_cs); break; }
            LeaveCriticalSection(&g_cs);
            continue;
        }
        if (!strncmp(job, "take\t", 5)) {
            char *copy = _strdup(job + 5), out[260];
            open = 1;
            if (copy) {
                const char *said = take(copy); /* cuts the line after its two names */
                snprintf(out, sizeof out, "took\t%s\t%s\t%s", copy, copy + strlen(copy) + 1, said);
                push(&g_said, out);
                free(copy);
            }
        } else if (!strcmp(job, "end")) {
            finish();
            open = 0;
        }
        free(job);
    }
    free(g_sheet);
    g_sheet = NULL;
    if (SUCCEEDED(com)) CoUninitialize();
    FreeLibraryAndExitThread((HMODULE)self, 0);
    return 0;
}

void pics_cmd(const char *line)
{
    HMODULE self = NULL;
    HANDLE t = NULL;
    int start;
    if (!strncmp(line, "index\t", 6)) { answer_index(line + 6); return; }
    if (strncmp(line, "take\t", 5) != 0 && strcmp(line, "end") != 0) return;
    push(&g_jobs, line);
    EnterCriticalSection(&g_cs);
    read_all();
    start = !g_running;
    g_running = 1;
    LeaveCriticalSection(&g_cs);
    SetEvent(g_wake);
    if (!start) return;
    /* The thread holds the plugin, so it can not be unloaded under it. */
    if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, (const char *)(void *)&work, &self)) {
        t = CreateThread(NULL, 0, work, self, 0, NULL);
        if (t) { CloseHandle(t); return; }
        FreeLibrary(self);
    }
    say_("previews: no thread (%lu)", GetLastError());
    g_running = 0;
}

char *pics_answer(void) { return g_said ? pop(&g_said) : NULL; }

void pics_bind(void (*log)(const char *), HWND (*front)(void))
{
    static int once;
    HMODULE self = NULL;
    wchar_t *cut;
    int up;
    g_log = log;
    g_front = front;
    if (once) return;
    once = 1;
    InitializeCriticalSection(&g_cs);
    g_wake = CreateEventA(NULL, FALSE, FALSE, NULL);
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, (LPCWSTR)(void *)&pics_bind, &self);
    GetModuleFileNameW(self, g_dir, MAX_PATH);
    for (up = 0; up < 2 && (cut = wcsrchr(g_dir, L'\\')) != NULL; up++) *cut = 0; /* the file, and plugins */
    if (wcslen(g_dir) + 30 < MAX_PATH) wcscat(g_dir, L"\\scripts\\racemenu\\previews");
}
