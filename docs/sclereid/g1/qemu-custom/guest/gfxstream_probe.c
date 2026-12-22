#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include "gfxstream/virtio-gpu-gfxstream-renderer.h"
#include "gfxstream/virtio-gpu-gfxstream-renderer-unstable.h"

static void fence_cb(void *ud, struct stream_renderer_fence *f) { (void)ud; (void)f; }
static void debug_cb(void *ud, struct stream_renderer_debug *d) { (void)ud; if (d && d->message && strstr(d->message, "Gfxstream")) fprintf(stderr, "GFX:%s\n", d->message); }
static int gfx_mode;

int main(int argc, char **argv) {
    setbuf(stdout, NULL); setbuf(stderr, NULL); (void)argc; (void)argv;
    printf("GFXSTREAM_SYMBOLS_OK\n");
    for (uint32_t s = 0; s < 6; s++) {
        uint32_t ver = 999, size = 0;
        stream_renderer_get_cap_set(s, &ver, &size);
        printf("CAPSET %u ver=%u size=%u\n", s, ver, size);
    }
    struct stream_renderer_param params[6];
    int n = 0;
    int flags = STREAM_RENDERER_FLAGS_USE_VK_BIT; if (argc > 1) flags = atoi(argv[1]);
    params[n++] = (struct stream_renderer_param){STREAM_RENDERER_PARAM_USER_DATA, 0x1234};
    params[n++] = (struct stream_renderer_param){STREAM_RENDERER_PARAM_RENDERER_FLAGS, (uint64_t)flags};
    params[n++] = (struct stream_renderer_param){STREAM_RENDERER_PARAM_FENCE_CALLBACK, (uint64_t)(uintptr_t)fence_cb};
    params[n++] = (struct stream_renderer_param){STREAM_RENDERER_PARAM_DEBUG_CALLBACK, (uint64_t)(uintptr_t)debug_cb};
    params[n++] = (struct stream_renderer_param){STREAM_RENDERER_PARAM_WIN0_WIDTH, 320};
    params[n++] = (struct stream_renderer_param){STREAM_RENDERER_PARAM_WIN0_HEIGHT, 240};
    int r = stream_renderer_init(params, n);
    printf("GFXSTREAM_INIT_RC=%d\n", r);
    if (r == 0) {
        struct GfxstreamMetrics m = {0};
        int mr = stream_renderer_get_metrics(&m);
        printf("GFXSTREAM_METRICS_RC=%d threads=%u\n", mr, m.render_thread_count);
        stream_renderer_teardown();
    }
    return r == 0 ? 0 : 2;
}
