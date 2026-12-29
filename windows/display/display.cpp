#define WIN32_NO_STATUS
#include <windows.h>
#undef WIN32_NO_STATUS
#include <ntstatus.h>
#include <initguid.h>
#include <d3d11.h>
#include <dxgi1_5.h>
#include <avrt.h>
#include <wrl/client.h>
#include <wdf.h>
#include <IddCx.h>
#include <new>
#include "edid.h"

using Microsoft::WRL::ComPtr;

namespace
{
    constexpr GUID kContainer = { 0x7c1c6a0e, 0x5d0b, 0x4b53, { 0x9e, 0x0b, 0x3e, 0x6b, 0x1e, 0x6f, 0x2a, 0x51 } };

    ModeList Modes()
    {
        auto read = [](const wchar_t* name) {
            DWORD v = 0, size = sizeof(v);
            RegGetValueW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\APart\\Display", name, RRF_RT_REG_DWORD, nullptr, &v, &size);
            return v;
        };
        return MakeModes(read(L"Width"), read(L"Height"));
    }

    DISPLAYCONFIG_VIDEO_SIGNAL_INFO Signal(const DisplayMode& m, bool target)
    {
        DISPLAYCONFIG_VIDEO_SIGNAL_INFO s = {};
        s.totalSize = s.activeSize = { m.width, m.height };
        s.AdditionalSignalInfo.vSyncFreqDivider = target ? 1 : 0;
        s.AdditionalSignalInfo.videoStandard = 255;
        s.vSyncFreq = { m.hz, 1 };
        s.hSyncFreq = { m.hz * m.height, 1 };
        s.pixelRate = (UINT64)m.width * m.height * m.hz;
        s.scanLineOrdering = DISPLAYCONFIG_SCANLINE_ORDERING_PROGRESSIVE;
        return s;
    }

    class FrameSink
    {
        IDDCX_SWAPCHAIN chain_;
        LUID gpu_;
        HANDLE frame_, stop_, thread_ = nullptr;

        HRESULT CreateDevice(ComPtr<ID3D11Device>& device) const
        {
            ComPtr<IDXGIFactory5> factory;
            ComPtr<IDXGIAdapter1> adapter;
            HRESULT hr = CreateDXGIFactory2(0, IID_PPV_ARGS(&factory));
            if (SUCCEEDED(hr)) hr = factory->EnumAdapterByLuid(gpu_, IID_PPV_ARGS(&adapter));
            if (SUCCEEDED(hr)) hr = D3D11CreateDevice(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                                                      nullptr, 0, D3D11_SDK_VERSION, &device, nullptr, nullptr);
            return hr;
        }

        void Loop() const
        {
            ComPtr<ID3D11Device> device;
            ComPtr<IDXGIDevice> dxgi;
            if (FAILED(CreateDevice(device)) || FAILED(device.As(&dxgi))) { WaitForSingleObject(stop_, 100); return; }
            IDARG_IN_SWAPCHAINSETDEVICE set = { dxgi.Get() };
            if (FAILED(IddCxSwapChainSetDevice(chain_, &set))) return;
            for (HANDLE events[] = { stop_, frame_ };;)
            {
                IDARG_OUT_RELEASEANDACQUIREBUFFER out = {};
                HRESULT hr = IddCxSwapChainReleaseAndAcquireBuffer(chain_, &out);
                if (hr == E_PENDING)
                {
                    DWORD w = WaitForMultipleObjects(ARRAYSIZE(events), events, FALSE, 16);
                    if (w == WAIT_OBJECT_0 + 1 || w == WAIT_TIMEOUT) continue;
                    return;
                }
                if (FAILED(hr)) return;
                if (out.MetaData.pSurface) out.MetaData.pSurface->Release();
                if (FAILED(IddCxSwapChainFinishedProcessingFrame(chain_))) return;
                if (WaitForSingleObject(stop_, 0) == WAIT_OBJECT_0) return;
            }
        }

        static DWORD WINAPI Thread(void* p)
        {
            auto* self = (FrameSink*)p;
            DWORD task = 0;
            HANDLE mm = AvSetMmThreadCharacteristicsW(L"Distribution", &task);
            self->Loop();
            WdfObjectDelete(self->chain_);
            if (mm) AvRevertMmThreadCharacteristics(mm);
            return 0;
        }

    public:
        FrameSink(IDDCX_SWAPCHAIN chain, LUID gpu, HANDLE frame)
            : chain_(chain), gpu_(gpu), frame_(frame), stop_(CreateEventW(nullptr, TRUE, FALSE, nullptr)) {}
        FrameSink(const FrameSink&) = delete;
        FrameSink& operator=(const FrameSink&) = delete;

        bool Start()
        {
            if (stop_) thread_ = CreateThread(nullptr, 0, Thread, this, 0, nullptr);
            return thread_ != nullptr;
        }

        ~FrameSink()
        {
            if (thread_)
            {
                SetEvent(stop_);
                WaitForSingleObject(thread_, INFINITE);
                CloseHandle(thread_);
            }
            if (stop_) CloseHandle(stop_);
        }
    };

