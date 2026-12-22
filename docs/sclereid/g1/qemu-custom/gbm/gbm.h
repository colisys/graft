#ifndef GBM_H
#define GBM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct gbm_device;
struct gbm_bo;

#define GBM_BO_USE_SCANOUT      (1U << 0)
#define GBM_BO_USE_CURSOR_64X64 (1U << 1)
#define GBM_BO_USE_RENDERING    (1U << 2)
#define GBM_BO_USE_WRITE        (1U << 3)
#define GBM_BO_USE_LINEAR       (1U << 4)
#define GBM_BO_USE_TEXTURE      (1U << 5)
#define GBM_BO_USE_SW_READ_OFTEN  (1U << 6)
#define GBM_BO_USE_SW_READ_RARELY (1U << 7)
#define GBM_BO_USE_SW_WRITE_OFTEN (1U << 8)
#define GBM_BO_USE_SW_WRITE_RARELY (1U << 9)
#define GBM_BO_USE_PROTECTED    (1U << 10)

#define GBM_BO_TRANSFER_READ       (1U << 0)
#define GBM_BO_TRANSFER_WRITE      (1U << 1)
#define GBM_BO_TRANSFER_READ_WRITE (GBM_BO_TRANSFER_READ | GBM_BO_TRANSFER_WRITE)

#define GBM_FORMAT_XRGB8888 0x34325258
#define GBM_FORMAT_ARGB8888 0x34325241
#define GBM_FORMAT_XBGR8888 0x34324258
#define GBM_FORMAT_ABGR8888 0x34324241
#define GBM_FORMAT_RGBA8888 0x34325852
#define GBM_FORMAT_BGRA8888 0x34324152
#define GBM_FORMAT_RGB565   0x36314752
#define GBM_FORMAT_R8       0x20203852

union gbm_bo_handle {
    void *ptr;
    int32_t s32;
    uint32_t u32;
    int64_t s64;
    uint64_t u64;
};

struct gbm_device *gbm_create_device(int fd);
void gbm_device_destroy(struct gbm_device *gbm);
int gbm_device_get_fd(struct gbm_device *gbm);
int gbm_device_is_format_supported(struct gbm_device *gbm,
                                   uint32_t format, uint32_t usage);

struct gbm_bo *gbm_bo_create(struct gbm_device *gbm,
                             uint32_t width, uint32_t height,
                             uint32_t format, uint32_t flags);
struct gbm_bo *gbm_bo_create_with_modifiers(struct gbm_device *gbm,
                                            uint32_t width, uint32_t height,
                                            uint32_t format,
                                            const uint64_t *modifiers,
                                            const unsigned int count);
void gbm_bo_destroy(struct gbm_bo *bo);
uint32_t gbm_bo_get_width(struct gbm_bo *bo);
uint32_t gbm_bo_get_height(struct gbm_bo *bo);
uint32_t gbm_bo_get_stride(struct gbm_bo *bo);
uint32_t gbm_bo_get_format(struct gbm_bo *bo);
uint64_t gbm_bo_get_modifier(struct gbm_bo *bo);
int gbm_bo_get_plane_count(struct gbm_bo *bo);
uint32_t gbm_bo_get_offset(struct gbm_bo *bo, int plane);
uint32_t gbm_bo_get_stride_for_plane(struct gbm_bo *bo, int plane);
union gbm_bo_handle gbm_bo_get_handle(struct gbm_bo *bo);
union gbm_bo_handle gbm_bo_get_handle_for_plane(struct gbm_bo *bo, int plane);
int gbm_bo_get_fd(struct gbm_bo *bo);
int gbm_bo_get_fd_for_plane(struct gbm_bo *bo, int plane);

void *gbm_bo_map(struct gbm_bo *bo,
                 uint32_t x, uint32_t y, uint32_t width, uint32_t height,
                 uint32_t flags, uint32_t *stride, void **map_data);
int gbm_bo_unmap(struct gbm_bo *bo, void *map_data);

const char *gbm_format_get_name(uint32_t gbm_format);

#ifdef __cplusplus
}
#endif

#endif
