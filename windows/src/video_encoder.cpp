#include "video_encoder.h"
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>
#include <mferror.h>
#include <codecapi.h>
#include <strmif.h>
#include <wmcodecdsp.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <vector>
#include <string>
#include <algorithm>
#include <cstdio>
#include <cstring>

#pragma comment(lib, "mfplat.lib")
#pragma comment(lib, "mfuuid.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "oleaut32.lib")
#pragma comment(lib, "wmcodecdspuuid.lib")
#pragma comment(lib, "d3d11.lib")
#pragma comment(lib, "dxgi.lib")

template <class T> static void SafeRelease(T*& p) { if (p) { p->Release(); p = nullptr; } }

enum Codec { CODEC_H264 = 0, CODEC_HEVC = 1, CODEC_AV1 = 2 };

static const GUID& Subtype(int codec)
{
    return codec == CODEC_HEVC ? MFVideoFormat_HEVC : codec == CODEC_AV1 ? MFVideoFormat_AV1 : MFVideoFormat_H264;
}

struct Encoder
{
    int format = CODEC_H264;
    IMFTransform* mft = nullptr;
    IMFMediaEventGenerator* events = nullptr;
    ICodecAPI* codec = nullptr;
    bool async = false;
    bool hw = false;
    bool providesSamples = false;
    DWORD outCb = 0;
    int w = 0, h = 0, fps = 30;
    LONGLONG frame = 0;
    int needInput = 0;
    std::vector<BYTE> nv12;
    std::vector<BYTE> seqHeader;

    ID3D11Device* device = nullptr;
    ID3D11DeviceContext* context = nullptr;
    IMFDXGIDeviceManager* manager = nullptr;
    ID3D11Texture2D* staging = nullptr;
    ID3D11Texture2D* ring[4] = {};
    int ringPos = 0;
};

static bool SetupD3D(Encoder* e, UINT64 luid)
{
    IDXGIFactory1* factory = nullptr;
    if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) return false;
    IDXGIAdapter1* adapter = nullptr;
    for (UINT i = 0; factory->EnumAdapters1(i, &adapter) != DXGI_ERROR_NOT_FOUND; i++)
    {
        DXGI_ADAPTER_DESC1 d;
        adapter->GetDesc1(&d);
        if (((UINT64)d.AdapterLuid.HighPart << 32 | d.AdapterLuid.LowPart) == luid) break;
        adapter->Release();
        adapter = nullptr;
    }
    factory->Release();
    if (!adapter) return false;

    D3D_FEATURE_LEVEL levels[] = { D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0 };
    HRESULT hr = D3D11CreateDevice(adapter, D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                                   D3D11_CREATE_DEVICE_VIDEO_SUPPORT | D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                                   levels, 2, D3D11_SDK_VERSION, &e->device, nullptr, &e->context);
    adapter->Release();
    if (FAILED(hr)) return false;

    ID3D10Multithread* mt = nullptr;
    if (SUCCEEDED(e->device->QueryInterface(IID_PPV_ARGS(&mt)))) { mt->SetMultithreadProtected(TRUE); mt->Release(); }

    UINT token = 0;
    if (FAILED(MFCreateDXGIDeviceManager(&token, &e->manager)) || FAILED(e->manager->ResetDevice(e->device, token))) return false;

    D3D11_TEXTURE2D_DESC td = {};
    td.Width = e->w; td.Height = e->h; td.MipLevels = 1; td.ArraySize = 1;
    td.Format = DXGI_FORMAT_NV12; td.SampleDesc.Count = 1;
    td.Usage = D3D11_USAGE_STAGING; td.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
    if (FAILED(e->device->CreateTexture2D(&td, nullptr, &e->staging))) return false;
    td.Usage = D3D11_USAGE_DEFAULT; td.CPUAccessFlags = 0;
    td.BindFlags = D3D11_BIND_RENDER_TARGET;
    for (auto& t : e->ring)
    {
        if (FAILED(e->device->CreateTexture2D(&td, nullptr, &t)))
        {
            td.BindFlags = 0;
            if (FAILED(e->device->CreateTexture2D(&td, nullptr, &t))) return false;
        }
    }
    return true;
}