    struct DeviceContext { IDDCX_ADAPTER adapter; };
    struct AdapterContext { bool ready; };
    struct MonitorContext
    {
        FrameSink* sink;
        HANDLE cursor;
    };
    WDF_DECLARE_CONTEXT_TYPE_WITH_NAME(DeviceContext, OfDevice)
    WDF_DECLARE_CONTEXT_TYPE_WITH_NAME(AdapterContext, OfAdapter)
    WDF_DECLARE_CONTEXT_TYPE_WITH_NAME(MonitorContext, OfMonitor)

    void StopSink(MonitorContext* c)
    {
        delete c->sink;
        c->sink = nullptr;
    }

    NTSTATUS ParseDescription(const IDARG_IN_PARSEMONITORDESCRIPTION* in, IDARG_OUT_PARSEMONITORDESCRIPTION* out)
    {
        const ModeList l = Modes();
        out->MonitorModeBufferOutputCount = l.count;
        out->PreferredMonitorModeIdx = 0;
        if (in->MonitorModeBufferInputCount == 0) return STATUS_SUCCESS;
        if (in->MonitorModeBufferInputCount < l.count) return STATUS_BUFFER_TOO_SMALL;
        for (UINT i = 0; i < l.count; i++)
        {
            IDDCX_MONITOR_MODE m = {};
            m.Size = sizeof(m);
            m.Origin = IDDCX_MONITOR_MODE_ORIGIN_MONITORDESCRIPTOR;
            m.MonitorVideoSignalInfo = Signal(l.items[i], false);
            in->pMonitorModes[i] = m;
        }
        return STATUS_SUCCESS;
    }

    NTSTATUS DefaultModes(IDDCX_MONITOR, const IDARG_IN_GETDEFAULTDESCRIPTIONMODES*, IDARG_OUT_GETDEFAULTDESCRIPTIONMODES*)
    {
        return STATUS_NOT_IMPLEMENTED;
    }

    NTSTATUS TargetModes(IDDCX_MONITOR, const IDARG_IN_QUERYTARGETMODES* in, IDARG_OUT_QUERYTARGETMODES* out)
    {
        const ModeList l = Modes();
        out->TargetModeBufferOutputCount = l.count;
        if (in->TargetModeBufferInputCount < l.count) return in->TargetModeBufferInputCount ? STATUS_BUFFER_TOO_SMALL : STATUS_SUCCESS;
        for (UINT i = 0; i < l.count; i++)
        {
            IDDCX_TARGET_MODE m = {};
            m.Size = sizeof(m);
            m.TargetVideoSignalInfo.targetVideoSignalInfo = Signal(l.items[i], true);
            in->pTargetModes[i] = m;
        }
        return STATUS_SUCCESS;
    }

    NTSTATUS CommitModes(IDDCX_ADAPTER, const IDARG_IN_COMMITMODES*) { return STATUS_SUCCESS; }

    NTSTATUS AssignSwapChain(IDDCX_MONITOR monitor, const IDARG_IN_SETSWAPCHAIN* in)
    {
        MonitorContext* c = OfMonitor(monitor);
        StopSink(c);
        auto* sink = new (std::nothrow) FrameSink(in->hSwapChain, in->RenderAdapterLuid, in->hNextSurfaceAvailable);
        if (!sink || !sink->Start())
        {
            delete sink;
            WdfObjectDelete(in->hSwapChain);
            return STATUS_SUCCESS;
        }
        c->sink = sink;

        if (!c->cursor) c->cursor = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        if (c->cursor)
        {
            IDARG_IN_SETUP_HWCURSOR cur = {};
            cur.CursorInfo.Size = sizeof(cur.CursorInfo);
            cur.CursorInfo.ColorXorCursorSupport = IDDCX_XOR_CURSOR_SUPPORT_FULL;
            cur.CursorInfo.AlphaCursorSupport = TRUE;
            cur.CursorInfo.MaxX = cur.CursorInfo.MaxY = 256;
            cur.hNewCursorDataAvailable = c->cursor;
            (void)IddCxMonitorSetupHardwareCursor(monitor, &cur);
        }
        return STATUS_SUCCESS;
    }

    NTSTATUS UnassignSwapChain(IDDCX_MONITOR monitor)
    {
        StopSink(OfMonitor(monitor));
        return STATUS_SUCCESS;
    }

    void MonitorCleanup(WDFOBJECT o)
    {
        MonitorContext* c = OfMonitor(o);
        StopSink(c);
        if (c->cursor) CloseHandle(c->cursor);
        c->cursor = nullptr;
    }

