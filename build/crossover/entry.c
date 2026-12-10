// Wine loads the MoltenVK entry points from this private directory.
#define VK_USE_PLATFORM_METAL_EXT
#include <vulkan/vulkan.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>

static pthread_once_t once = PTHREAD_ONCE_INIT;
static PFN_vkGetInstanceProcAddr instance_proc;
static _Atomic(PFN_vkGetDeviceProcAddr) device_proc;

static void load_nvk(void)
{
    void *lib = dlopen("@loader_path/libvulkan_nouveau.dylib", RTLD_NOW | RTLD_LOCAL);
    if (lib)
        instance_proc = (PFN_vkGetInstanceProcAddr)dlsym(lib, "vk_icdGetInstanceProcAddr");
    if (instance_proc && getenv("SILICONWING_TRACE_LOADER")) {
        Dl_info info;
        if (dladdr((const void *)instance_proc, &info))
            fprintf(stderr, "CrossOver NVK ICD: %s\n", info.dli_fname);
    }
    if (!instance_proc)
        fprintf(stderr, "CrossOver NVK loader: %s\n", dlerror());
}

VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL vkGetInstanceProcAddr(VkInstance instance, const char *name)
{
    pthread_once(&once, load_nvk);
    if (!instance_proc)
        return NULL;
    if (instance && !atomic_load(&device_proc))
        atomic_store(&device_proc, (PFN_vkGetDeviceProcAddr)instance_proc(instance, "vkGetDeviceProcAddr"));
    return instance_proc(instance, name);
}

VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL vkGetDeviceProcAddr(VkDevice device, const char *name)
{
    PFN_vkGetDeviceProcAddr proc = atomic_load(&device_proc);
    return proc ? proc(device, name) : NULL;
}

VKAPI_ATTR VkResult VKAPI_CALL vkCreateMetalSurfaceEXT(VkInstance instance,
        const VkMetalSurfaceCreateInfoEXT *info, const VkAllocationCallbacks *alloc, VkSurfaceKHR *out)
{
    PFN_vkCreateMetalSurfaceEXT create = (PFN_vkCreateMetalSurfaceEXT)
        vkGetInstanceProcAddr(instance, "vkCreateMetalSurfaceEXT");
    return create ? create(instance, info, alloc, out) : VK_ERROR_EXTENSION_NOT_PRESENT;
}