static void ReleaseD3D(Encoder* e)
{
    for (auto& t : e->ring) SafeRelease(t);
    SafeRelease(e->staging);
    SafeRelease(e->manager);
    SafeRelease(e->context);
    SafeRelease(e->device);
}

static void SetErr(wchar_t* err, int len, const wchar_t* text, HRESULT hr)
{
    if (err && len > 0) swprintf_s(err, len, L"%s (0x%08X)", text, (unsigned)hr);
}

static void SetCodecU32(ICodecAPI* c, const GUID& key, ULONG value)
{
    if (!c) return;
    VARIANT v; VariantInit(&v);
    v.vt = VT_UI4; v.ulVal = value;
    c->SetValue(&key, &v);
}

static void SetCodecBool(ICodecAPI* c, const GUID& key, bool value)
{
    if (!c) return;
    VARIANT v; VariantInit(&v);
    v.vt = VT_BOOL; v.boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
    c->SetValue(&key, &v);
}

static HRESULT SetOutput(Encoder* e, int kbps, bool withProfile)
{
    IMFMediaType* outType = nullptr;
    HRESULT hr = MFCreateMediaType(&outType);
    if (FAILED(hr)) return hr;
    outType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    outType->SetGUID(MF_MT_SUBTYPE, Subtype(e->format));
    outType->SetUINT32(MF_MT_AVG_BITRATE, (UINT32)kbps * 1000);
    MFSetAttributeSize(outType, MF_MT_FRAME_SIZE, e->w, e->h);
    MFSetAttributeRatio(outType, MF_MT_FRAME_RATE, e->fps, 1);
    MFSetAttributeRatio(outType, MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    outType->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    if (withProfile)
    {
        if (e->format == CODEC_H264) outType->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_High);
        else if (e->format == CODEC_HEVC) outType->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH265VProfile_Main_420_8);
    }
    outType->SetUINT32(MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709);
    outType->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235);
    outType->SetUINT32(MF_MT_MAX_KEYFRAME_SPACING, (UINT32)e->fps * 600);
    hr = e->mft->SetOutputType(0, outType, 0);
    outType->Release();
    return hr;
}

static HRESULT Configure(Encoder* e, int kbps)
{
    HRESULT hr;
    IMFAttributes* attrs = nullptr;
    if (SUCCEEDED(e->mft->GetAttributes(&attrs)))
    {
        UINT32 isAsync = 0;
        attrs->GetUINT32(MF_TRANSFORM_ASYNC, &isAsync);
        if (isAsync || e->hw)
        {
            attrs->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE);
            e->async = true;
        }
        attrs->SetUINT32(MF_LOW_LATENCY, TRUE);
        SafeRelease(attrs);
    }
    if (e->manager && FAILED(e->mft->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, (ULONG_PTR)e->manager)))
        ReleaseD3D(e);
    e->mft->QueryInterface(IID_PPV_ARGS(&e->codec));
    SetCodecU32(e->codec, CODECAPI_AVEncMPVGOPSize, (ULONG)e->fps * 600);
    SetCodecU32(e->codec, CODECAPI_AVEncMPVDefaultBPictureCount, 0);

    if (FAILED(hr = SetOutput(e, kbps, true)) && FAILED(hr = SetOutput(e, kbps, false))) return hr;

    IMFMediaType* inType = nullptr;
    if (FAILED(hr = MFCreateMediaType(&inType))) return hr;
    inType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    inType->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12);
    MFSetAttributeSize(inType, MF_MT_FRAME_SIZE, e->w, e->h);
    MFSetAttributeRatio(inType, MF_MT_FRAME_RATE, e->fps, 1);
    MFSetAttributeRatio(inType, MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    inType->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    inType->SetUINT32(MF_MT_DEFAULT_STRIDE, (UINT32)e->w);
    inType->SetUINT32(MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709);
    inType->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235);
    hr = e->mft->SetInputType(0, inType, 0);
    SafeRelease(inType);
    if (FAILED(hr)) return hr;

    SetCodecBool(e->codec, CODECAPI_AVLowLatencyMode, true);
    SetCodecU32(e->codec, CODECAPI_AVEncCommonRateControlMode, eAVEncCommonRateControlMode_PeakConstrainedVBR);
    SetCodecU32(e->codec, CODECAPI_AVEncCommonMeanBitRate, (ULONG)kbps * 1000 / 2);
    SetCodecU32(e->codec, CODECAPI_AVEncCommonMaxBitRate, (ULONG)kbps * 1000);
    SetCodecU32(e->codec, CODECAPI_AVEncMPVDefaultBPictureCount, 0);
    SetCodecU32(e->codec, CODECAPI_AVEncMPVGOPSize, (ULONG)e->fps * 600);

    MFT_OUTPUT_STREAM_INFO info = {};
    if (SUCCEEDED(e->mft->GetOutputStreamInfo(0, &info)))
    {
        e->providesSamples = (info.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES)) != 0;
        e->outCb = info.cbSize;
    }

    if (e->async && FAILED(hr = e->mft->QueryInterface(IID_PPV_ARGS(&e->events)))) return hr;

    e->mft->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
    e->mft->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
    e->mft->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
    return S_OK;
}

