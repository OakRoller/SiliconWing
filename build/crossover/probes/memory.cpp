#define INITGUID
#include <cstdio>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <windows.h>
#define CHECK(expr)                                                                                \
    do {                                                                                           \
        HRESULT hr = (expr);                                                                       \
        if (FAILED(hr)) {                                                                          \
            printf("%s failed %08lx\n", #expr, hr);                                                \
            return 1;                                                                              \
        }                                                                                          \
    } while (0)
int main(int argc, char **argv) {
    setbuf(stdout, nullptr);
    IDXGIFactory1 *factory;
    CHECK(CreateDXGIFactory1(IID_PPV_ARGS(&factory)));
    IDXGIAdapter1 *adapter = nullptr;
    DXGI_ADAPTER_DESC1 desc{};
    UINT selected = argc > 1 ? atoi(argv[1]) : 0;
    bool found = false;
    for (UINT i = 0;; i++) {
        if (factory->EnumAdapters1(i, &adapter) == DXGI_ERROR_NOT_FOUND)
            break;
        CHECK(adapter->GetDesc1(&desc));
        printf("adapter %ls vendor %04x dedicated %llu\n", desc.Description, desc.VendorId,
               (unsigned long long)desc.DedicatedVideoMemory);
        printf("index=%u device=%04x luid=%08lx:%08lx shared=%llu flags=%u\n", i, desc.DeviceId,
               desc.AdapterLuid.HighPart, desc.AdapterLuid.LowPart,
               (unsigned long long)desc.SharedSystemMemory, desc.Flags);
        if (i == selected)
            found = true;
        adapter->Release();
    }
    if (!found)
        return 3;
    CHECK(factory->EnumAdapters1(selected, &adapter));
    ID3D12Device *dev;
    CHECK(D3D12CreateDevice(adapter, D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&dev)));
    D3D12_FEATURE_DATA_ARCHITECTURE arch{};
    CHECK(dev->CheckFeatureSupport(D3D12_FEATURE_ARCHITECTURE, &arch, sizeof(arch)));
    printf("UMA=%d CacheCoherentUMA=%d TileBasedRenderer=%d\n", arch.UMA, arch.CacheCoherentUMA,
           arch.TileBasedRenderer);
    ID3D12Resource *res[3];
    const char *names[] = {"DEFAULT", "UPLOAD", "READBACK"};
    for (int i = 0; i < 3; i++) {
        D3D12_HEAP_PROPERTIES props{};
        props.Type = (D3D12_HEAP_TYPE)(i + 1);
        props.CreationNodeMask = props.VisibleNodeMask = 1;
        D3D12_RESOURCE_DESC r{};
        r.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
        r.Width = (67 + i * 4) * 1024ull * 1024;
        r.Height = r.DepthOrArraySize = r.MipLevels = r.SampleDesc.Count = 1;
        r.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
        auto custom = dev->GetCustomHeapProperties(0, props.Type);
        printf("creating %s %llu bytes pool=%u page=%u\n", names[i], r.Width,
               custom.MemoryPoolPreference, custom.CPUPageProperty);
        CHECK(dev->CreateCommittedResource(&props, D3D12_HEAP_FLAG_NONE, &r,
                                           i == 1 ? D3D12_RESOURCE_STATE_GENERIC_READ
                                                  : D3D12_RESOURCE_STATE_COPY_DEST,
                                           nullptr, IID_PPV_ARGS(&res[i])));
    }
    UINT *p = nullptr;
    CHECK(res[1]->Map(0, nullptr, (void **)&p));
    *p = 0x1234abcd;
    res[1]->Unmap(0, nullptr);
    ID3D12CommandQueue *q;
    D3D12_COMMAND_QUEUE_DESC qd{};
    CHECK(dev->CreateCommandQueue(&qd, IID_PPV_ARGS(&q)));
    ID3D12CommandAllocator *a;
    CHECK(dev->CreateCommandAllocator(qd.Type, IID_PPV_ARGS(&a)));
    ID3D12GraphicsCommandList *l;
    CHECK(dev->CreateCommandList(0, qd.Type, a, nullptr, IID_PPV_ARGS(&l)));
    l->CopyBufferRegion(res[0], 0, res[1], 0, 4);
    D3D12_RESOURCE_BARRIER b{};
    b.Transition.pResource = res[0];
    b.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_DEST;
    b.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
    b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    l->ResourceBarrier(1, &b);
    l->CopyBufferRegion(res[2], 0, res[0], 0, 4);
    CHECK(l->Close());
    ID3D12CommandList *lists[] = {l};
    q->ExecuteCommandLists(1, lists);
    ID3D12Fence *f;
    CHECK(dev->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&f)));
    CHECK(q->Signal(f, 1));
    HANDLE e = CreateEvent(nullptr, FALSE, FALSE, nullptr);
    CHECK(f->SetEventOnCompletion(1, e));
    if (WaitForSingleObject(e, 30000) != WAIT_OBJECT_0)
        return 2;
    CHECK(res[2]->Map(0, nullptr, (void **)&p));
    UINT got = *p;
    res[2]->Unmap(0, nullptr);
    printf("readback=%08x\n", got);
    if (argc > 2)
        Sleep(8000);
    return got != 0x1234abcd;
}
