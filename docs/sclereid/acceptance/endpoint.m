#define main unusedMain
#include "../scene/window.m"
#undef main
#import <IOSurface/IOSurface.h>
#include <arpa/inet.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#define CAP (1u << 20)
static const unsigned char *slot;
static unsigned counter;
static ssize_t consume(int sock, void *dest, size_t n, int flags) {
  unsigned char b;
  if (!slot) {
    assert(recv(sock, &b, 1, flags) == 1 && b == 0);
    int f = open(getenv("REGION"), O_RDONLY | O_NOFOLLOW);
    struct stat st;
    assert(f >= 0 && !fstat(f, &st) && S_ISREG(st.st_mode) &&
           st.st_size == (32 << 20));
    const unsigned char *base =
        mmap(NULL, st.st_size, PROT_READ, MAP_SHARED, f, 0);
    assert(base != MAP_FAILED);
    close(f);
    for (size_t off = 0; off + CAP + 4096 <= st.st_size; off += 4096) {
      size_t i = 0;
      while (i < CAP + 4096 &&
             base[off + i] == ((i * 13 + i / 4096 + 79) & 255))
        i++;
      if (i == CAP + 4096) {
        assert(!slot);
        slot = base + off;
      }
    }
    assert(slot);
    printf("calibrated offset=%td bytes=%u PROT_READ MAP_SHARED\n", slot - base,
           CAP + 4096);
    assert(send(sock, &b, 1, 0) == 1);
  }
  assert(recv(sock, &b, 1, flags) == 1 && b == counter % 158 + 1);
  counter++;
  __atomic_thread_fence(__ATOMIC_SEQ_CST);
  assert(*(const volatile uint32_t *)slot == counter);
  assert(n == (counter <= 158 ? 262144 : CAP));
  memcpy(dest, slot + 4096, n);
  return n;
}
#include <glib-object.h>
#include <poll.h>
#include <stdio.h>
#include <unistd.h>
typedef struct {
  int fd;
  unsigned width, height, stride, format;
  int y0top;
} Scan;
extern void *spice_session_new(void);
extern int spice_session_connect(void *), spice_channel_connect(void *);
extern const Scan *spice_display_channel_get_gl_scanout(void *);
extern void spice_display_channel_gl_draw_done(void *);
static IOSurfaceRef surface;
static void scan(void *ch, GParamSpec *p, void *u) {
  const Scan *s = spice_display_channel_get_gl_scanout(ch);
  if (surface) {
    CFRelease(surface);
    surface = NULL;
  }
  if (!s)
    return;
  struct pollfd f = {s->fd, POLLIN, 0};
  IOSurfaceID id;
  if (poll(&f, 1, 0) != 1 || f.revents != POLLIN ||
      read(f.fd, &id, sizeof(id)) != sizeof(id))
    return;
  surface = IOSurfaceLookup(id);
  printf("VIEW offered=%ux%u lookup=%d\n", s->width, s->height,
         surface != NULL);
}

