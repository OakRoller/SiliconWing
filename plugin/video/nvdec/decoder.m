// RTX 3070 VideoToolbox decoder. Each VT session owns its channel, reference pictures and state.
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#include <pthread.h>
#include <dlfcn.h>
#include <os/log.h>
#include "av1dec.h"
#include "dec.h"

typedef struct CMBaseProtocolVTable CMBaseProtocolVTable;
typedef struct CMBaseProtocolTable CMBaseProtocolTable;
#include "VTVideoDecoderSPI.h"

typedef struct {
    FourCharCode codec;
    uint64_t registry;
    Rm rm;
    Av1Dec *av1;
    H264Dec *avc;
    VTVideoDecoderSession session;
    CFDictionaryRef color;
    int lengthSize, width, height;
    OSType format;
    bool fullRange, started;
    pthread_mutex_t lock;
} Decoder;

static Decoder *state(CMBaseObjectRef object)
{
    return *(Decoder **)CMBaseObjectGetDerivedStorage(object);
}

// RM and Metal both open the NVAccel service. A process must be able to open the actual GA104.
static uint64_t registryForRM(Rm *rm)
{
    if (!rm->card.valid || rm->card.pci_info.vendor_id != 0x10de ||
        (rm->card.pci_info.device_id != 0x2484 && rm->card.pci_info.device_id != 0x2488) ||
        rm_class(rm, RM_CLS_NVDEC) != 0xc7b0) return 0;
    io_iterator_t it;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("NVAccel"), &it)) return 0;
    io_service_t dev = IOIteratorNext(it), other = IOIteratorNext(it);
    uint64_t id = 0;
    if (dev && !other) IORegistryEntryGetRegistryEntryID(dev, &id);
    if (other) IOObjectRelease(other);
    if (dev) IOObjectRelease(dev);
    IOObjectRelease(it);
    return id;
}

static void closeSession(Decoder *d)
{
    if (d->av1) { av1dec_close(d->av1); free(d->av1); d->av1 = NULL; }
    if (d->avc) { h264dec_close(d->avc); free(d->avc); d->avc = NULL; }
    if (d->color) { CFRelease(d->color); d->color = NULL; }
    rm_close(&d->rm);
    d->session = NULL;
    d->started = false;
}

static OSStatus invalidate(CMBaseObjectRef object)
{
    Decoder *d = state(object);
    if (d) {
        pthread_mutex_lock(&d->lock);
        closeSession(d);
        pthread_mutex_unlock(&d->lock);
    }
    return noErr;
}

static void finalize(CMBaseObjectRef object)
{
    Decoder *d = state(object);
    if (!d) return;
    invalidate(object);
    pthread_mutex_destroy(&d->lock);
    free(d);
    *(Decoder **)CMBaseObjectGetDerivedStorage(object) = NULL;
}

static OSStatus property(CMBaseObjectRef object, CFStringRef key, CFAllocatorRef alloc, void *out)
{
    Decoder *d = state(object);
    if (CFEqual(key, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder)) {
        *(CFTypeRef *)out = kCFBooleanTrue;
    } else if (CFEqual(key, kVTDecompressionPropertyKey_UsingGPURegistryID) && d->registry) {
        *(CFTypeRef *)out = CFNumberCreate(alloc, kCFNumberSInt64Type, &d->registry);
    } else return kCMBaseObjectError_ValueNotAvailable;
    return noErr;
}

static OSStatus configureOutput(Decoder *d, int w, int h, OSType format)
{
    NSDictionary *attrs = @{(id)kCVPixelBufferWidthKey:@(w), (id)kCVPixelBufferHeightKey:@(h),
        (id)kCVPixelBufferPixelFormatTypeKey:@(format), (id)kCVPixelBufferIOSurfacePropertiesKey:@{},
        (id)kCVPixelBufferMetalCompatibilityKey:@YES};
    OSStatus st = VTDecoderSessionSetPixelBufferAttributes(d->session, (__bridge CFDictionaryRef)attrs);
    if (!st) { d->width = w; d->height = h; d->format = format; }
    return st;
}

static OSType pixelFormat(int depth, bool full)
{
    if (depth == 10) return full ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange;
    return full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
}