static void Destroy(Encoder* e)
{
    if (!e) return;
    if (e->mft)
    {
        e->mft->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
        e->mft->ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
    }
    SafeRelease(e->events);
    SafeRelease(e->codec);
    SafeRelease(e->mft);
    ReleaseD3D(e);
    delete e;
}

static bool EnsureStarted(wchar_t* err, int errLen)
{
    static const bool available = LoadLibraryExW(L"mfplat.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32) != nullptr;
    if (!available) { SetErr(err, errLen, L"Media Foundation is not installed", HRESULT_FROM_WIN32(ERROR_MOD_NOT_FOUND)); return false; }
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    static bool started = false;
    if (!started)
    {
        HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
        if (FAILED(hr)) { SetErr(err, errLen, L"MFStartup", hr); return false; }
        started = true;
    }
    return true;
}

struct Candidate { IMFActivate* act; std::wstring name; int rank; UINT64 luid; };

static std::vector<Candidate> HardwareEncoders(int codec)
{
    std::vector<Candidate> list;
    MFT_REGISTER_TYPE_INFO inInfo = { MFMediaType_Video, MFVideoFormat_NV12 };
    MFT_REGISTER_TYPE_INFO outInfo = { MFMediaType_Video, Subtype(codec) };

    IDXGIFactory1* factory = nullptr;
    if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) return list;
    IDXGIAdapter1* adapter = nullptr;
    for (UINT i = 0; factory->EnumAdapters1(i, &adapter) != DXGI_ERROR_NOT_FOUND; i++)
    {
        DXGI_ADAPTER_DESC1 d;
        adapter->GetDesc1(&d);
        adapter->Release();
        if (d.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) continue;
        UINT64 luid = (UINT64)(UINT32)d.AdapterLuid.HighPart << 32 | d.AdapterLuid.LowPart;
        int rank = d.VendorId == 0x10DE ? 0 : d.VendorId == 0x1002 ? 1 : d.VendorId == 0x8086 ? 2 : 3;

        IMFAttributes* attrs = nullptr;
        if (FAILED(MFCreateAttributes(&attrs, 1))) continue;
        attrs->SetUINT64(MFT_ENUM_ADAPTER_LUID, luid);
        IMFActivate** acts = nullptr;
        UINT32 count = 0;
        HRESULT hr = MFTEnum2(MFT_CATEGORY_VIDEO_ENCODER, MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_SORTANDFILTER,
                              &inInfo, &outInfo, attrs, &acts, &count);
        attrs->Release();
        if (FAILED(hr)) continue;
        for (UINT32 k = 0; k < count; k++)
        {
            WCHAR* name = nullptr; UINT32 len = 0;
            std::wstring n;
            if (SUCCEEDED(acts[k]->GetAllocatedString(MFT_FRIENDLY_NAME_Attribute, &name, &len))) { n = name; CoTaskMemFree(name); }
            WCHAR* ven = nullptr;
            bool match = true;
            if (SUCCEEDED(acts[k]->GetAllocatedString(MFT_ENUM_HARDWARE_VENDOR_ID_Attribute, &ven, &len)))
            {
                std::wstring v = ven;
                CoTaskMemFree(ven);
                size_t at = v.find(L"VEN_");
                if (at != std::wstring::npos) match = wcstoul(v.c_str() + at + 4, nullptr, 16) == d.VendorId;
            }
            if (match) list.push_back({ acts[k], n, rank, luid });
            else acts[k]->Release();
        }
        CoTaskMemFree(acts);
    }
    factory->Release();
    std::stable_sort(list.begin(), list.end(), [](const Candidate& a, const Candidate& b) { return a.rank < b.rank; });
    return list;
}

