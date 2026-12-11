#define _GNU_SOURCE
#include "publish.inc"
#include "scene.h"
#include <arpa/inet.h>
#define VERSION "#version 300 es\nprecision highp float;\n"
#include <GLES3/gl3.h>
static GLuint shader(GLenum kind, const char *src) {
  GLuint s = glCreateShader(kind);
  glShaderSource(s, 1, &src, 0);
  glCompileShader(s);
  GLint ok;
  glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
  assert(ok);
  return s;
}
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <assert.h>
#include <fcntl.h>
#include <gbm.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <xf86drmMode.h>
int main(int argc, char **argv) {
  setbuf(stdout, NULL);
  int fd = open("/dev/dri/card0", O_RDWR);
  assert(fd >= 0);
  drmModeRes *r = drmModeGetResources(fd);
  assert(r && r->count_crtcs);
  drmModeConnector *c = NULL;
  for (int i = 0; i < r->count_connectors; i++) {
    c = drmModeGetConnector(fd, r->connectors[i]);
    if (c && c->connection == DRM_MODE_CONNECTED && c->count_modes)
      break;
    drmModeFreeConnector(c);
    c = NULL;
  }
  assert(c);
  drmModeModeInfo m = c->modes[0];
  struct gbm_device *g = gbm_create_device(fd);
  assert(g);
  struct gbm_surface *s =
      gbm_surface_create(g, m.hdisplay, m.vdisplay, GBM_FORMAT_XRGB8888,
                         GBM_BO_USE_SCANOUT | GBM_BO_USE_RENDERING);
  assert(s);
  EGLDisplay d = eglGetPlatformDisplay(EGL_PLATFORM_GBM_KHR, g, NULL);
  assert(eglInitialize(d, NULL, NULL));
  EGLint a[] = {EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_RENDERABLE_TYPE,
                EGL_OPENGL_ES3_BIT, EGL_NONE},
         n, v, ctx[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
  EGLConfig cfg[128];
  assert(eglChooseConfig(d, a, cfg, 128, &n));
  int i;
  for (i = 0; i < n; i++) {
    eglGetConfigAttrib(d, cfg[i], EGL_NATIVE_VISUAL_ID, &v);
    if (v == GBM_FORMAT_XRGB8888)
      break;
  }
  assert(i < n);
  EGLContext e = eglCreateContext(d, cfg[i], EGL_NO_CONTEXT, ctx);
  EGLSurface win =
      eglCreateWindowSurface(d, cfg[i], (EGLNativeWindowType)s, NULL);
  assert(eglMakeCurrent(d, win, win, e));
  const char *renderer = (const char *)glGetString(GL_RENDERER);
  printf("PROBE renderer=%s\n", renderer);
  assert(strstr(renderer, "virgl") && strstr(renderer, "Intel"));
#include "setup.inc"
  const int w = 256, kms = !strcmp(argv[1], "kms");
  for (int j = 0; j < 2; j++) {
    glBindRenderbuffer(GL_RENDERBUFFER, rb[j]);
    glRenderbufferStorage(GL_RENDERBUFFER, j ? GL_DEPTH_COMPONENT32F : GL_RGBA8,
                          w, w);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER,
                              j ? GL_DEPTH_ATTACHMENT : GL_COLOR_ATTACHMENT0,
                              GL_RENDERBUFFER, rb[j]);
  }
  assert(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
  glViewport(0, 0, w, w);
  struct sockaddr_in addr = {.sin_family = AF_INET,
                             .sin_port = htons(atoi(getenv("FRAME_PORT"))),
                             .sin_addr.s_addr = htonl(0x0a000202)};
  int sock = socket(AF_INET, SOCK_STREAM, 0);
  assert(!connect(sock, (void *)&addr, sizeof(addr)));
  if (kms) {
    unsigned char ready;
    assert(recv(sock, &ready, 1, 0) == 1 && ready == 0);
  }
  unsigned char pixels[w * w * 4];
  uint32_t prevfb = 0;
  struct gbm_bo *prev = NULL;
  for (unsigned char seq = 1; seq <= 16; seq++) {
    double start = clockms();
    glBindFramebuffer(GL_FRAMEBUFFER, f);
    glClearColor(0, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    glDrawArrays(GL_TRIANGLES, 0, count);
    glEnable(GL_SCISSOR_TEST);
    for (int bit = 0; bit < 8; bit++) {
      float val = (seq >> bit) & 1;
      glScissor(0, 16 + 4 * bit, 8, 4);
      glClearColor(val, val, val, 1);
      glClear(GL_COLOR_BUFFER_BIT);
    }
    glDisable(GL_SCISSOR_TEST);
    if (kms) {
      int x = (m.hdisplay - w) / 2, y = (m.vdisplay - w) / 2;
      glBindFramebuffer(GL_DRAW_FRAMEBUFFER, 0);
      glClearColor(0, 0, 0, 1);
      glClear(GL_COLOR_BUFFER_BIT);
      glBlitFramebuffer(0, 0, w, w, x, y, x + w, y + w, GL_COLOR_BUFFER_BIT,
                        GL_NEAREST);
      glFinish();
      assert(!glGetError() && eglSwapBuffers(d, win));
      struct gbm_bo *bo = gbm_surface_lock_front_buffer(s);
      uint32_t fb;
      assert(bo && !drmModeAddFB(fd, m.hdisplay, m.vdisplay, 24, 32,
                                 gbm_bo_get_stride(bo),
                                 gbm_bo_get_handle(bo).u32, &fb));
      assert(
          !drmModeSetCrtc(fd, r->crtcs[0], fb, 0, 0, &c->connector_id, 1, &m));
      if (prev) {
        assert(!drmModeRmFB(fd, prevfb));
        gbm_surface_release_buffer(s, prev);
      }
      prevfb = fb;
      prev = bo;
    } else {
      glReadPixels(0, 0, w, w, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
      glFinish();
      assert(!glGetError());
      publish(sock, pixels, sizeof pixels, 0);
    }
    unsigned char ack;
    assert(recv(sock, &ack, 1, 0) == 1 && ack == seq);
    printf("arm=%s seq=%u viewport=256 scanout=%ux%u render_to_ack_ms=%.3f\n",
           argv[1], seq, m.hdisplay, m.vdisplay, clockms() - start);
  }
}
