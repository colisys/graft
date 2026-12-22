#define _GNU_SOURCE
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <wayland-client.h>
#include <wayland-egl.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>

static const struct wl_interface shell_surface, shell_top, shell_positioner, shell_popup;
static const struct wl_message positioner_requests[] = {
    {"destroy", "", NULL}, {"set_size", "ii", NULL}, {"set_anchor_rect", "iiii", NULL},
    {"set_anchor", "u", NULL}, {"set_gravity", "u", NULL},
    {"set_constraint_adjustment", "u", NULL}, {"set_offset", "ii", NULL}
};
static const struct wl_message popup_requests[] = {
    {"destroy", "", NULL}, {"grab", "ou", (const struct wl_interface *[]){ &wl_seat_interface, NULL }}
};
static const struct wl_message popup_events[] = { {"configure", "iiii", NULL}, {"popup_done", "", NULL} };
static const struct wl_interface *positioner_types[] = { &shell_positioner };
static const struct wl_interface *surface_types[] = { &shell_surface, &wl_surface_interface };
static const struct wl_interface *top_types[] = { &shell_top };
static const struct wl_interface *popup_types[] = { &shell_popup, &shell_surface, &shell_positioner };
static const struct wl_message shell_requests[] = {
    {"destroy", "", NULL}, {"create_positioner", "n", positioner_types},
    {"get_xdg_surface", "no", surface_types}, {"pong", "u", NULL}
};
static const struct wl_message shell_events[] = { {"ping", "u", NULL} };
static const struct wl_message surface_requests[] = {
    {"destroy", "", NULL}, {"get_toplevel", "n", top_types},
    {"get_popup", "n?oo", popup_types}, {"set_window_geometry", "iiii", NULL},
    {"ack_configure", "u", NULL}
};
static const struct wl_message surface_events[] = { {"configure", "u", NULL} };
static const struct wl_message top_requests[] = {
    {"destroy", "", NULL}, {"set_parent", "?o", top_types},
    {"set_title", "s", NULL}, {"set_app_id", "s", NULL},
    {"show_window_menu", "ouii", (const struct wl_interface *[]){ &wl_seat_interface, NULL, NULL, NULL }},
    {"move", "ou", (const struct wl_interface *[]){ &wl_seat_interface, NULL }},
    {"resize", "ouu", (const struct wl_interface *[]){ &wl_seat_interface, NULL, NULL }},
    {"set_max_size", "ii", NULL}, {"set_min_size", "ii", NULL}
};
static const struct wl_message top_events[] = { {"configure", "iia", NULL}, {"close", "", NULL} };
#define SHELL_INTERFACE(name, requests, events) \
    {name, 1, sizeof(requests)/sizeof(*(requests)), requests, sizeof(events)/sizeof(*(events)), events}
static const struct wl_interface shell_base = SHELL_INTERFACE("xdg_wm_base", shell_requests, shell_events);
static const struct wl_interface shell_surface = SHELL_INTERFACE("xdg_surface", surface_requests, surface_events);
static const struct wl_interface shell_top = SHELL_INTERFACE("xdg_toplevel", top_requests, top_events);
static const struct wl_interface shell_positioner = { "xdg_positioner", 1, 7, positioner_requests, 0, NULL };
static const struct wl_interface shell_popup = SHELL_INTERFACE("xdg_popup", popup_requests, popup_events);
#undef SHELL_INTERFACE

static struct wl_display *display;
static struct wl_compositor *compositor;
static struct wl_proxy *wm_base;
static int configured;
static uint32_t configure_serial;
static int popup_configured;
static int popup_w, popup_h;

static void fail(const char *what) { fprintf(stderr, "G1_EGL_POPUP_FAIL %s: %s\n", what, strerror(errno)); exit(1); }
static void registry_global(void *data, struct wl_registry *reg, uint32_t name, const char *iface, uint32_t version) {
    (void)data;
    if (!strcmp(iface, wl_compositor_interface.name))
        compositor=wl_registry_bind(reg,name,&wl_compositor_interface,version<4?version:4);
    else if (!strcmp(iface,"xdg_wm_base"))
        wm_base=wl_registry_bind(reg,name,&shell_base,1);
}
static void registry_remove(void *data, struct wl_registry *reg, uint32_t name) { (void)data; (void)reg; (void)name; }
static const struct wl_registry_listener registry_listener = {registry_global,registry_remove};