static int enc_probe()
{
    if (!EnsureStarted(nullptr, 0)) return 0;
    int mask = 0;
    for (int c = 0; c < 3; c++)
    {
        auto list = HardwareEncoders(c);
        if (!list.empty()) mask |= 1 << c;
        for (auto& x : list) x.act->Release();
    }
    return mask;
}

static void* enc_create(int codec, int w, int h, int fps, int kbps, const wchar_t* only,
                                                  wchar_t* nameOut, int nameLen, wchar_t* err, int errLen)
{
    if (!EnsureStarted(err, errLen)) return nullptr;
    if (codec < 0 || codec > 2 || w <= 0 || h <= 0 || (w & 1) || (h & 1)) { SetErr(err, errLen, L"bad args", E_INVALIDARG); return nullptr; }

    auto list = HardwareEncoders(codec);
    Encoder* found = nullptr;
    HRESULT lastHr = MF_E_TOPO_CODEC_NOT_FOUND;
    for (auto& c : list)
    {
        if (!found && (!only || c.name.find(only) != std::wstring::npos))
        {
            auto* e = new Encoder();
            e->format = codec; e->w = w; e->h = h; e->fps = fps; e->hw = true;
            if (!SetupD3D(e, c.luid)) ReleaseD3D(e);
            if (SUCCEEDED(lastHr = c.act->ActivateObject(IID_PPV_ARGS(&e->mft))) && SUCCEEDED(lastHr = Configure(e, kbps)))
            {
                found = e;
                if (nameOut && nameLen > 0) wcsncpy_s(nameOut, nameLen, c.name.c_str(), _TRUNCATE);
            }
            else
            {
                Destroy(e);
                c.act->ShutdownObject();
            }
        }
        c.act->Release();
    }
    if (found) return found;

    if (codec == CODEC_H264 && !only)
    {
        auto* e = new Encoder();
        e->format = codec; e->w = w; e->h = h; e->fps = fps;
        HRESULT hr = CoCreateInstance(CLSID_CMSH264EncoderMFT, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&e->mft));
        if (SUCCEEDED(hr)) hr = Configure(e, kbps);
        if (SUCCEEDED(hr))
        {
            if (nameOut && nameLen > 0) wcsncpy_s(nameOut, nameLen, L"Microsoft H.264 (CPU)", _TRUNCATE);
            return e;
        }
        Destroy(e);
        lastHr = hr;
    }
    SetErr(err, errLen, L"no working encoder", lastHr);
    return nullptr;
}