static OSStatus startAV1(Decoder *d, CMVideoFormatDescriptionRef fmt)
{
    CMVideoDimensions dim = CMVideoFormatDescriptionGetDimensions(fmt);
    NSDictionary *atoms = (__bridge NSDictionary *)CMFormatDescriptionGetExtension(fmt, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms);
    NSData *config = atoms[@"av1C"];
    if (![config isKindOfClass:NSData.class] || config.length < 4) return kVTVideoDecoderBadDataErr;
    const uint8_t *b = config.bytes;
    if (b[0] != 0x81 || (b[1] >> 5) != 0 || (b[2] & 0x20)) return kVTVideoDecoderUnsupportedDataFormatErr;
    int depth = (b[2] & 0x40) ? 10 : 8;
    if (dim.width < 128 || dim.width > 8192 || dim.height < 128 || dim.height > 8192)
        return kVTVideoDecoderUnsupportedDataFormatErr;
    d->av1 = calloc(1, sizeof(*d->av1));
    if (!d->av1 || av1dec_open(d->av1, &d->rm, dim.width, dim.height, depth)) return kVTVideoDecoderMalfunctionErr;
    if (config.length > 4 && av1dec_tu(d->av1, b + 4, config.length - 4) != 0) return kVTVideoDecoderBadDataErr;
    return configureOutput(d, dim.width, dim.height, pixelFormat(depth, d->av1->st.seq.color_range));
}

static OSStatus startAVC(Decoder *d, CMVideoFormatDescriptionRef fmt)
{
    size_t count = 0;
    if (CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, 0, NULL, NULL, &count, &d->lengthSize) ||
        !count || d->lengthSize < 1 || d->lengthSize > 4) return kVTVideoDecoderBadDataErr;
    H264Params *params = calloc(1, sizeof(*params));
    if (!params) return kVTAllocationFailedErr;
    unsigned width = 0, height = 0;
    OSStatus st = noErr;
    for (size_t i = 0; i < count && !st; i++) {
        const uint8_t *p; size_t n;
        if (CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, i, &p, &n, NULL, NULL) || !n ||
            ((p[0] & 31) == H264_NAL_SPS && h264_parse_sps(params, p, n))) st = kVTVideoDecoderBadDataErr;
    }
    for (int i = 0; i < 32 && !st; i++) {
        H264Sps *s = &params->sps[i];
        if (!s->valid) continue;
        unsigned w = 16 * (s->pic_width_in_mbs_minus1 + 1), h = 16 * (s->pic_height_in_map_units_minus1 + 1) * (2 - s->frame_mbs_only_flag);
        if (s->chroma_format_idc != 1 || s->bit_depth_luma_minus8 || s->bit_depth_chroma_minus8 ||
            w > 4096 || h > 4096 || s->width <= 0 || s->height <= 0) st = kVTVideoDecoderUnsupportedDataFormatErr;
        width = MAX(width, w); height = MAX(height, h);
        d->fullRange = s->video_full_range_flag;
    }
    free(params);
    if (st || !width) return st ? st : kVTVideoDecoderBadDataErr;
    d->avc = calloc(1, sizeof(*d->avc));
    if (!d->avc || h264dec_open(d->avc, &d->rm, width, height)) return kVTVideoDecoderMalfunctionErr;
    for (size_t i = 0; i < count; i++) {
        const uint8_t *p; size_t n;
        if (CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, i, &p, &n, NULL, NULL) ||
            h264dec_nal(d->avc, p, n) < 0) return kVTVideoDecoderBadDataErr;
    }
    CMVideoDimensions dim = CMVideoFormatDescriptionGetDimensions(fmt);
    return configureOutput(d, dim.width, dim.height, pixelFormat(8, d->fullRange));
}

static OSStatus start(VTVideoDecoderRef object, VTVideoDecoderSession session, CMVideoFormatDescriptionRef fmt)
{
    Decoder *d = state((CMBaseObjectRef)object);
    pthread_mutex_lock(&d->lock);
    closeSession(d);
    d->session = session;
    OSStatus st = kVTVideoDecoderNotAvailableNowErr;
    if (!rm_open(&d->rm) && (d->registry = registryForRM(&d->rm)) && !rm_va_init(&d->rm)) {
        st = d->codec == kCMVideoCodecType_AV1 ? startAV1(d, fmt) : startAVC(d, fmt);
    }
    if (st) closeSession(d);
    else {
        NSMutableDictionary *color = [NSMutableDictionary dictionary];
        for (id key in @[(id)kCMFormatDescriptionExtension_ColorPrimaries,(id)kCMFormatDescriptionExtension_TransferFunction,
              (id)kCMFormatDescriptionExtension_YCbCrMatrix,(id)kCMFormatDescriptionExtension_MasteringDisplayColorVolume,
              (id)kCMFormatDescriptionExtension_ContentLightLevelInfo]) {
            id value = (__bridge id)CMFormatDescriptionGetExtension(fmt, (__bridge CFStringRef)key);
            if (value) color[key] = value;
        }
        d->color = (CFDictionaryRef)CFBridgingRetain(color);
        d->started = true;
        os_log_info(OS_LOG_DEFAULT, "SiliconWing NVDEC session codec=%{public}x registry=%llu", d->codec, d->registry);
    }
    pthread_mutex_unlock(&d->lock);
    return st;
}