static void xdg_configure_cb(void *data, struct wl_proxy *proxy, uint32_t serial) {
    (void)data; (void)proxy;
    configure_serial=serial; configured=1;
}
static void top_configure_cb(void *data, struct wl_proxy *proxy, int32_t w, int32_t h, struct wl_array *states) {
    (void)data; (void)proxy; (void)w; (void)h; (void)states;
}
static void top_close_cb(void *data, struct wl_proxy *proxy) { (void)data; (void)proxy; }
static void popup_configure_cb(void *data, struct wl_proxy *proxy, int32_t x, int32_t y, int32_t w, int32_t h) {
    (void)data; (void)proxy; (void)x; (void)y; popup_w=w; popup_h=h; popup_configured=1;
}
static void popup_done_cb(void *data, struct wl_proxy *proxy) { (void)data; (void)proxy; }
static void wait_frame(struct wl_surface *surface, EGLDisplay edpy, EGLSurface esurf) {
    (void)surface;
    if (eglSwapBuffers(edpy,esurf)!=EGL_TRUE) fail("eglSwapBuffers");
    if (wl_display_roundtrip(display)<0) fail("frame roundtrip");
}

int main(void) {
    display=wl_display_connect(NULL);
    if (!display) fail("wl_display_connect");
    struct wl_registry *reg=wl_display_get_registry(display);
    wl_registry_add_listener(reg,&registry_listener,NULL);
    if (wl_display_roundtrip(display)<0) fail("registry roundtrip");
    if (!compositor || !wm_base) fail("missing globals");

    EGLDisplay edpy=eglGetPlatformDisplay(EGL_PLATFORM_WAYLAND_KHR,display,NULL);
    if (edpy==EGL_NO_DISPLAY) fail("eglGetPlatformDisplay");
    EGLint maj=0,min=0;
    if (eglInitialize(edpy,&maj,&min)!=EGL_TRUE) fail("eglInitialize");
    if (eglBindAPI(EGL_OPENGL_ES_API)!=EGL_TRUE) fail("eglBindAPI");
    fprintf(stderr,"G1_EGL_POPUP egl=%d.%d\n",maj,min);

    EGLint pcfg_attr[] = {EGL_SURFACE_TYPE,EGL_WINDOW_BIT,EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,
                          EGL_RED_SIZE,8,EGL_GREEN_SIZE,8,EGL_BLUE_SIZE,8,EGL_ALPHA_SIZE,0,EGL_NONE};
    EGLConfig pcfg; EGLint n=0;
    if (eglChooseConfig(edpy,pcfg_attr,&pcfg,1,&n)!=EGL_TRUE || n<1) fail("parent eglChooseConfig");
    EGLint ctx_attr[] = {EGL_CONTEXT_CLIENT_VERSION,2,EGL_NONE};
    EGLContext ctx=eglCreateContext(edpy,pcfg,EGL_NO_CONTEXT,ctx_attr);
    if (ctx==EGL_NO_CONTEXT) fail("parent eglCreateContext");

    struct wl_surface *ps=wl_compositor_create_surface(compositor);
    struct wl_proxy *pxdg=wl_proxy_marshal_constructor(wm_base,2,&shell_surface,NULL,ps);
    struct wl_proxy *ptop=wl_proxy_marshal_constructor(pxdg,1,&shell_top,NULL);
    static void (*xdg_cb[])(void)={(void(*)(void))xdg_configure_cb};
    static void (*top_cbs[])(void)={(void(*)(void))top_configure_cb,(void(*)(void))top_close_cb};
    wl_proxy_add_listener(pxdg,xdg_cb,NULL);
    wl_proxy_add_listener(ptop,top_cbs,NULL);
    wl_proxy_marshal(ptop,2,"g1-egl-parent");
    wl_surface_commit(ps);
    while (!configured) if (wl_display_dispatch(display)<0) fail("parent configure");
    wl_proxy_marshal(pxdg,4,configure_serial);
    struct wl_egl_window *pwin=wl_egl_window_create(ps,64,48);
    if (!pwin) fail("parent wl_egl_window_create");
    EGLSurface psurf=eglCreateWindowSurface(edpy,pcfg,(EGLNativeWindowType)pwin,NULL);
    if (psurf==EGL_NO_SURFACE) fail("parent eglCreateWindowSurface");
    if (eglMakeCurrent(edpy,psurf,psurf,ctx)!=EGL_TRUE) fail("parent eglMakeCurrent");
    glViewport(0,0,64,48);
    glClearColor(1.0f,0.0f,0.0f,1.0f); glClear(GL_COLOR_BUFFER_BIT);
    wait_frame(ps,edpy,psurf);
    fprintf(stderr,"G1_EGL_PARENT_OK 64x48\n");

    EGLint qcfg_attr[] = {EGL_SURFACE_TYPE,EGL_WINDOW_BIT,EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,
                          EGL_RED_SIZE,8,EGL_GREEN_SIZE,8,EGL_BLUE_SIZE,8,EGL_ALPHA_SIZE,8,EGL_NONE};
    EGLConfig qcfg;
    if (eglChooseConfig(edpy,qcfg_attr,&qcfg,1,&n)!=EGL_TRUE || n<1) fail("popup eglChooseConfig");
    EGLContext qctx=eglCreateContext(edpy,qcfg,EGL_NO_CONTEXT,ctx_attr);
    if (qctx==EGL_NO_CONTEXT) fail("popup eglCreateContext");
    struct wl_surface *qs=wl_compositor_create_surface(compositor);
    struct wl_proxy *qxdg=wl_proxy_marshal_constructor(wm_base,2,&shell_surface,NULL,qs);
    struct wl_proxy *pos=wl_proxy_marshal_constructor(wm_base,1,&shell_positioner,NULL);
    wl_proxy_marshal(pos,1,32,24);
    wl_proxy_marshal(pos,2,0,0,64,48);
    wl_proxy_marshal(pos,3,8u);
    wl_proxy_marshal(pos,4,8u);
    wl_proxy_marshal(pos,6,-20,-28);
    struct wl_proxy *qpop=wl_proxy_marshal_constructor(qxdg,2,&shell_popup,NULL,pxdg,pos);
    wl_proxy_marshal(pos,0); wl_proxy_destroy(pos);
    static void (*qxdg_cb[])(void)={(void(*)(void))xdg_configure_cb};
    static void (*qpop_cb[])(void)={(void(*)(void))popup_configure_cb,(void(*)(void))popup_done_cb};
    wl_proxy_add_listener(qxdg,qxdg_cb,NULL);
    wl_proxy_add_listener(qpop,qpop_cb,NULL);
    wl_surface_commit(qs);
    while (!popup_configured) if (wl_display_dispatch(display)<0) fail("popup configure");
    if (popup_w!=32 || popup_h!=24) fail("popup configure size");
    wl_proxy_marshal(qxdg,4,configure_serial);
    struct wl_egl_window *qwin=wl_egl_window_create(qs,32,24);
    if (!qwin) fail("popup wl_egl_window_create");
    EGLSurface qsurf=eglCreateWindowSurface(edpy,qcfg,(EGLNativeWindowType)qwin,NULL);
    if (qsurf==EGL_NO_SURFACE) fail("popup eglCreateWindowSurface");
    if (eglMakeCurrent(edpy,qsurf,qsurf,qctx)!=EGL_TRUE) fail("popup eglMakeCurrent");
    glViewport(0,0,32,24);
    glClearColor(0.0f,0.5f,0.0f,0.5f); glClear(GL_COLOR_BUFFER_BIT);
    wait_frame(qs,edpy,qsurf);
    fprintf(stderr,"G1_EGL_POPUP_OK 32x24 ARGB\n");
    fflush(stderr);
    usleep(1500000);
    eglMakeCurrent(edpy,EGL_NO_SURFACE,EGL_NO_SURFACE,EGL_NO_CONTEXT);
    eglDestroySurface(edpy,qsurf); eglDestroySurface(edpy,psurf);
    eglDestroyContext(edpy,qctx); eglDestroyContext(edpy,ctx); eglTerminate(edpy);
    wl_egl_window_destroy(qwin); wl_egl_window_destroy(pwin);
    wl_proxy_marshal(qpop,0); wl_proxy_destroy(qpop);
    wl_proxy_marshal(qxdg,0); wl_proxy_destroy(qxdg);
    wl_surface_destroy(qs);
    wl_proxy_marshal(ptop,0); wl_proxy_destroy(ptop);
    wl_proxy_marshal(pxdg,0); wl_proxy_destroy(pxdg);
    wl_surface_destroy(ps);
    if (wl_display_roundtrip(display)<0) fail("teardown roundtrip");
    wl_display_disconnect(display);
    fprintf(stderr,"G1_EGL_POPUP_EXIT\n");
    return 0;
}