static void ToNV12(const BYTE* bgra, int stride, int w, int h, BYTE* dst)
{
    BYTE* yPlane = dst;
    BYTE* uv = dst + (size_t)w * h;
    for (int y = 0; y < h; y += 2)
    {
        const BYTE* r0 = bgra + (size_t)y * stride;
        const BYTE* r1 = r0 + stride;
        BYTE* y0 = yPlane + (size_t)y * w;
        BYTE* y1 = y0 + w;
        BYTE* c = uv + (size_t)(y / 2) * w;
        for (int x = 0; x < w; x += 2)
        {
            int sb = 0, sg = 0, sr = 0;
            const BYTE* px[4] = { r0 + x * 4, r0 + x * 4 + 4, r1 + x * 4, r1 + x * 4 + 4 };
            BYTE* yo[4] = { y0 + x, y0 + x + 1, y1 + x, y1 + x + 1 };
            for (int k = 0; k < 4; k++)
            {
                int B = px[k][0], G = px[k][1], R = px[k][2];
                *yo[k] = (BYTE)(16 + ((47 * R + 157 * G + 16 * B + 128) >> 8));
                sb += B; sg += G; sr += R;
            }
            int B = sb >> 2, G = sg >> 2, R = sr >> 2;
            int U = 128 + ((-26 * R - 87 * G + 112 * B + 128) >> 8);
            int V = 128 + ((112 * R - 102 * G - 10 * B + 128) >> 8);
            c[x] = (BYTE)(U < 0 ? 0 : U > 255 ? 255 : U);
            c[x + 1] = (BYTE)(V < 0 ? 0 : V > 255 ? 255 : V);
        }
    }
}

static bool HasParams(int codec, const BYTE* p, DWORD n)
{
    if (codec == CODEC_AV1) return true;
    for (DWORD i = 0; i + 3 < n; i++)
    {
        if (p[i] != 0 || p[i + 1] != 0 || p[i + 2] != 1) continue;
        if (codec == CODEC_H264 && (p[i + 3] & 0x1F) == 7) return true;
        if (codec == CODEC_HEVC && ((p[i + 3] >> 1) & 0x3F) == 32) return true;
    }
    return false;
}

static HRESULT PullOutput(Encoder* e, BYTE* out, int cap, int* written)
{
    MFT_OUTPUT_DATA_BUFFER ob = {};
    ob.dwStreamID = 0;
    IMFSample* own = nullptr;
    if (!e->providesSamples)
    {
        IMFMediaBuffer* b = nullptr;
        DWORD size = e->outCb ? e->outCb : (DWORD)(e->w * e->h * 2);
        if (FAILED(MFCreateSample(&own)) || FAILED(MFCreateMemoryBuffer(size, &b))) { SafeRelease(own); return E_OUTOFMEMORY; }
        own->AddBuffer(b);
        b->Release();
        ob.pSample = own;
    }
    DWORD status = 0;
    HRESULT hr = e->mft->ProcessOutput(0, 1, &ob, &status);
    SafeRelease(ob.pEvents);
    if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT) { SafeRelease(own); return S_FALSE; }
    if (hr == MF_E_TRANSFORM_STREAM_CHANGE)
    {
        SafeRelease(own);
        IMFMediaType* t = nullptr;
        if (SUCCEEDED(e->mft->GetOutputAvailableType(0, 0, &t))) { e->mft->SetOutputType(0, t, 0); t->Release(); }
        return S_FALSE;
    }
    if (FAILED(hr)) { SafeRelease(own); return hr; }

    IMFSample* sample = ob.pSample;
    IMFMediaBuffer* buf = nullptr;
    hr = sample->ConvertToContiguousBuffer(&buf);
    if (SUCCEEDED(hr))
    {
        BYTE* data = nullptr; DWORD len = 0;
        if (SUCCEEDED(buf->Lock(&data, nullptr, &len)))
        {
            bool key = MFGetAttributeUINT32(sample, MFSampleExtension_CleanPoint, 0) != 0;
            if (e->seqHeader.empty() && e->format != CODEC_AV1)
            {
                IMFMediaType* t = nullptr;
                if (SUCCEEDED(e->mft->GetOutputCurrentType(0, &t)))
                {
                    UINT32 blob = 0;
                    if (SUCCEEDED(t->GetBlobSize(MF_MT_MPEG_SEQUENCE_HEADER, &blob)) && blob > 0)
                    {
                        e->seqHeader.resize(blob);
                        t->GetBlob(MF_MT_MPEG_SEQUENCE_HEADER, e->seqHeader.data(), blob, nullptr);
                    }
                    t->Release();
                }
            }
            bool addHeader = key && !HasParams(e->format, data, len) && !e->seqHeader.empty();
            DWORD total = len + (addHeader ? (DWORD)e->seqHeader.size() : 0);
            if (*written + 5 + (int)total > cap) hr = MF_E_BUFFERTOOSMALL;
            else
            {
                BYTE* p = out + *written;
                memcpy(p, &total, 4);
                p[4] = key ? 1 : 0;
                p += 5;
                if (addHeader) { memcpy(p, e->seqHeader.data(), e->seqHeader.size()); p += e->seqHeader.size(); }
                memcpy(p, data, len);
                *written += 5 + (int)total;
                hr = S_OK;
            }
            buf->Unlock();
        }
        buf->Release();
    }
    if (own) own->Release(); else SafeRelease(ob.pSample);
    return hr;
}

