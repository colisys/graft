/* Single 480x120 Wayland v3 drag source and destination. No selections. */
#define _GNU_SOURCE
#undef NDEBUG /* fixture checks also execute the Wayland requests */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>
#include "sclereid-m2-xdg.h"

static struct wl_display *display;
static struct wl_compositor *compositor;
static struct wl_shm *shm;
static struct wl_seat *seat;
static struct wl_proxy *base;
static struct wl_surface *surface;
static struct wl_data_device_manager *manager;
static struct wl_data_device *device;
static struct wl_data_offer *offer;
static const char mime[]="text/plain;charset=utf-8";
static char text[97]="Alpine Wayland → Mac";
static int configured, closed, has_text, copy, performed, targeted, action;

static void bind_global(void *data,struct wl_registry *r,uint32_t id,const char *name,uint32_t v) {
    (void)data;
#define BIND(obj,iface,version) if(!strcmp(name,iface.name)) { assert(v>=version); obj=wl_registry_bind(r,id,&iface,version); }
    BIND(base,shell_base,1)
    BIND(compositor,wl_compositor_interface,1)
    BIND(seat,wl_seat_interface,1)
    BIND(shm,wl_shm_interface,1)
    BIND(manager,wl_data_device_manager_interface,3)
#undef BIND
}
static int event(const void *impl,void *obj,uint32_t op,const struct wl_message *msg,union wl_argument *a);
static void watch(void *obj,const struct wl_interface *type) {
    assert(!wl_proxy_add_dispatcher(obj,event,type,NULL));
}
static void receive_drop(void) {
    int fd[2]; assert(offer && copy && has_text && !pipe(fd));
    wl_data_offer_receive(offer,mime,fd[1]); close(fd[1]);
    assert(wl_display_flush(display)>=0);
    ssize_t n=read(fd[0],text,sizeof text);
    assert(n>0 && n<=96 && !memchr(text,0,n)); text[n]=0;
    char extra; assert(!read(fd[0],&extra,1)); close(fd[0]);
    wl_data_offer_finish(offer); wl_data_offer_destroy(offer); offer=NULL;
    puts("CLIENT_RECEIVED");
}
static int event(const void *impl,void *obj,uint32_t op,const struct wl_message *msg,union wl_argument *a) {
    (void)op;
#define IS(name_) (!strcmp(msg->name,name_))
    if(impl==&shell_surface) {
        wl_proxy_marshal(obj,4,a[0].u); configured=1;
    } else if(impl==&shell_top && IS("close")) closed=1;
    else if(impl==&wl_pointer_interface && IS("button")) {
        if(!a[3].u) { puts("CLIENT_UP"); return 0; }
        struct wl_data_source *s=wl_data_device_manager_create_data_source(manager);
        watch(s,&wl_data_source_interface); performed=targeted=action=0;
        wl_data_source_offer(s,mime); wl_data_source_set_actions(s,1);
        wl_data_device_start_drag(device,s,surface,NULL,a[0].u);
    } else if(impl==&wl_data_source_interface) {
        if(IS("send")) {
            assert(!strcmp(a[0].s,mime)); size_t n=strlen(text);
            assert(write(a[1].h,text,n)==(ssize_t)n); close(a[1].h);
        } else if(IS("target")) targeted=a[0].s && !strcmp(a[0].s,mime);
        else if(IS("action")) action=a[0].u;
        else if(IS("dnd_drop_performed")) { assert(targeted && action==1); performed=1; }
        else if(IS("dnd_finished")) { assert(performed); wl_data_source_destroy(obj); puts("CLIENT_FINISHED"); }
        else if(IS("cancelled")) { assert(!performed); wl_data_source_destroy(obj); puts("CLIENT_CANCELLED"); }
    } else if(impl==&wl_data_offer_interface) {
        if(IS("offer")) has_text=!strcmp(a[0].s,mime);
        if(IS("source_actions") || IS("action")) { assert(a[0].u==1); copy=1; }
    } else if(impl==&wl_data_device_interface) {
        if(IS("data_offer")) {
            assert(!offer); offer=(void *)a[0].o; copy=has_text=0; watch(offer,&wl_data_offer_interface);
        } else if(IS("enter")) {
            assert((void *)a[1].o==surface && (void *)a[4].o==offer && has_text && copy);
            wl_data_offer_accept(offer,a[0].u,mime); wl_data_offer_set_actions(offer,1,1);
        } else if(IS("motion")) puts("CLIENT_MOTION");
        else if(IS("leave")) { wl_data_offer_destroy(offer); offer=NULL; puts("CLIENT_LEAVE"); }
        else if(IS("drop")) receive_drop();
    }
    return 0;
}
int main(void) {
    setbuf(stdout,NULL); display=wl_display_connect(NULL); assert(display);
    static const struct wl_registry_listener listener={.global=bind_global};
    wl_registry_add_listener(wl_display_get_registry(display),&listener,NULL);
    assert(wl_display_roundtrip(display)>=0 && seat && manager && shm && base && compositor);
    watch(wl_seat_get_pointer(seat),&wl_pointer_interface);
    device=wl_data_device_manager_get_data_device(manager,seat); watch(device,&wl_data_device_interface);
    surface=wl_compositor_create_surface(compositor);
    struct wl_proxy *xd=wl_proxy_marshal_constructor(base,2,&shell_surface,NULL,surface);
    struct wl_proxy *top=wl_proxy_marshal_constructor(xd,1,&shell_top,NULL);
    watch(xd,&shell_surface); watch(top,&shell_top); wl_surface_commit(surface);
    while(!configured) assert(wl_display_dispatch(display)>=0);
    int fd=memfd_create("probe",0); assert(fd>=0 && !ftruncate(fd,480*120*4));
    struct wl_shm_pool *pool=wl_shm_create_pool(shm,fd,480*120*4); close(fd);
    wl_surface_attach(surface,wl_shm_pool_create_buffer(pool,0,480,120,480*4,WL_SHM_FORMAT_XRGB8888),0,0);
    wl_surface_commit(surface);
    while(!closed) assert(wl_display_dispatch(display)>=0);
    wl_proxy_marshal(top,0); wl_proxy_marshal(xd,0); wl_surface_destroy(surface);
    assert(wl_display_roundtrip(display)>=0); wl_display_disconnect(display);
    return 0;
}