    NTSTATUS AdapterReady(IDDCX_ADAPTER adapter, const IDARG_IN_ADAPTER_INIT_FINISHED* in)
    {
        if (!NT_SUCCESS(in->AdapterInitStatus)) return STATUS_SUCCESS;
        if (OfAdapter(adapter)->ready) return STATUS_SUCCESS;

        Edid edid = MakeEdid(Modes().items[0]);
        WDF_OBJECT_ATTRIBUTES attr;
        WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&attr, MonitorContext);
        attr.EvtCleanupCallback = MonitorCleanup;
        IDDCX_MONITOR_INFO info = {};
        info.Size = sizeof(info);
        info.MonitorType = DISPLAYCONFIG_OUTPUT_TECHNOLOGY_INDIRECT_WIRED;
        info.ConnectorIndex = 0;
        info.MonitorContainerId = kContainer;
        info.MonitorDescription.Size = sizeof(info.MonitorDescription);
        info.MonitorDescription.Type = IDDCX_MONITOR_DESCRIPTION_TYPE_EDID;
        info.MonitorDescription.DataSize = (UINT)edid.size();
        info.MonitorDescription.pData = edid.data();
        IDARG_IN_MONITORCREATE create = { &attr, &info };
        IDARG_OUT_MONITORCREATE created = {};
        NTSTATUS st = IddCxMonitorCreate(adapter, &create, &created);
        if (!NT_SUCCESS(st)) return st;
        IDARG_OUT_MONITORARRIVAL arrived = {};
        st = IddCxMonitorArrival(created.MonitorObject, &arrived);
        if (NT_SUCCESS(st)) OfAdapter(adapter)->ready = true;
        else WdfObjectDelete(created.MonitorObject);
        return st;
    }

    NTSTATUS D0Entry(WDFDEVICE device, WDF_POWER_DEVICE_STATE)
    {
        DeviceContext* c = OfDevice(device);
        if (c->adapter) return STATUS_SUCCESS;
        IDDCX_ENDPOINT_VERSION version = {};
        version.Size = sizeof(version);
        version.MajorVer = 1;
        IDDCX_ADAPTER_CAPS caps = {};
        caps.Size = sizeof(caps);
        caps.MaxMonitorsSupported = 1;
        caps.EndPointDiagnostics.Size = sizeof(caps.EndPointDiagnostics);
        caps.EndPointDiagnostics.GammaSupport = IDDCX_FEATURE_IMPLEMENTATION_NONE;
        caps.EndPointDiagnostics.TransmissionType = IDDCX_TRANSMISSION_TYPE_WIRED_OTHER;
        caps.EndPointDiagnostics.pEndPointFriendlyName = L"A/Part Display";
        caps.EndPointDiagnostics.pEndPointManufacturerName = L"A/Part";
        caps.EndPointDiagnostics.pEndPointModelName = L"A/Part Display";
        caps.EndPointDiagnostics.pFirmwareVersion = &version;
        caps.EndPointDiagnostics.pHardwareVersion = &version;
        WDF_OBJECT_ATTRIBUTES attr;
        WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&attr, AdapterContext);
        IDARG_IN_ADAPTER_INIT init = { device, &caps, &attr };
        IDARG_OUT_ADAPTER_INIT out = {};
        NTSTATUS st = IddCxAdapterInitAsync(&init, &out);
        if (NT_SUCCESS(st)) c->adapter = out.AdapterObject;
        return st;
    }

    NTSTATUS DeviceAdd(WDFDRIVER, PWDFDEVICE_INIT init)
    {
        WDF_PNPPOWER_EVENT_CALLBACKS power;
        WDF_PNPPOWER_EVENT_CALLBACKS_INIT(&power);
        power.EvtDeviceD0Entry = D0Entry;
        WdfDeviceInitSetPnpPowerEventCallbacks(init, &power);

        IDD_CX_CLIENT_CONFIG cfg;
        IDD_CX_CLIENT_CONFIG_INIT(&cfg);
        cfg.EvtIddCxAdapterInitFinished = AdapterReady;
        cfg.EvtIddCxAdapterCommitModes = CommitModes;
        cfg.EvtIddCxParseMonitorDescription = ParseDescription;
        cfg.EvtIddCxMonitorGetDefaultDescriptionModes = DefaultModes;
        cfg.EvtIddCxMonitorQueryTargetModes = TargetModes;
        cfg.EvtIddCxMonitorAssignSwapChain = AssignSwapChain;
        cfg.EvtIddCxMonitorUnassignSwapChain = UnassignSwapChain;
        NTSTATUS st = IddCxDeviceInitConfig(init, &cfg);
        if (!NT_SUCCESS(st)) return st;

        WDF_OBJECT_ATTRIBUTES attr;
        WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&attr, DeviceContext);
        WDFDEVICE device = nullptr;
        st = WdfDeviceCreate(&init, &attr, &device);
        return NT_SUCCESS(st) ? IddCxDeviceInitialize(device) : st;
    }
}

extern "C" BOOL WINAPI DllMain(HINSTANCE module, DWORD reason, void*)
{
    if (reason == DLL_PROCESS_ATTACH) DisableThreadLibraryCalls(module);
    return TRUE;
}

extern "C" NTSTATUS DriverEntry(PDRIVER_OBJECT driver, PUNICODE_STRING path)
{
    WDF_DRIVER_CONFIG cfg;
    WDF_DRIVER_CONFIG_INIT(&cfg, DeviceAdd);
    return WdfDriverCreate(driver, path, WDF_NO_OBJECT_ATTRIBUTES, &cfg, WDF_NO_HANDLE);
}