static HRESULT PumpEvents(Encoder* e, BYTE* out, int cap, int* written, int* gotOutput, DWORD waitMs)
{
    DWORD start = GetTickCount();
    for (;;)
    {
        IMFMediaEvent* ev = nullptr;
        HRESULT hr = e->events->GetEvent(MF_EVENT_FLAG_NO_WAIT, &ev);
        if (hr == MF_E_NO_EVENTS_AVAILABLE)
        {
            if (GetTickCount() - start >= waitMs) return S_OK;
            Sleep(1);
            continue;
        }
        if (FAILED(hr)) return hr;
        MediaEventType type = MEUnknown;
        ev->GetType(&type);
        ev->Release();
        if (type == METransformNeedInput) e->needInput++;
        else if (type == METransformHaveOutput)
        {
            hr = PullOutput(e, out, cap, written);
            if (FAILED(hr)) return hr;
            if (hr == S_OK) (*gotOutput)++;
        }
    }
}

static int enc_encode(void* handle, const BYTE* bgra, int stride, int forceKey, BYTE* out, int cap)
{
    auto* e = static_cast<Encoder*>(handle);
    if (!e) return -1;
    size_t need = (size_t)e->w * e->h * 3 / 2;

    IMFMediaBuffer* buf = nullptr;
    if (e->manager)
    {
        if (e->nv12.size() != need) e->nv12.resize(need);
        ToNV12(bgra, stride, e->w, e->h, e->nv12.data());
        D3D11_MAPPED_SUBRESOURCE map;
        if (FAILED(e->context->Map(e->staging, 0, D3D11_MAP_WRITE, 0, &map))) return -2;
        BYTE* d = (BYTE*)map.pData;
        for (int y = 0; y < e->h; y++) memcpy(d + (size_t)y * map.RowPitch, e->nv12.data() + (size_t)y * e->w, e->w);
        BYTE* duv = d + (size_t)map.RowPitch * e->h;
        const BYTE* suv = e->nv12.data() + (size_t)e->w * e->h;
        for (int y = 0; y < e->h / 2; y++) memcpy(duv + (size_t)y * map.RowPitch, suv + (size_t)y * e->w, e->w);
        e->context->Unmap(e->staging, 0);
        ID3D11Texture2D* tex = e->ring[e->ringPos];
        e->ringPos = (e->ringPos + 1) % 4;
        e->context->CopyResource(tex, e->staging);
        if (FAILED(MFCreateDXGISurfaceBuffer(__uuidof(ID3D11Texture2D), tex, 0, FALSE, &buf))) return -2;
        IMF2DBuffer* b2 = nullptr;
        DWORD len = (DWORD)need;
        if (SUCCEEDED(buf->QueryInterface(IID_PPV_ARGS(&b2)))) { b2->GetContiguousLength(&len); b2->Release(); }
        buf->SetCurrentLength(len);
    }
    else
    {
        if (FAILED(MFCreateMemoryBuffer((DWORD)need, &buf))) return -2;
        BYTE* dst = nullptr;
        if (FAILED(buf->Lock(&dst, nullptr, nullptr))) { buf->Release(); return -2; }
        ToNV12(bgra, stride, e->w, e->h, dst);
        buf->Unlock();
        buf->SetCurrentLength((DWORD)need);
    }

    IMFSample* s = nullptr;
    if (FAILED(MFCreateSample(&s))) { buf->Release(); return -2; }
    s->AddBuffer(buf);
    buf->Release();
    LONGLONG dur = 10000000LL / e->fps;
    s->SetSampleTime(e->frame * dur);
    s->SetSampleDuration(dur);
    e->frame++;

    if (forceKey)
    {
        SetCodecU32(e->codec, CODECAPI_AVEncVideoForceKeyFrame, 1);
        s->SetUINT32(MFSampleExtension_CleanPoint, TRUE);
    }

    int written = 0, got = 0;
    HRESULT hr;
    if (!e->async)
    {
        hr = e->mft->ProcessInput(0, s, 0);
        if (hr == MF_E_NOTACCEPTING)
        {
            while ((hr = PullOutput(e, out, cap, &written)) == S_OK) {}
            hr = e->mft->ProcessInput(0, s, 0);
        }
        if (SUCCEEDED(hr))
            while ((hr = PullOutput(e, out, cap, &written)) == S_OK) {}
        s->Release();
        return FAILED(hr) ? -3 : written;
    }

    DWORD t0 = GetTickCount();
    while (e->needInput == 0)
    {
        hr = PumpEvents(e, out, cap, &written, &got, 2);
        if (FAILED(hr)) { s->Release(); return -3; }
        if (GetTickCount() - t0 > 1000) { s->Release(); return -4; }
    }
    hr = e->mft->ProcessInput(0, s, 0);
    s->Release();
    if (FAILED(hr)) return -3;
    e->needInput--;
    t0 = GetTickCount();
    int before = got;
    while (got == before && GetTickCount() - t0 < 80)
    {
        hr = PumpEvents(e, out, cap, &written, &got, 2);
        if (FAILED(hr)) return -3;
    }
    return written;
}

