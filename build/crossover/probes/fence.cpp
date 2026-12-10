#define INITGUID
#include <cstdio>
#include <cstdlib>
#include <d3d12.h>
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
    setvbuf(stdout, nullptr, _IONBF, 0);
    ID3D12Device *device = nullptr;
    ID3D12CommandQueue *queue = nullptr;
    ID3D12Fence *fence = nullptr;
    CHECK(D3D12CreateDevice(nullptr, D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&device)));
    D3D12_COMMAND_QUEUE_DESC desc = {};
    CHECK(device->CreateCommandQueue(&desc, IID_PPV_ARGS(&queue)));
    SECURITY_ATTRIBUTES inherit = {sizeof(inherit), nullptr, TRUE};
    if (argc == 3) {
        HANDLE shared = (HANDLE)strtoull(argv[1], nullptr, 16);
        HANDLE ready = (HANDLE)strtoull(argv[2], nullptr, 16);
        CHECK(device->OpenSharedHandle(shared, IID_PPV_ARGS(&fence)));
        CloseHandle(shared);
        if (fence->GetCompletedValue() != 5)
            return 2;
        CHECK(queue->Wait(fence, 6));
        CHECK(queue->Signal(fence, 7));
        printf("child %lu opened handle, queued wait(6) and signal(7)\n", GetCurrentProcessId());
        SetEvent(ready);
        HANDLE done = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        CHECK(fence->SetEventOnCompletion(7, done));
        return WaitForSingleObject(done, 15000) == WAIT_OBJECT_0 ? 0 : 3;
    }
    CHECK(device->CreateFence(
        5, (D3D12_FENCE_FLAGS)(D3D12_FENCE_FLAG_SHARED | D3D12_FENCE_FLAG_SHARED_CROSS_ADAPTER),
        IID_PPV_ARGS(&fence)));
    HANDLE shared = nullptr;
    CHECK(device->CreateSharedHandle(fence, &inherit, GENERIC_ALL, nullptr, &shared));
    HANDLE ready = CreateEventW(&inherit, FALSE, FALSE, nullptr);
    wchar_t path[MAX_PATH], cmd[1024];
    GetModuleFileNameW(nullptr, path, MAX_PATH);
    swprintf(cmd, 1024, L"\"%ls\" %llx %llx", path, (unsigned long long)shared,
             (unsigned long long)ready);
    PROCESS_INFORMATION child = {};
    STARTUPINFOW startup = {sizeof(startup)};
    if (!CreateProcessW(path, cmd, nullptr, nullptr, TRUE, 0, nullptr, nullptr, &startup, &child))
        return 4;
    if (WaitForSingleObject(ready, 25000) != WAIT_OBJECT_0)
        return 5;
    HANDLE done = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    CHECK(fence->SetEventOnCompletion(7, done));
    if (WaitForSingleObject(done, 250) != WAIT_TIMEOUT || fence->GetCompletedValue() != 5)
        return 6;
    CHECK(queue->Signal(fence, 6));
    if (WaitForSingleObject(done, 15000) != WAIT_OBJECT_0 || fence->GetCompletedValue() != 7)
        return 7;
    if (WaitForSingleObject(child.hProcess, 15000) != WAIT_OBJECT_0)
        return 8;
    DWORD code;
    GetExitCodeProcess(child.hProcess, &code);
    printf("parent %lu observed 5 -> 7, child exit %lu\n", GetCurrentProcessId(), code);
    return code;
}
