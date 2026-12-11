#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <assert.h>
#include <fcntl.h>
#include <gbm.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
  (void)argv;
  struct gbm_device *gbm = NULL;
  if (argc > 1) {
    int fd = open("/dev/dri/renderD128", O_RDWR);
    if (fd < 0) {
      perror("open renderD128");
      return 2;
    }
    if (!(gbm = gbm_create_device(fd))) {
      puts("renderD128 opened; gbm_create_device returned NULL");
      return 2;
    }
  }
  EGLDisplay d =
      eglGetPlatformDisplay(gbm ? EGL_PLATFORM_GBM_KHR : EGL_PLATFORM_SURFACELESS_MESA, gbm, NULL);
  if (!eglInitialize(d, NULL, NULL)) {
    printf("eglInitialize: 0x%x\n", eglGetError());
    return 2;
  }
  EGLint attrs[] = {EGL_SURFACE_TYPE,
                    EGL_PBUFFER_BIT,
                    EGL_RENDERABLE_TYPE,
                    EGL_OPENGL_ES2_BIT,
                    EGL_RED_SIZE,
                    8,
                    EGL_GREEN_SIZE,
                    8,
                    EGL_BLUE_SIZE,
                    8,
                    EGL_ALPHA_SIZE,
                    8,
                    EGL_NONE};
  EGLConfig cfg;
  EGLint n;
  assert(eglChooseConfig(d, attrs, &cfg, 1, &n) && n);
  EGLint size[] = {EGL_WIDTH, 2, EGL_HEIGHT, 2, EGL_NONE},
         es[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
  EGLSurface s = eglCreatePbufferSurface(d, cfg, size);
  EGLContext c = eglCreateContext(d, cfg, EGL_NO_CONTEXT, es);
  assert(eglMakeCurrent(d, s, s, c));
  const char *r = (const char *)glGetString(GL_RENDERER);
  printf("EGL vendor=%s; GLES renderer=%s; version=%s\n", eglQueryString(d, EGL_VENDOR), r,
         glGetString(GL_VERSION));
  if (gbm && (!strstr(r, "virgl") || strstr(r, "llvmpipe") || strstr(r, "softpipe")))
    return 3;
  glDisable(GL_DITHER);
  glEnable(GL_SCISSOR_TEST);
  for (int i = 0; i < 4; i++) {
    glScissor(i % 2, i / 2, 1, 1);
    glClearColor(i == 0 || i == 3, i == 1 || i == 3, i == 2 || i == 3, 1);
    glClear(GL_COLOR_BUFFER_BIT);
  }
  unsigned char p[16];
  glReadPixels(0, 0, 2, 2, GL_RGBA, GL_UNSIGNED_BYTE, p);
  assert(glGetError() == GL_NO_ERROR);
  printf("GLES_RGBA=");
  for (int i = 0; i < 16; i++)
    printf("%02x", p[i]);
  puts("");
}
