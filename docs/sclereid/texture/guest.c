#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <assert.h>
#include <fcntl.h>
#include <gbm.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <xf86drmMode.h>
int main(void) {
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
                EGL_OPENGL_ES2_BIT, EGL_NONE},
         n, v, ctx[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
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
  glClearColor(17 / 255.f, 83 / 255.f, 191 / 255.f, 1);
  glClear(GL_COLOR_BUFFER_BIT);
  glFinish();
  assert(!glGetError() && eglSwapBuffers(d, win));
  struct gbm_bo *b = gbm_surface_lock_front_buffer(s);
  assert(b);
  int prime = gbm_bo_get_fd(b);
  printf("PROBE guest PRIME fd available=%d\n", prime >= 0);
  if (prime >= 0)
    close(prime);
  uint32_t fb;
  int rc = drmModeAddFB(fd, m.hdisplay, m.vdisplay, 24, 32,
                        gbm_bo_get_stride(b), gbm_bo_get_handle(b).u32, &fb);
  printf("PROBE AddFB=%d\n", rc);
  assert(!rc);
  rc = drmModeSetCrtc(fd, r->crtcs[0], fb, 0, 0, &c->connector_id, 1, &m);
  printf("PROBE SetCrtc=%d size=%ux%u marker=17,83,191\n", rc, m.hdisplay,
         m.vdisplay);
  assert(!rc);
  sleep(4);
  return 0;
}
