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
int main() {
    setbuf(stdout, nullptr);
    HWND win =
        CreateWindowExW(0, L"STATIC", L"NVK D3D12 Present", WS_OVERLAPPEDWINDOW | WS_VISIBLE, 50,
                        50, 660, 500, nullptr, nullptr, GetModuleHandle(nullptr), nullptr);
    if (!win)
        return 2;
    IDXGIFactory4 *fac;
    CHECK(CreateDXGIFactory1(IID_PPV_ARGS(&fac)));
    IDXGIAdapter1 *adapter;
    CHECK(fac->EnumAdapters1(0, &adapter));
    ID3D12Device *dev;
    CHECK(D3D12CreateDevice(adapter, D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&dev)));
    ID3D12CommandQueue *q;
    D3D12_COMMAND_QUEUE_DESC qd{};
    CHECK(dev->CreateCommandQueue(&qd, IID_PPV_ARGS(&q)));
    DXGI_SWAP_CHAIN_DESC1 sd{};
    sd.Width = 640;
    sd.Height = 480;
    sd.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    sd.BufferCount = 2;
    sd.SampleDesc.Count = 1;
    sd.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    IDXGISwapChain1 *s;
    CHECK(fac->CreateSwapChainForHwnd(q, win, &sd, nullptr, nullptr, &s));
    IDXGISwapChain3 *chain;
    CHECK(s->QueryInterface(IID_PPV_ARGS(&chain)));
    D3D12_DESCRIPTOR_HEAP_DESC hd{};
    hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
    hd.NumDescriptors = 1;
    ID3D12DescriptorHeap *heap;
    CHECK(dev->CreateDescriptorHeap(&hd, IID_PPV_ARGS(&heap)));
    auto handle = heap->GetCPUDescriptorHandleForHeapStart();
    ID3D12Fence *f;
    CHECK(dev->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&f)));
    HANDLE e = CreateEvent(nullptr, FALSE, FALSE, nullptr);
    for (UINT i = 0; i < 6; i++) {
        ID3D12CommandAllocator *a;
        CHECK(dev->CreateCommandAllocator(qd.Type, IID_PPV_ARGS(&a)));
        ID3D12GraphicsCommandList *l;
        CHECK(dev->CreateCommandList(0, qd.Type, a, nullptr, IID_PPV_ARGS(&l)));
        ID3D12Resource *r;
        CHECK(chain->GetBuffer(chain->GetCurrentBackBufferIndex(), IID_PPV_ARGS(&r)));
        dev->CreateRenderTargetView(r, nullptr, handle);
        D3D12_RESOURCE_BARRIER b{};
        b.Transition.pResource = r;
        b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
        b.Transition.StateBefore = D3D12_RESOURCE_STATE_PRESENT;
        b.Transition.StateAfter = D3D12_RESOURCE_STATE_RENDER_TARGET;
        l->ResourceBarrier(1, &b);
        float color[4] = {0, 0, 0, 1};
        color[i % 3] = 1;
        l->ClearRenderTargetView(handle, color, 0, nullptr);
        b.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
        b.Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
        l->ResourceBarrier(1, &b);
        CHECK(l->Close());
        ID3D12CommandList *lists[] = {l};
        q->ExecuteCommandLists(1, lists);
        CHECK(chain->Present(1, 0));
        CHECK(q->Signal(f, i + 1));
        CHECK(f->SetEventOnCompletion(i + 1, e));
        if (WaitForSingleObject(e, 10000) != WAIT_OBJECT_0)
            return 3;
        printf("present %u OK\n", i);
        r->Release();
        l->Release();
        a->Release();
        MSG m;
        while (PeekMessage(&m, nullptr, 0, 0, PM_REMOVE)) {
            TranslateMessage(&m);
            DispatchMessage(&m);
        }
        Sleep(250);
    }
    return 0;
}
