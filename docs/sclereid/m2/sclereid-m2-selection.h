/* One seat, one text snapshot, at most PIPE_BUF bytes. Never block the
 * compositor on a source or destination. Publish only after EOF and UTF-8
 * validation, never a truncated prefix. Offers carry epochs, not pointers. */
static struct wl_list selection_devices;
static struct wl_resource *selection_owner;
static struct wl_event_source *selection_io, *selection_timer;
static int selection_fd=-1, selection_ready;
static uint64_t selection_epoch;
static unsigned char selection_bytes[4097];
static size_t selection_len;
static const char *selection_mime;
static struct shared_surface *input_domain(struct shared_surface *p);
static struct wl_client *focused_client(void) {
    return key_focus && key_focus->s ? wl_resource_get_client(key_focus->s) : NULL;
}
static int valid_text(const unsigned char *p,size_t n) {
    for(size_t i=0;i<n;) {
        unsigned a=p[i++], v, k, min;
        if(a<128) { if(!a) return 0; continue; }
        if(a>=194 && a<=223) {v=a&31;k=1;min=128;}
        else if(a>=224 && a<=239) {v=a&15;k=2;min=2048;}
        else if(a>=240 && a<=244) {v=a&7;k=3;min=65536;}
        else return 0;
        if(n-i<k) return 0;
        while(k--) { a=p[i++]; if((a&192)!=128) return 0; v=v*64+(a&63); }
        if(v<min || v>0x10ffff || (v>=0xd800 && v<=0xdfff)) return 0;
    }
    return 1;
}
static void selection_accept(struct wl_client *c,struct wl_resource *r,uint32_t serial,const char *mime) {
    (void)c;(void)r;(void)serial;(void)mime;
}
static void selection_receive(struct wl_client *c,struct wl_resource *r,const char *mime,int fd) {
    uint64_t *epoch=wl_resource_get_user_data(r);
    struct stat st;
    if(selection_ready && *epoch==selection_epoch && focused_client()==c && !strcmp(mime,selection_mime)
       && !fstat(fd,&st) && S_ISFIFO(st.st_mode)) {
        int flags=fcntl(fd,F_GETFL);
        if(flags>=0 && !fcntl(fd,F_SETFL,flags|O_NONBLOCK) && write(fd,selection_bytes,selection_len)==(ssize_t)selection_len)
            fprintf(stderr,"M2_SELECTION_RECEIVE bytes=%zu\n",selection_len);
    }
    close(fd);
}
static void offer_gone(struct wl_resource *r) { free(wl_resource_get_user_data(r)); }
static void selection_no_actions(struct wl_client *,struct wl_resource *,uint32_t,uint32_t);
static void selection_no_finish(struct wl_client *,struct wl_resource *);
static void publish_selection(struct wl_resource *d) {
    struct wl_client *c=wl_resource_get_client(d);
    if(c!=focused_client() || host_lost) return;
    struct wl_resource *offer=NULL;
    if(selection_ready) {
        static const struct wl_data_offer_interface ops={.accept=selection_accept,.receive=selection_receive,.destroy=destroy_resource,.finish=selection_no_finish,.set_actions=selection_no_actions};
        uint64_t *epoch=malloc(sizeof *epoch);
        if(!epoch || !(offer=wl_resource_create(c,&wl_data_offer_interface,wl_resource_get_version(d),0))) { free(epoch); wl_client_post_no_memory(c); return; }
        *epoch=selection_epoch;
        wl_resource_set_implementation(offer,&ops,epoch,offer_gone);
        wl_data_device_send_data_offer(d,offer);
        wl_data_offer_send_offer(offer,selection_mime);
    }
    wl_data_device_send_selection(d,offer);
}
static void selection_notify(void) { struct wl_resource *d; wl_resource_for_each(d,&selection_devices) publish_selection(d); }
static void stop_snapshot(void) {
    if(selection_io) wl_event_source_remove(selection_io);
    if(selection_timer) wl_event_source_remove(selection_timer);
    if(selection_fd>=0) close(selection_fd);
    selection_fd=-1; selection_io=selection_timer=NULL;
}
static void clear_selection(int cancel) {
    stop_snapshot();
    if(cancel && selection_owner) wl_data_source_send_cancelled(selection_owner);
    selection_owner=NULL; selection_len=0; selection_ready=0; ++selection_epoch;
    selection_notify();
}
static int selection_timeout(void *unused) { (void)unused; clear_selection(1); return 0; }
static int read_selection(int fd,uint32_t mask,void *unused) {
    (void)mask;(void)unused;
    for(;;) {
        ssize_t n=read(fd,selection_bytes+selection_len,sizeof selection_bytes-selection_len);
        if(n<0 && errno==EINTR) continue;
        if(n<0 && errno==EAGAIN) return 0;
        if(n<0 || (selection_len+=(size_t)n)>4096 || (!n && !valid_text(selection_bytes,selection_len))) { fprintf(stderr,"M2_SELECTION_REJECT\n"); clear_selection(1); return 0; }
        if(!n) { stop_snapshot(); selection_ready=1; selection_notify(); fprintf(stderr,"M2_SELECTION_READY bytes=%zu\n",selection_len); return 0; }
    }
}
static const char plain_text[]="text/plain", utf8_text[]="text/plain;charset=utf-8";
struct text_source { const char *mime; int copy; };
static void data_offer_type(struct wl_client *c,struct wl_resource *r,const char *mime) {
    (void)c;
    struct text_source *s=wl_resource_get_user_data(r);
    if(!s->mime && !strcmp(mime,plain_text)) s->mime=plain_text;
    if(!strcmp(mime,utf8_text)) s->mime=utf8_text;
}
static void drag_source_gone(struct wl_resource *r);
static void source_gone(struct wl_resource *r) { drag_source_gone(r); if(r==selection_owner) clear_selection(0); free(wl_resource_get_user_data(r)); }
static void selection_no_actions(struct wl_client *c,struct wl_resource *r,uint32_t actions,uint32_t preferred) { (void)c;(void)actions;(void)preferred; wl_resource_post_error(r,WL_DATA_OFFER_ERROR_INVALID_OFFER,"selection is not a drag"); }
static void selection_no_finish(struct wl_client *c,struct wl_resource *r) { (void)c; wl_resource_post_error(r,WL_DATA_OFFER_ERROR_INVALID_FINISH,"selection is not a drop"); }
static void source_actions(struct wl_client *c,struct wl_resource *r,uint32_t mask) {
    (void)c;
    if(mask & ~7u) { wl_resource_post_error(r,WL_DATA_SOURCE_ERROR_INVALID_ACTION_MASK,"invalid drag actions"); return; }
    // This compositor supports COPY only. Remember the advertised MIME and
    // copy capability independently (set_actions may precede offer).
    struct text_source *s=wl_resource_get_user_data(r); s->copy=!!(mask & WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);
}
static void create_data_source(struct wl_client *c, struct wl_resource *r, uint32_t id) {
    (void)r;
    static const struct wl_data_source_interface ops={.offer=data_offer_type,.destroy=destroy_resource,.set_actions=source_actions};
    struct wl_resource *source=wl_resource_create(c,&wl_data_source_interface,wl_resource_get_version(r),id);
    if(!source) { wl_client_post_no_memory(c); return; }
    struct text_source *state=calloc(1,sizeof *state);
    if(!state) { wl_client_post_no_memory(c); return; }
    state->copy=wl_resource_get_version(source)<3;
    wl_resource_set_implementation(source,&ops,state,source_gone);
}
static void set_selection(struct wl_client *c,struct wl_resource *r,struct wl_resource *source,uint32_t serial) {
    (void)r;
    struct shared_surface *p=input_domain(key_focus);
    int ok=0;
    if(p && focused_client()==c && serial) for(unsigned i=0;i<16;i++) ok|=p->input_serial[i]==serial;
    if(!ok || (source && !((struct text_source *)wl_resource_get_user_data(source))->mime)) {
        if(source && source!=selection_owner) wl_data_source_send_cancelled(source);
        return;
    }
    if(source && source==selection_owner) return;
    clear_selection(1);
    if(!source) return;
    selection_owner=source; selection_mime=((struct text_source *)wl_resource_get_user_data(source))->mime;
    int fds[2];
    if(pipe2(fds,O_CLOEXEC)) { clear_selection(1); return; }
    selection_fd=fds[0];
    struct wl_event_loop *loop=wl_display_get_event_loop(display);
    if(fcntl(selection_fd,F_SETFL,O_NONBLOCK)<0 || !(selection_io=wl_event_loop_add_fd(loop,selection_fd,WL_EVENT_READABLE,read_selection,NULL))
       || !(selection_timer=wl_event_loop_add_timer(loop,selection_timeout,NULL)) || wl_event_source_timer_update(selection_timer,2000)<0) {
        close(fds[1]); clear_selection(1); return;
    }
    wl_data_source_send_send(source,selection_mime,fds[1]); close(fds[1]);
}
