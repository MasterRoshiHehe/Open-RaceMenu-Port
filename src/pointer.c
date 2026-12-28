/* pointer: the menu's arrow as a Windows mouse pointer. Windows moves it at the mouse's own pace, while everything that is
 * drawn in the game's picture is as late as the picture is, which at 30 pictures a second is easily felt. */
#define COBJMACROS
#include "pointer.h"
#include <objbase.h>
#include <wincodec.h>
#include <stdio.h>

HCURSOR pointer_make(int window_height)
{
    wchar_t path[MAX_PATH + 40];
    HMODULE self = NULL;
    IWICImagingFactory *fac = NULL;
    IWICBitmapDecoder *dec = NULL;
    IWICBitmapFrameDecode *frame = NULL;
    IWICFormatConverter *conv = NULL;
    IWICBitmapScaler *small = NULL;
    HBITMAP color = NULL, mask = NULL;
    HCURSOR out = NULL;
    void *bits = NULL;
    int size = (int)(window_height * 30.0 / 1080 + 0.5), i;
    HRESULT com, hr;
    if (size < 20) size = 20;
    if (size > 128) size = 128;
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, (LPCWSTR)(void *)&pointer_make, &self);
    DWORD n = GetModuleFileNameW(self, path, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) return NULL;
    for (i = 0; i < 2; i++) { /* out of plugins */
        wchar_t *cut = wcsrchr(path, L'\\');
        if (!cut) return NULL;
        *cut = 0;
    }
    wcscat(path, L"\\scripts\\racemenu\\pointer.png");
    com = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    hr = CoCreateInstance(&CLSID_WICImagingFactory, NULL, CLSCTX_INPROC_SERVER, &IID_IWICImagingFactory, (void **)&fac);
    if (SUCCEEDED(hr)) hr = IWICImagingFactory_CreateDecoderFromFilename(fac, path, NULL, GENERIC_READ, WICDecodeMetadataCacheOnDemand, &dec);
    if (SUCCEEDED(hr)) hr = IWICBitmapDecoder_GetFrame(dec, 0, &frame);
    if (SUCCEEDED(hr)) hr = IWICImagingFactory_CreateFormatConverter(fac, &conv);
    if (SUCCEEDED(hr)) hr = IWICFormatConverter_Initialize(conv, (IWICBitmapSource *)frame, &GUID_WICPixelFormat32bppBGRA,
                                                           WICBitmapDitherTypeNone, NULL, 0, WICBitmapPaletteTypeCustom);
    if (SUCCEEDED(hr)) hr = IWICImagingFactory_CreateBitmapScaler(fac, &small);
    if (SUCCEEDED(hr)) hr = IWICBitmapScaler_Initialize(small, (IWICBitmapSource *)conv, (UINT)size, (UINT)size, WICBitmapInterpolationModeFant);
    if (SUCCEEDED(hr)) {
        BITMAPV5HEADER h;
        HDC dc = GetDC(NULL);
        ZeroMemory(&h, sizeof h);
        h.bV5Size = sizeof h;
        h.bV5Width = size;
        h.bV5Height = -size;        /* from the top down */
        h.bV5Planes = 1;
        h.bV5BitCount = 32;
        h.bV5Compression = BI_BITFIELDS;
        h.bV5RedMask = 0xFF0000; h.bV5GreenMask = 0xFF00; h.bV5BlueMask = 0xFF; h.bV5AlphaMask = 0xFF000000;
        color = CreateDIBSection(dc, (BITMAPINFO *)&h, DIB_RGB_COLORS, &bits, NULL, 0);
        ReleaseDC(NULL, dc);
        mask = CreateBitmap(size, size, 1, 1, NULL);
        if (color && mask && bits) hr = IWICBitmapScaler_CopyPixels(small, NULL, (UINT)size * 4, (UINT)(size * size * 4), (BYTE *)bits);
        else hr = E_FAIL;
    }
    if (SUCCEEDED(hr)) {
        ICONINFO info = { FALSE, 0, 0, mask, color };
        out = (HCURSOR)CreateIconIndirect(&info);
    }
    if (color) DeleteObject(color);
    if (mask) DeleteObject(mask);
    if (small) IWICBitmapScaler_Release(small);
    if (conv) IWICFormatConverter_Release(conv);
    if (frame) IWICBitmapFrameDecode_Release(frame);
    if (dec) IWICBitmapDecoder_Release(dec);
    if (fac) IWICImagingFactory_Release(fac);
    if (SUCCEEDED(com)) CoUninitialize();
    return out;
}