static void enc_destroy(void* handle)
{
    Destroy(static_cast<Encoder*>(handle));
}

int CodecIndex(const std::string& name)
{
    for (int i = 0; i < 3; i++) if (name == kCodecs[i]) return i;
    return -1;
}

const std::vector<std::string>& VideoEncoder::Available()
{
    static const std::vector<std::string> list = [] {
        std::vector<std::string> r;
        int mask = enc_probe();
        for (int i = 0; i < 3; i++) if (mask & (1 << i)) r.push_back(kCodecs[i]);
        return r;
    }();
    return list;
}

std::unique_ptr<VideoEncoder> VideoEncoder::Create(const std::string& codec, int w, int h, int fps, int kbps, std::wstring& error)
{
    int index = CodecIndex(codec);
    if (index < 0) { error = L"unknown codec"; return nullptr; }
    wchar_t name[128] = {}, err[256] = {};
    void* handle = enc_create(index, w, h, fps, kbps, nullptr, name, ARRAYSIZE(name), err, ARRAYSIZE(err));
    if (!handle) { error = err; return nullptr; }
    std::unique_ptr<VideoEncoder> e(new VideoEncoder());
    e->handle_ = handle;
    e->codec = codec;
    e->index = index;
    e->name = name;
    e->out_.resize(16 << 20);
    return e;
}

VideoEncoder::~VideoEncoder() { enc_destroy(handle_); }

bool VideoEncoder::Encode(const uint32_t* bgra, int stride, bool forceKey, const std::function<void(const uint8_t*, size_t, bool)>& unit)
{
    int n = enc_encode(handle_, (const BYTE*)bgra, stride, forceKey ? 1 : 0, out_.data(), (int)out_.size());
    if (n < 0) return false;
    for (int p = 0; p + 5 <= n;)
    {
        uint32_t len;
        memcpy(&len, out_.data() + p, 4);
        bool key = out_[p + 4] != 0;
        p += 5;
        if (len > (uint32_t)(n - p)) break;
        unit(out_.data() + p, len, key);
        p += (int)len;
    }
    return true;
}