static int decodeAVC(H264Dec *avc, int lengthSize, const uint8_t *data, size_t size)
{
    size_t pos = 0, len; const uint8_t *nal;
    while (pos < size) {
        if (!h264_next_lenpfx(data, size, lengthSize, &pos, &nal, &len) || h264dec_nal(avc, nal, len) < 0) return -1;
    }
    if (h264dec_flush(avc) < 0) return -1;
    return h264dec_pop(avc) ? 1 : 0;
}

static OSStatus copyPicture(Decoder *d, CVPixelBufferRef *out)
{
    int w = d->av1 ? d->av1->cur_w : d->avc->cur_w, h = d->av1 ? d->av1->cur_h : d->avc->cur_h;
    int depth = d->av1 ? d->av1->bit_depth : 8;
    OSType fmt = pixelFormat(depth, d->av1 ? d->av1->st.seq.color_range : d->fullRange);
    if (w <= 0 || h <= 0) return kVTVideoDecoderBadDataErr;
    if (w != d->width || h != d->height || fmt != d->format) {
        OSStatus st = configureOutput(d, w, h, fmt); if (st) return st;
    }
    CVPixelBufferPoolRef pool = VTDecoderSessionGetPixelBufferPool(d->session);
    if (!pool || CVPixelBufferPoolCreatePixelBuffer(NULL, pool, out)) return kVTAllocationFailedErr;
    CVPixelBufferRef pb = *out;
    if (CVPixelBufferGetPixelFormatType(pb) != fmt || CVPixelBufferGetPlaneCount(pb) != 2 ||
        CVPixelBufferGetWidth(pb) != (size_t)w || CVPixelBufferGetHeight(pb) != (size_t)h ||
        CVPixelBufferLockBaseAddress(pb, 0)) return kVTVideoDecoderMalfunctionErr;
    uint8_t *y = CVPixelBufferGetBaseAddressOfPlane(pb, 0), *uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1);
    size_t ys = CVPixelBufferGetBytesPerRowOfPlane(pb,0), cs = CVPixelBufferGetBytesPerRowOfPlane(pb,1);
    int bps = depth > 8 ? 2 : 1;
    OSStatus st = kVTVideoDecoderMalfunctionErr;
    if (y && uv && ys >= (size_t)w*bps && cs >= (size_t)((w+1)&~1)*bps) {
        if (d->av1) av1dec_read_nv12(d->av1, d->av1->cur_surf, y, ys, uv, cs, w, h);
        else h264dec_read_nv12(d->avc, d->avc->cur_surf, y, ys, uv, cs, w, h);
        st = noErr;
    }
    CVPixelBufferUnlockBaseAddress(pb, 0);
    if (!st) CVBufferSetAttachments(pb, d->color, kCVAttachmentMode_ShouldPropagate);
    return st;
}

static OSStatus decode(VTVideoDecoderRef object, VTVideoDecoderFrame frame, CMSampleBufferRef sample,
                       VTDecodeFrameFlags flags, VTDecodeInfoFlags *info)
{
    Decoder *d = state((CMBaseObjectRef)object);
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
    size_t size = block ? CMBlockBufferGetDataLength(block) : 0, contiguous = 0;
    char *data = NULL;
    void *copy = NULL;
    OSStatus st = kVTVideoDecoderBadDataErr;
    CVPixelBufferRef pb = NULL;
    VTDecodeInfoFlags result = 0;
    pthread_mutex_lock(&d->lock);
    VTVideoDecoderSession session = d->session;
    if (d->started && size) {
        st = CMBlockBufferGetDataPointer(block, 0, &contiguous, NULL, &data);
        if (st || contiguous < size) {
            copy = malloc(size); data = copy;
            st = copy ? CMBlockBufferCopyDataBytes(block, 0, size, copy) : kVTAllocationFailedErr;
        }
        if (!st) {
            int shown = d->av1 ? av1dec_tu(d->av1, (uint8_t *)data, size) : decodeAVC(d->avc, d->lengthSize, (uint8_t *)data, size);
            if (shown < 0) st = kVTVideoDecoderBadDataErr;
            else if (d->av1 && d->av1->skipped) st = kVTVideoDecoderReferenceMissingErr;
            else if (shown && !(flags & kVTDecodeFrame_DoNotOutputFrame)) st = copyPicture(d, &pb);
            else result = kVTDecodeInfo_FrameDropped;
            if (shown > 0) {
                if (d->av1) av1dec_release(d->av1, d->av1->cur_surf);
                else h264dec_release(d->avc, d->avc->cur_surf);
            }
        }
    }
    free(copy);
    pthread_mutex_unlock(&d->lock);
    if (info) *info = result;
    if (session) {
        OSStatus emit = VTDecoderSessionEmitDecodedFrame(session, frame, st, result, st ? NULL : pb);
        if (!st) st = emit;
    }
    if (pb) CVPixelBufferRelease(pb);
    return st;
}

