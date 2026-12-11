// Public spice-client-glib API subset; SpiceGlScanout layout from
// channel-display.h.
#include <IOSurface/IOSurface.h>
#include <OpenGL/CGLIOSurface.h>
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl.h>
#include <OpenGL/glext.h>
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
static void draw(void *ch, unsigned x, unsigned y, unsigned w, unsigned h,
                 void *u) {
  if (surface) {
    GLuint t, f;
    glGenTextures(1, &t);
    glBindTexture(GL_TEXTURE_RECTANGLE_ARB, t);
    CGLError rc =
        CGLTexImageIOSurface2D(CGLGetCurrentContext(), GL_TEXTURE_RECTANGLE_ARB,
                               GL_RGBA8, (GLsizei)IOSurfaceGetWidth(surface),
                               (GLsizei)IOSurfaceGetHeight(surface), GL_BGRA,
                               GL_UNSIGNED_INT_8_8_8_8_REV, surface, 0);
    glGenFramebuffersEXT(1, &f);
    glBindFramebufferEXT(GL_FRAMEBUFFER_EXT, f);
    glFramebufferTexture2DEXT(GL_FRAMEBUFFER_EXT, GL_COLOR_ATTACHMENT0_EXT,
                              GL_TEXTURE_RECTANGLE_ARB, t, 0);
    GLenum status = glCheckFramebufferStatusEXT(GL_FRAMEBUFFER_EXT);
    unsigned char rgb[4] = {0};
    if (!rc && status == GL_FRAMEBUFFER_COMPLETE_EXT)
      glReadPixels(8, 8, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, rgb);
    printf("VIEW CGLImport=%d FBO=%x validation_pixel=%u,%u,%u glError=%x\n",
           rc, status, rgb[0], rgb[1], rgb[2], glGetError());
    glFinish();
    glDeleteFramebuffersEXT(1, &f);
    glDeleteTextures(1, &t);
  }
  spice_display_channel_gl_draw_done(ch);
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
  setbuf(stdout, NULL);
  CGLPixelFormatAttribute a[] = {kCGLPFAAccelerated, 0};
  CGLPixelFormatObj pf;
  GLint n;
  CGLContextObj ctx;
  if (CGLChoosePixelFormat(a, &pf, &n) || !n || CGLCreateContext(pf, 0, &ctx) ||
      CGLSetCurrentContext(ctx))
    return 1;
  printf("VIEW renderer=%s\n", glGetString(GL_RENDERER));
  void *s = spice_session_new();
  g_object_set(s, "unix-path", "g.sock", NULL);
  g_signal_connect(s, "channel-new", G_CALLBACK(channel), NULL);
  printf("VIEW connect=%d\n", spice_session_connect(s));
  g_main_loop_run(g_main_loop_new(NULL, 0));
}
