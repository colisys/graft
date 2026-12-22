/* Private server-side wire definitions; no wayland-scanner/libdrm dependency. */
#include <linux/dma-buf.h>
#include <drm/drm_fourcc.h>
#include <sys/ioctl.h>
#include <fcntl.h>

struct m2_drm_version {
    int major, minor, patchlevel;
    size_t name_len;
    char *name;
    size_t date_len;
    char *date;
    size_t desc_len;
    char *desc;
};
struct m2_drm_prime_handle {
    uint32_t handle;
    uint32_t flags;
    int32_t fd;
};
struct m2_drm_virtgpu_resource_info {
    uint32_t bo_handle;
    uint32_t res_handle;
    uint32_t size;
    uint32_t blob_mem;
};
struct m2_drm_virtgpu_getparam {
    uint64_t param;
    uint64_t value;
};
struct m2_drm_gem_close {
    uint32_t handle;
    uint32_t pad;
};
#define M2_DRM_IOW(nr,type) _IOW('d',(nr),type)
#define M2_DRM_IOWR(nr,type) _IOWR('d',(nr),type)
#define M2_DRM_IOCTL_VERSION M2_DRM_IOWR(0x00,struct m2_drm_version)
#define M2_DRM_IOCTL_GEM_CLOSE M2_DRM_IOW(0x09,struct m2_drm_gem_close)
#define M2_DRM_IOCTL_PRIME_FD_TO_HANDLE M2_DRM_IOWR(0x2e,struct m2_drm_prime_handle)
#define M2_DRM_IOCTL_VIRTGPU_GETPARAM M2_DRM_IOWR(0x40+0x03,struct m2_drm_virtgpu_getparam)
#define M2_DRM_IOCTL_VIRTGPU_RESOURCE_INFO M2_DRM_IOWR(0x40+0x05,struct m2_drm_virtgpu_resource_info)
#define M2_VIRTGPU_PARAM_3D_FEATURES 1