static OSStatus supported(VTVideoDecoderRef object, CFDictionaryRef *out)
{
    NSDictionary *ro = @{(id)kVTPropertyReadWriteStatusKey:(id)kVTPropertyReadWriteStatus_ReadOnly};
    *out = (CFDictionaryRef)CFBridgingRetain(@{(id)kVTDecompressionPropertyKey_UsingGPURegistryID:ro,
        (id)kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder:ro});
    return noErr;
}

static const CMBaseClass base = {.version=1, .derivedStorageSize=sizeof(Decoder *), .invalidate=invalidate, .finalize=finalize, .copyProperty=property};
static const VTVideoDecoderClass codecClass = {.version=1, .startSession=start, .decodeFrame=decode,
    .copySupportedPropertyDictionary=(VTVideoDecoderFunction_TBD)supported};
static const VTVideoDecoderVTable vtable = {.base={NULL, &base}, .videoDecoderClass=&codecClass};

static OSStatus create(FourCharCode codec, CFAllocatorRef alloc, VTVideoDecoderRef *out)
{
    if (codec != kCMVideoCodecType_H264 && codec != kCMVideoCodecType_AV1) return kVTCouldNotFindVideoDecoderErr;
    CMBaseObjectRef object;
    OSStatus st = CMDerivedObjectCreate(alloc, &vtable.base, VTVideoDecoderGetClassID(), &object);
    if (st) return st;
    Decoder *d = calloc(1, sizeof(*d));
    if (!d || pthread_mutex_init(&d->lock, NULL)) { free(d); CFRelease(object); return kVTAllocationFailedErr; }
    d->codec = codec;
    *(Decoder **)CMBaseObjectGetDerivedStorage(object) = d;
    *out = (VTVideoDecoderRef)object;
    return noErr;
}

// Called at the driver's normal decoder-registration entry point, or explicitly by a VT client.
__attribute__((visibility("default"))) OSStatus NVMTLRegisterGA104Decoders(void)
{
    typedef OSStatus (*Register)(FourCharCode, CFDictionaryRef, VTVideoDecoderFunction_CreateInstance);
    Register reg = (Register)dlsym(RTLD_DEFAULT, "VTRegisterVideoDecoderWithInfo");
    CFStringRef const *metalID = dlsym(RTLD_DEFAULT, "kVTVideoDecoderInfo_DecoderMetalRegistryID");
    if (!reg || !metalID) return kVTCouldNotFindVideoDecoderErr;
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static unsigned registered;
    pthread_mutex_lock(&lock);
    OSStatus st = noErr;
    if (registered != 3) {
        Rm rm = {0};
        uint64_t idNum = rm_open(&rm) ? 0 : registryForRM(&rm);
        rm_close(&rm);
        const FourCharCode codecs[] = {kCMVideoCodecType_H264, kCMVideoCodecType_AV1};
        if (!idNum) st = kVTCouldNotFindVideoDecoderErr;
        for (int i = 0; i < 2 && !st; i++) {
            if (registered & (1u << i)) continue;
            NSDictionary *desc = @{@"CMClassImplementationID": i ? @"org.siliconwing.nvdec.av1" : @"org.siliconwing.nvdec.h264",
                @"CMClassImplementationName": i ? @"RTX 3070 NVDEC AV1" : @"RTX 3070 NVDEC H.264",
                @"VTRating":@1100, @"VTIsHardwareAccelerated":@YES, (__bridge id)*metalID:@(idNum)};
            st = reg(codecs[i], (__bridge CFDictionaryRef)desc, create);
            if (!st) registered |= 1u << i;
        }
    }
    pthread_mutex_unlock(&lock);
    return st;
}
