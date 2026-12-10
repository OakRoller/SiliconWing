/* SPDX-License-Identifier: MIT */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "nvidia/video/nvdec_drv.h"

/* Offsets in nvdec_av1_pic_s are relative to the filter allocation, in 256-byte
 * units. Temporal MV and segment maps instead belong to each reference slot. */
struct nvdec_av1_workspace {
    uint32_t filter_bytes;
    uint32_t temporal_mv_bytes;
    uint32_t segment_bytes;
};

static inline bool
nvdec_av1_plan_workspace(uint32_t width, uint32_t height,
                         nvdec_av1_pic_s *pic, struct nvdec_av1_workspace *work)
{
    if (!pic || !work || !width || !height || width > 8192 || height > 8192)
        return false;

    uint32_t end = 0;
    pic->Av1FltTopOffset = end >> 8;
    end += AV1_DBLK_TOP_BUF_SIZE(width);
    pic->Av1FltVertOffset = end >> 8;
    end += AV1_DBLK_LEFT_BUF_SIZE(height);
    pic->Av1CdefVertOffset = end >> 8;
    end += AV1_CDEF_LEFT_BUF_SIZE(height);
    pic->Av1LrVertOffset = end >> 8;
    end += AV1_LR_LEFT_BUF_SIZE(height);
    pic->Av1HusVertOffset = end >> 8;
    end += AV1_HUS_LEFT_BUF_SIZE(height);
    pic->Av1FgsVertOffset = end >> 8;
    end += AV1_FGS_LEFT_BUF_SIZE(height);

    work->filter_bytes = end;
    work->temporal_mv_bytes = AV1_TEMPORAL_MV_BUF_SIZE(width, height);
    work->segment_bytes = AV1_SEGMENT_ID_BUF_SIZE(width, height);
    return true;
}

/* Store tile dimensions in the firmware format. mi is the AV1 unit of four
 * luma samples. Edge tiles may end in the middle of a superblock. The tile
 * payload span stays relative to its OBU until the picture is assembled. */
struct nvdec_av1_tile {
    AV1TileInfo geometry;
    uint32_t byte_offset;
    uint32_t byte_size;
};

static inline bool
nvdec_av1_prepare_tile(bool sb128, uint32_t width_mi, uint32_t height_mi,
                       uint32_t obu_bytes, uint32_t offset, uint32_t size,
                       struct nvdec_av1_tile *tile)
{
    if (!tile || !width_mi || !height_mi || !size || offset > obu_bytes ||
        size > obu_bytes - offset)
        return false;
    uint32_t sb_mi = sb128 ? 32 : 16;
    uint32_t w = 1 + (width_mi - 1) / sb_mi;
    uint32_t h = 1 + (height_mi - 1) / sb_mi;
    if (w > UINT8_MAX || h > UINT8_MAX)
        return false;
    *tile = (struct nvdec_av1_tile) {
        .geometry = { .width_in_sb = (uint8_t)w, .height_in_sb = (uint8_t)h },
        .byte_offset = offset, .byte_size = size,
    };
    return true;
}