static int sock, seq = 1;
enum { W = 256, N = W * W * 4 };
static unsigned char rgba[N], capture[N];
static NSWindow *win;
static SceneView *view;
static CGColorSpaceRef cs;
static CGContextRef ctx;
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLBuffer> buf;
static int marker(unsigned char *p) {
  int tag = 0;
  for (int i = 0; i < 8; i++)
    tag |= (p[4 * ((18 + i * 4) * W + 4)] > 128) << i;
  return tag;
}
static void show(void) {
  assert(marker(rgba) == seq);
  long lit = 0, sum = 0;
  for (int i = 0; i < W * W; i++) {
    if (i % W < 8)
      continue;
    lit += rgba[i * 4] > 0;
    sum += rgba[i * 4];
  }
  assert(lit == 36064 && labs(sum - 5877669) < 10);
  CFDataRef data = CFDataCreate(NULL, rgba, N);
  CGDataProviderRef pr = CGDataProviderCreateWithCFData(data);
  CGImageRef im =
      CGImageCreate(W, W, 8, 32, W * 4, cs,
                    kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big,
                    pr, NULL, false, kCGRenderingIntentDefault);
  view.frameImage = im;
  [view setNeedsDisplay:YES];
  [view displayIfNeeded];
  [CATransaction flush];
  int tries = 0;
  double t = clockms();
  do {
    pump();
    tries++;
    CGImageRef shot = CGWindowListCreateImage(
        CGRectNull, kCGWindowListOptionIncludingWindow,
        (CGWindowID)win.windowNumber,
        kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution);
    assert(shot && CGImageGetWidth(shot) == W && CGImageGetHeight(shot) == W);
    CGContextDrawImage(ctx, CGRectMake(0, 0, W, W), shot);
    CGImageRelease(shot);
    assert(clockms() - t < 3000);
  } while (marker(capture) != seq);
  uint64_t inputHash = 14695981039346656037ULL, windowHash = inputHash;
  for (int i = 0; i < N; i++) {
    inputHash = (inputHash ^ rgba[i]) * 1099511628211ULL;
    windowHash = (windowHash ^ capture[i]) * 1099511628211ULL;
  }
  printf("digest seq=%d rgba=%016llx capture=%016llx\n", seq, inputHash,
         windowHash);
  long err = 0;
  for (int i = 0; i < N; i++)
    err += abs(rgba[i] - capture[i]);
  printf("captured seq=%d lit=%ld red_sum=%ld tries=%d absolute_error=%ld\n",
         seq, lit, sum, tries, err);
  assert(err < N * 2);
  view.frameImage = NULL;
  CGImageRelease(im);
  CGDataProviderRelease(pr);
  CFRelease(data);
}
static void draw(void *ch, unsigned x, unsigned y, unsigned w, unsigned h,
                 void *u) {
  @autoreleasepool {
    int accepted = 0;
    if (surface && seq <= 16) {
      NSUInteger sw = IOSurfaceGetWidth(surface),
                 sh = IOSurfaceGetHeight(surface);
      if (sw >= W && sh >= W) {
        MTLTextureDescriptor *desc = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                         width:sw
                                        height:sh
                                     mipmapped:NO];
        desc.storageMode = MTLStorageModeManaged;
        id<MTLTexture> tex = [dev newTextureWithDescriptor:desc
                                                 iosurface:surface
                                                     plane:0];
        assert(tex);
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
        [bl copyFromTexture:tex
                         sourceSlice:0
                         sourceLevel:0
                        sourceOrigin:MTLOriginMake((sw - W) / 2, (sh - W) / 2,
                                                   0)
                          sourceSize:MTLSizeMake(W, W, 1)
                            toBuffer:buf
                   destinationOffset:0
              destinationBytesPerRow:W * 4
            destinationBytesPerImage:N];
        [bl endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        assert(cb.status == MTLCommandBufferStatusCompleted);
        unsigned char *p = buf.contents;
        printf("Metal draw center=%u,%u,%u\n", p[4 * (128 * W + 128)],
               p[4 * (128 * W + 128) + 1], p[4 * (128 * W + 128) + 2]);
        for (int flip = 1; flip <= 1; flip++) {
          for (int j = 0; j < W * W; j++) {
            int k = flip ? ((W - 1 - j / W) * W + j % W) : j;
            rgba[4 * j] = p[4 * k + 2];
            rgba[4 * j + 1] = p[4 * k + 1];
            rgba[4 * j + 2] = p[4 * k];
            rgba[4 * j + 3] = 255;
          }
          if (marker(rgba) == seq && rgba[4 * (128 * W + 128)] > 60) {
            printf("Metal completed crop=%lux%lu flip=%d\n", sw, sh, flip);
            show();
            accepted = 1;
            break;
          }
        }
      }
    }
    static int ready;
    spice_display_channel_gl_draw_done(ch);
    if (surface && !ready) {
      unsigned char zero = 0;
      assert(send(sock, &zero, 1, 0) == 1);
      ready = 1;
    }
    if (accepted) {
      unsigned char tag = seq++;
      assert(send(sock, &tag, 1, 0) == 1);
    }
  }
}
static void channel(void *session, GObject *ch, void *u) {
  int type;
  g_object_get(ch, "channel-type", &type, NULL);
  printf("VIEW channel=%d\n", type);
  if (type == 2) {
    g_signal_connect(ch, "notify::gl-scanout", G_CALLBACK(scan), NULL);
    g_signal_connect(ch, "gl-draw", G_CALLBACK(draw), NULL);
    spice_channel_connect(ch);
  }
}
int main(void) {
  @autoreleasepool {
    setbuf(stdout, NULL);
    int kms = !strcmp(getenv("ARM"), "kms");
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, W, W)
                                      styleMask:NSWindowStyleMaskBorderless
                                        backing:NSBackingStoreBuffered
                                          defer:NO];
    win.releasedWhenClosed = NO;
    win.hasShadow = NO;
    win.level = NSFloatingWindowLevel;
    view = [[SceneView alloc] initWithFrame:NSMakeRect(0, 0, W, W)];
    view.wantsLayer = YES;
    win.contentView = view;
    [win center];
    [win orderFrontRegardless];
    pump();
    cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    ctx = CGBitmapContextCreate(capture, W, W, 8, W * 4, cs,
                                kCGImageAlphaPremultipliedLast |
                                    kCGBitmapByteOrder32Big);
    assert(ctx);
    printf("window=%ld scale=%.1f\n", (long)win.windowNumber,
           win.backingScaleFactor);
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {.sin_family = AF_INET,
                            .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    assert(!bind(s, (void *)&a, sizeof(a)) && !listen(s, 1));
    socklen_t len = sizeof(a);
    assert(!getsockname(s, (void *)&a, &len));
    printf("PORT=%d\n", ntohs(a.sin_port));
    sock = accept(s, NULL, NULL);
    assert(sock >= 0);
    close(s);
    if (kms) {
      dev = MTLCreateSystemDefaultDevice();
      queue = [dev newCommandQueue];
      buf = [dev newBufferWithLength:N options:MTLResourceStorageModeShared];
      printf("Metal=%s\n", dev.name.UTF8String);
      void *session = spice_session_new();
      g_object_set(session, "unix-path", "guest.sock", NULL);
      g_signal_connect(session, "channel-new", G_CALLBACK(channel), NULL);
      assert(spice_session_connect(session));
      double start = clockms();
      while (seq <= 16) {
        g_main_context_iteration(NULL, FALSE);
        pump();
        assert(clockms() - start < 60000);
      }
    } else
      for (; seq <= 16; seq++) {
        @autoreleasepool {
          consume(sock, rgba, N, 0);
          show();
          unsigned char tag = seq;
          assert(send(sock, &tag, 1, 0) == 1);
        }
      }
    [win close];
    close(sock);
  }
}