static const struct wl_interface dma_params, dma_feedback;
static const struct wl_message dma_requests[] = {
    {"destroy", "", NULL}, {"create_params", "n", (const struct wl_interface *[]){&dma_params}},
    {"get_default_feedback", "4n", (const struct wl_interface *[]){&dma_feedback}},
    {"get_surface_feedback", "4no", (const struct wl_interface *[]){&dma_feedback,&wl_surface_interface}}
};
static const struct wl_message dma_events[] = {{"format","u",NULL},{"modifier","3uuu",NULL}};
static const struct wl_interface dma_factory = {"zwp_linux_dmabuf_v1",4,4,dma_requests,2,dma_events};
static const struct wl_message params_requests[] = {
    {"destroy","",NULL},{"add","huuuuu",NULL},{"create","iiuu",NULL},
    {"create_immed","2niiuu",(const struct wl_interface *[]){&wl_buffer_interface,NULL,NULL,NULL,NULL}}
};
static const struct wl_message params_events[] = {
    {"created","n",(const struct wl_interface *[]){&wl_buffer_interface}},{"failed","",NULL}
};
static const struct wl_interface dma_params = {"zwp_linux_buffer_params_v1",4,4,params_requests,2,params_events};
static const struct wl_message feedback_events[] = {
    {"done","",NULL},{"format_table","hu",NULL},{"main_device","a",NULL},{"tranche_done","",NULL},
    {"tranche_target_device","a",NULL},{"tranche_formats","a",NULL},{"tranche_flags","u",NULL}
};
static const struct wl_interface dma_feedback = {"zwp_linux_dmabuf_feedback_v1",4,1,dma_requests,7,feedback_events};
static dev_t dma_dev;
static int dma_table = -1, dma_card = -1, dma_cpu_dumb = 0;
static const struct {uint32_t format,pad; uint64_t modifier;} dma_formats[] = {
    {DRM_FORMAT_XRGB8888,0,DRM_FORMAT_MOD_LINEAR},
    {DRM_FORMAT_XRGB8888,0,DRM_FORMAT_MOD_INVALID},
    {DRM_FORMAT_ARGB8888,0,DRM_FORMAT_MOD_LINEAR},
    {DRM_FORMAT_ARGB8888,0,DRM_FORMAT_MOD_INVALID}
};
_Static_assert(sizeof dma_formats[0]==16,"feedback format table ABI");
struct dma_plane {
    int fd, w, h, used;
    uint32_t format, offset, stride;
    uint64_t modifier;
    size_t length;
    void *map;
};
static const struct wl_buffer_interface dma_buffer_ops = {.destroy=destroy_resource};
static void dma_free(struct wl_resource *r) {
    struct dma_plane *p = wl_resource_get_user_data(r);
    if (!p) return; /* transferred to wl_buffer */
    if (p->map != MAP_FAILED) munmap(p->map,p->length);
    if (p->fd >= 0) close(p->fd);
    free(p);
}
static struct dma_plane *dma_buffer(struct wl_resource *r) {
    return wl_resource_instance_of(r,&wl_buffer_interface,&dma_buffer_ops) ? wl_resource_get_user_data(r) : NULL;
}
static int dma_sync(struct dma_plane *p, uint64_t phase) {
    struct dma_buf_sync s = {.flags=DMA_BUF_SYNC_READ | phase};
    int rc;
    do rc=ioctl(p->fd,DMA_BUF_IOCTL_SYNC,&s); while (rc<0 && (errno==EINTR || errno==EAGAIN));
    if (rc<0) fprintf(stderr,"M2_DMABUF SYNC %s READ failed: %s\n", phase==DMA_BUF_SYNC_START?"START":"END",strerror(errno));
    return rc;
}
static int dma_verify_invalid(struct dma_plane *p) {
    if (dma_card<0 || !dma_cpu_dumb || p->offset) return 0;
    struct m2_drm_prime_handle ph={.fd=p->fd,.flags=0};
    if (ioctl(dma_card,M2_DRM_IOCTL_PRIME_FD_TO_HANDLE,&ph)<0) {
        fprintf(stderr,"M2_DMABUF INVALID reject PRIME_FD_TO_HANDLE: %s\n",strerror(errno));
        return 0;
    }
    struct m2_drm_virtgpu_resource_info ri={.bo_handle=ph.handle};
    int irc=ioctl(dma_card,M2_DRM_IOCTL_VIRTGPU_RESOURCE_INFO,&ri);
    int ierr=errno;
    struct m2_drm_gem_close gc={.handle=ph.handle};
    ioctl(dma_card,M2_DRM_IOCTL_GEM_CLOSE,&gc);
    if (irc<0) {
        fprintf(stderr,"M2_DMABUF INVALID reject RESOURCE_INFO: %s\n",strerror(ierr));
        return 0;
    }
    if (ri.res_handle==0 || ri.blob_mem!=0 || (uint64_t)ri.size<(uint64_t)p->h*p->stride) {
        fprintf(stderr,"M2_DMABUF INVALID reject res=%u size=%u blob_mem=%u need=%llu\n",
                ri.res_handle,ri.size,ri.blob_mem,(unsigned long long)p->h*p->stride);
        return 0;
    }
    fprintf(stderr,"M2_DMABUF INVALID_VERIFIED res=%u size=%u blob_mem=0 stride=%u\n",ri.res_handle,ri.size,p->stride);
    return 1;
}
static void dma_error(struct wl_resource *r, unsigned code, const char *reason) {
    fprintf(stderr,"M2_DMABUF reject: %s\n",reason);
    wl_resource_post_error(r,code,"%s",reason);
}
static int params_dispatch(const void *impl, void *object, uint32_t op,
                           const struct wl_message *msg, union wl_argument *a) {
    (void)impl; (void)msg;
    struct wl_resource *r=object;
    struct dma_plane *p=wl_resource_get_user_data(r);
    if (!op) { wl_resource_destroy(r); return 0; }
    if (!p || p->used) {
        if (op==1) close(a[0].h);
        dma_error(r,0,"params already used"); return 0;
    }
    if (op==1) {
        /* libwayland transfers the received fd, including on rejected adds. */
        if (a[1].u || p->fd>=0) {
            close(a[0].h); dma_error(r,a[1].u?1:2,"expected plane 0 exactly once"); return 0;
        }
        p->fd=a[0].h; p->offset=a[2].u; p->stride=a[3].u;
        p->modifier=((uint64_t)a[4].u<<32)|a[5].u;
        return 0;
    }
    p->used=1;
    int immediate=op==3;
    uint32_t id=immediate?a++->n:0;
    p->w=a[0].i; p->h=a[1].i;
    if (p->fd<0) { dma_error(r,3,"missing plane"); return 0; }
    if (p->w<1 || p->h<1 || p->w>width || p->h>height) { dma_error(r,5,"invalid or oversized dimensions"); return 0; }
    p->format=a[2].u;
    if ((p->format!=DRM_FORMAT_XRGB8888 && p->format!=DRM_FORMAT_ARGB8888) || a[3].u) {
        fprintf(stderr,"M2_DMABUF format=%08x flags=%x modifier=%016llx\n",p->format,a[3].u,(unsigned long long)p->modifier);
        dma_error(r,4,"requires XRGB8888 or ARGB8888 and no flags"); return 0;
    }
    /* Positive int32 dimensions and uint32 pitch/offset fit in uint64_t. */
    uint64_t row=(uint64_t)p->w*4, end=p->offset+(uint64_t)(p->h-1)*p->stride+row;
    off_t size=lseek(p->fd,0,SEEK_END);
    if (size<0) { perror("M2_DMABUF SEEK_END"); goto failed; }
    if (p->stride<row || end>SIZE_MAX || end>(uint64_t)size) { dma_error(r,6,"plane pitch or extent out of bounds"); return 0; }
    if (p->modifier!=DRM_FORMAT_MOD_LINEAR &&
        !(p->modifier==DRM_FORMAT_MOD_INVALID && dma_verify_invalid(p))) {
        fprintf(stderr,"M2_DMABUF format=%08x flags=%x modifier=%016llx\n",p->format,a[3].u,(unsigned long long)p->modifier);
        dma_error(r,4,"requires explicit LINEAR or verified CPU dumb buffer"); return 0;
    }
    p->length=(size_t)end;
    /* Check the DMA-BUF UAPI before accepting a buffer (a plain memfd can mmap). */
    if (dma_sync(p,DMA_BUF_SYNC_START)<0 || dma_sync(p,DMA_BUF_SYNC_END)<0) goto failed;
    p->map=mmap(NULL,p->length,PROT_READ,MAP_SHARED,p->fd,0);
    if (p->map==MAP_FAILED) { perror("M2_DMABUF mmap"); goto failed; }
    struct wl_client *c=wl_resource_get_client(r);
    struct wl_resource *b=wl_resource_create(c,&wl_buffer_interface,1,id);
    if (!b) { wl_client_post_no_memory(c); return 0; }
    wl_resource_set_user_data(r,NULL);
    wl_resource_set_implementation(b,&dma_buffer_ops,p,dma_free);
    if (!immediate) wl_resource_post_event(r,0,b);
    fprintf(stderr,"M2_DMABUF IMPORT buffer=%u %s %s %dx%d offset=%u stride=%u\n",
            wl_resource_get_id(b),p->format==DRM_FORMAT_ARGB8888?"ARGB8888":"XRGB8888",
            p->modifier==DRM_FORMAT_MOD_INVALID?"INVALID_VERIFIED":"LINEAR",
            p->w,p->h,p->offset,p->stride);
    return 0;
failed:
    if (immediate) dma_error(r,7,"DMA-BUF import failed"); else wl_resource_post_event(r,1);
    return 0;
}
static int dma_dispatch(const void *impl, void *object, uint32_t op,
                        const struct wl_message *msg, union wl_argument *a) {
    (void)impl; (void)msg;
    struct wl_resource *r=object;
    if (!op) { wl_resource_destroy(r); return 0; }
    struct wl_client *c=wl_resource_get_client(r);
    struct wl_resource *child=wl_resource_create(c,op==1?&dma_params:&dma_feedback,wl_resource_get_version(r),a[0].n);
    if (!child) { wl_client_post_no_memory(c); return 0; }
    if (op==1) {
        struct dma_plane *p=calloc(1,sizeof *p);
        if (!p) { wl_client_post_no_memory(c); return 0; }
        p->fd=-1; p->map=MAP_FAILED;
        wl_resource_set_dispatcher(child,params_dispatch,NULL,p,dma_free);
    } else {
        static const struct { void (*destroy)(struct wl_client *,struct wl_resource *); } ops={destroy_resource};
        wl_resource_set_implementation(child,&ops,NULL,NULL);
        uint16_t index[4]={0,1,2,3};
        struct wl_array device={sizeof dma_dev,0,&dma_dev}, indices={sizeof index,0,index};
        wl_resource_post_event(child,1,dma_table,(uint32_t)sizeof dma_formats);
        wl_resource_post_event(child,2,&device);
        wl_resource_post_event(child,4,&device);
        wl_resource_post_event(child,6,0u);
        wl_resource_post_event(child,5,&indices);
        wl_resource_post_event(child,3);
        wl_resource_post_event(child,0);
        fprintf(stderr,"M2_DMABUF FEEDBACK %s XRGB8888+ARGB8888 LINEAR+INVALID\n",op==2?"default":"surface");
    }
    return 0;
}
static void dma_bind(struct wl_client *c, void *data, uint32_t version,uint32_t id) {
    (void)data;
    struct wl_resource *r=wl_resource_create(c,&dma_factory,version,id);
    if (!r) { wl_client_post_no_memory(c); return; }
    wl_resource_set_dispatcher(r,dma_dispatch,NULL,NULL,NULL);
    if (version<3) {
        wl_resource_post_event(r,0,DRM_FORMAT_XRGB8888);
        wl_resource_post_event(r,0,DRM_FORMAT_ARGB8888);
    }
    if (version==3) {
        wl_resource_post_event(r,1,DRM_FORMAT_XRGB8888,0u,0u);
        wl_resource_post_event(r,1,DRM_FORMAT_ARGB8888,0u,0u);
    }
}
static void dma_init(void) {
    struct stat st;
    if (stat("/dev/dri/card0",&st)<0) sysfail("M2_DMABUF stat card0");
    if (!S_ISCHR(st.st_mode)) fail("M2_DMABUF card0 not a DRM device");
    dma_dev=st.st_rdev;
    dma_card=open("/dev/dri/card0",O_RDWR|O_CLOEXEC);
    if (dma_card>=0) {
        char name[32]={0};
        struct m2_drm_version ver={.name=name,.name_len=sizeof name-1};
        uint64_t feature3d=1;
        struct m2_drm_virtgpu_getparam gp={.param=M2_VIRTGPU_PARAM_3D_FEATURES,.value=(uint64_t)(uintptr_t)&feature3d};
        if (ioctl(dma_card,M2_DRM_IOCTL_VERSION,&ver)==0 && ver.name_len==10 &&
            !memcmp(name,"virtio_gpu",10) && ioctl(dma_card,M2_DRM_IOCTL_VIRTGPU_GETPARAM,&gp)==0 && feature3d==0)
            dma_cpu_dumb=1;
    }
    dma_table=memfd_create("m2-format-table",MFD_CLOEXEC|MFD_ALLOW_SEALING);
    if (dma_table<0 || write(dma_table,dma_formats,sizeof dma_formats)!=sizeof dma_formats ||
        fcntl(dma_table,F_ADD_SEALS,F_SEAL_WRITE|F_SEAL_GROW|F_SEAL_SHRINK|F_SEAL_SEAL)<0) sysfail("M2_DMABUF format table");
    if (!wl_global_create(display,&dma_factory,4,NULL,dma_bind)) fail("M2_DMABUF global");
    fprintf(stderr,"M2_DMABUF READY v4 main_device=/dev/dri/card0 validation=%s\n",dma_cpu_dumb?"virtio_gpu-cpu":"unavailable");
}
