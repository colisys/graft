#include "gbm.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

struct gbm_device {
    int fd;
};

struct gbm_bo {
    struct gbm_device *dev;
    uint32_t width;
    uint32_t height;
    uint32_t format;
    uint32_t stride;
    size_t size;
    void *map;
    int fd;
};

static size_t bytes_per_pixel(uint32_t format)
{
    switch (format) {
    case GBM_FORMAT_RGB565:
        return 2;
    case GBM_FORMAT_R8:
        return 1;
    default:
        return 4;
    }
}

struct gbm_device *gbm_create_device(int fd)
{
    struct gbm_device *dev;

    if (fd < 0) {
        errno = EBADF;
        return NULL;
    }

    dev = calloc(1, sizeof(*dev));
    if (!dev) {
        return NULL;
    }
    dev->fd = fd;
    return dev;
}

void gbm_device_destroy(struct gbm_device *gbm)
{
    free(gbm);
}

int gbm_device_get_fd(struct gbm_device *gbm)
{
    return gbm ? gbm->fd : -1;
}

int gbm_device_is_format_supported(struct gbm_device *gbm,
                                   uint32_t format, uint32_t usage)
{
    (void)gbm;
    (void)usage;
    switch (format) {
    case GBM_FORMAT_XRGB8888:
    case GBM_FORMAT_ARGB8888:
    case GBM_FORMAT_XBGR8888:
    case GBM_FORMAT_ABGR8888:
    case GBM_FORMAT_RGBA8888:
    case GBM_FORMAT_BGRA8888:
    case GBM_FORMAT_RGB565:
    case GBM_FORMAT_R8:
        return 1;
    default:
        return 0;
    }
}

struct gbm_bo *gbm_bo_create(struct gbm_device *gbm,
                             uint32_t width, uint32_t height,
                             uint32_t format, uint32_t flags)
{
    struct gbm_bo *bo;
    char path[] = "/tmp/graft-gbm-XXXXXX";
    size_t bpp = bytes_per_pixel(format);
    size_t stride = (size_t)width * bpp;
    size_t size = stride * height;
    int fd;

    if (!gbm || stride > UINT32_MAX) {
        errno = EINVAL;
        return NULL;
    }
    if (size == 0) {
        size = 4096;
    }

    fd = mkstemp(path);
    if (fd < 0) {
        return NULL;
    }
    unlink(path);

    if (ftruncate(fd, (off_t)size) < 0) {
        close(fd);
        return NULL;
    }

    bo = calloc(1, sizeof(*bo));
    if (!bo) {
        close(fd);
        return NULL;
    }
    bo->map = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (bo->map == MAP_FAILED) {
        free(bo);
        close(fd);
        return NULL;
    }
    memset(bo->map, 0, size);

    bo->dev = gbm;
    bo->width = width;
    bo->height = height;
    bo->format = format;
    bo->stride = (uint32_t)stride;
    bo->size = size;
    bo->fd = fd;
    (void)flags;
    return bo;
}

struct gbm_bo *gbm_bo_create_with_modifiers(struct gbm_device *gbm,
                                            uint32_t width, uint32_t height,
                                            uint32_t format,
                                            const uint64_t *modifiers,
                                            const unsigned int count)
{
    (void)modifiers;
    (void)count;
    return gbm_bo_create(gbm, width, height, format, GBM_BO_USE_LINEAR);
}

void gbm_bo_destroy(struct gbm_bo *bo)
{
    if (!bo) {
        return;
    }
    if (bo->map && bo->map != MAP_FAILED) {
        munmap(bo->map, bo->size);
    }
    if (bo->fd >= 0) {
        close(bo->fd);
    }
    free(bo);
}

uint32_t gbm_bo_get_width(struct gbm_bo *bo)
{
    return bo ? bo->width : 0;
}

uint32_t gbm_bo_get_height(struct gbm_bo *bo)
{
    return bo ? bo->height : 0;
}

uint32_t gbm_bo_get_stride(struct gbm_bo *bo)
{
    return bo ? bo->stride : 0;
}

uint32_t gbm_bo_get_format(struct gbm_bo *bo)
{
    return bo ? bo->format : 0;
}

uint64_t gbm_bo_get_modifier(struct gbm_bo *bo)
{
    (void)bo;
    return 0;
}

int gbm_bo_get_plane_count(struct gbm_bo *bo)
{
    return bo ? 1 : 0;
}

uint32_t gbm_bo_get_offset(struct gbm_bo *bo, int plane)
{
    (void)bo;
    if (plane != 0) {
        errno = EINVAL;
        return 0;
    }
    return 0;
}

uint32_t gbm_bo_get_stride_for_plane(struct gbm_bo *bo, int plane)
{
    if (!bo || plane != 0) {
        errno = EINVAL;
        return 0;
    }
    return bo->stride;
}

union gbm_bo_handle gbm_bo_get_handle(struct gbm_bo *bo)
{
    union gbm_bo_handle handle = { 0 };

    if (bo) {
        handle.u64 = (uint64_t)(uintptr_t)bo;
    }
    return handle;
}

union gbm_bo_handle gbm_bo_get_handle_for_plane(struct gbm_bo *bo, int plane)
{
    union gbm_bo_handle handle = { 0 };

    if (bo && plane == 0) {
        handle.u64 = (uint64_t)(uintptr_t)bo;
    }
    return handle;
}

int gbm_bo_get_fd(struct gbm_bo *bo)
{
    if (!bo || bo->fd < 0) {
        errno = EINVAL;
        return -1;
    }
    return dup(bo->fd);
}

int gbm_bo_get_fd_for_plane(struct gbm_bo *bo, int plane)
{
    if (plane != 0) {
        errno = EINVAL;
        return -1;
    }
    return gbm_bo_get_fd(bo);
}

void *gbm_bo_map(struct gbm_bo *bo,
                 uint32_t x, uint32_t y, uint32_t width, uint32_t height,
                 uint32_t flags, uint32_t *stride, void **map_data)
{
    size_t offset;

    (void)width;
    (void)height;
    (void)flags;

    if (!bo || !bo->map || bo->map == MAP_FAILED) {
        return NULL;
    }
    if (x >= bo->width || y >= bo->height) {
        errno = EINVAL;
        return NULL;
    }

    offset = (size_t)y * bo->stride + (size_t)x * bytes_per_pixel(bo->format);
    if (offset >= bo->size) {
        errno = EINVAL;
        return NULL;
    }
    if (stride) {
        *stride = bo->stride;
    }
    if (map_data) {
        *map_data = NULL;
    }
    return (char *)bo->map + offset;
}

int gbm_bo_unmap(struct gbm_bo *bo, void *map_data)
{
    (void)bo;
    (void)map_data;
    return 0;
}

const char *gbm_format_get_name(uint32_t gbm_format)
{
    switch (gbm_format) {
    case GBM_FORMAT_XRGB8888:
        return "XRGB8888";
    case GBM_FORMAT_ARGB8888:
        return "ARGB8888";
    case GBM_FORMAT_XBGR8888:
        return "XBGR8888";
    case GBM_FORMAT_ABGR8888:
        return "ABGR8888";
    case GBM_FORMAT_RGBA8888:
        return "RGBA8888";
    case GBM_FORMAT_BGRA8888:
        return "BGRA8888";
    case GBM_FORMAT_RGB565:
        return "RGB565";
    case GBM_FORMAT_R8:
        return "R8";
    default:
        return "UNKNOWN";
    }
}
