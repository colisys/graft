/* Raw v3 clients. Drive cases with evdev keys, never a synthetic serial
 * supplied by the host. The target runs on a separate Wayland connection. */
enum raw_case {
    RAW_SAVE=2, RAW_INVALID, RAW_STALE, RAW_UTF8, RAW_TIMEOUT, RAW_HOLD,
    RAW_DRAG_INVALID, RAW_DRAG_STALE, RAW_DRAG_UTF8, RAW_DRAG_TIMEOUT,
    RAW_DRAG_HOLD, RAW_COPY, RAW_SUFFIX
};
static struct wl_data_device_manager *raw_manager;
static struct wl_data_device *raw_device;
static struct wl_data_offer *raw_current, *raw_left;
static uint32_t raw_saved, raw_press;
static int raw_armed, raw_writer[RAW_COPY+1];
static int64_t raw_start;
static const char raw_text[]="prefix-\xce\xbb";

static int raw_source_event(const void *impl,void *target,uint32_t op,
                            const struct wl_message *msg,union wl_argument *a) {
    (void)op;
    int mode=*(const int *)impl;
    if (!strcmp(msg->name,"send")) {
        if (mode<=RAW_STALE || mode==RAW_DRAG_INVALID || mode==RAW_DRAG_STALE ||
            strcmp(a[0].s,utf8_text)) fail("raw unexpected send");
        int fd=a[1].h;
        if (write(fd,raw_text,sizeof raw_text-1)!=sizeof raw_text-1) sysfail("raw prefix");
        if (mode==RAW_UTF8) {
            if (write(fd,"\xc0\x80",2)!=2) sysfail("raw invalid suffix");
        } else if (mode!=RAW_COPY) {
            raw_start=monotonic_ns();
            raw_writer[mode]=fd;
            fprintf(stderr,"RAW_HOLD %d\n",mode);
            return 0;
        }
        close(fd);
    } else if (!strcmp(msg->name,"cancelled")) {
        if (mode==RAW_TIMEOUT || mode==RAW_DRAG_TIMEOUT) {
            struct pollfd p={.fd=raw_writer[mode],.events=POLLOUT};
            if (monotonic_ns()-raw_start<1500000000LL || poll(&p,1,0)!=1 || !(p.revents&POLLERR))
                fail("raw premature cancellation or live pipe");
            close(raw_writer[mode]);
        }
        wl_data_source_destroy(target);
        fprintf(stderr,"RAW_CANCEL %d\n",mode);
    } else if (!strcmp(msg->name,"dnd_finished")) {
        wl_data_source_destroy(target);
        fprintf(stderr,"RAW_FINISHED\n");
    }
    return 0;
}
static void raw_start_source(int mode,uint32_t serial) {
    static int cases[RAW_COPY+1];
    cases[mode]=mode;
    struct wl_data_source *src=wl_data_device_manager_create_data_source(raw_manager);
    wl_proxy_add_dispatcher((void *)src,raw_source_event,&cases[mode],NULL);
    wl_data_source_offer(src,utf8_text);
    if (mode==RAW_INVALID || mode==RAW_DRAG_INVALID) serial=0;
    if (mode==RAW_STALE) serial=raw_saved;
    if ((mode==RAW_STALE && !serial) || (mode==RAW_DRAG_STALE && !raw_press)) fail("raw missing stale serial");
    if (mode>=RAW_DRAG_INVALID) {
        if (mode==RAW_DRAG_STALE) serial=raw_press;
        wl_data_source_set_actions(src,WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);
        wl_data_device_start_drag(raw_device,src,fixture_windows[0],NULL,serial);
    } else wl_data_device_set_selection(raw_device,src,serial);
}
static int raw_input(const void *impl,void *target,uint32_t op,
                     const struct wl_message *msg,union wl_argument *a) {
    if (!strcmp(msg->name,"key") && a[3].u) {
        unsigned mode=a[2].u;
        if (mode==RAW_SUFFIX) {
            int fd=raw_writer[RAW_DRAG_UTF8];
            if (write(fd,"\xc0\x80",2)!=2) sysfail("raw invalid drag suffix");
            close(fd);
        } else if (mode==RAW_SAVE) raw_saved=a[0].u;
        else if (mode>=RAW_DRAG_INVALID && mode<=RAW_COPY) raw_armed=mode;
        else if (mode>RAW_SAVE && mode<=RAW_HOLD) raw_start_source(mode,a[0].u);
        else fail("raw unknown key");
    } else if (!strcmp(msg->name,"button") && a[3].u) {
        if (!raw_armed) fail("raw unarmed drag");
        raw_start_source(raw_armed,a[0].u);
        raw_press=a[0].u; raw_armed=0;
    }
    return fixture_input(impl,target,op,msg,a);
}

/* Roundtrip orders the read after the compositor's bounded write and close. */
static void raw_receive(struct wl_data_offer *offer,int live) {
    int fds[2]; char bytes[sizeof raw_text];
    if (pipe2(fds,O_CLOEXEC|O_NONBLOCK)) sysfail("raw receive pipe");
    wl_data_offer_receive(offer,utf8_text,fds[1]); close(fds[1]);
    if (wl_display_roundtrip(display)<0) fail("raw receive sync");
    ssize_t n=read(fds[0],bytes,sizeof bytes);
    if (n!=(live ? (ssize_t)sizeof raw_text-1 : 0) || memcmp(bytes,raw_text,n) || read(fds[0],bytes,1)!=0)
        fail("raw wrong or stale payload");
    close(fds[0]);
}
static int raw_device_event(const void *impl,void *target,uint32_t op,
                            const struct wl_message *msg,union wl_argument *a) {
    (void)impl; (void)target; (void)op;
    if (!strcmp(msg->name,"data_offer")) {
        wl_proxy_add_dispatcher((void *)a[0].o,raw_device_event,NULL,NULL);
    } else if (!strcmp(msg->name,"selection")) {
        if (a[0].o) fail("raw published invalid selection");
    } else if (!strcmp(msg->name,"enter")) {
        if (raw_current || !a[4].o || (void *)a[1].o!=fixture_windows[0]) fail("raw drag enter");
        raw_current=(void *)a[4].o;
        wl_data_offer_accept(raw_current,a[0].u,utf8_text);
        wl_data_offer_set_actions(raw_current,1,1);
    } else if (!strcmp(msg->name,"motion")) {
        /* The host requests a read while only the valid prefix is buffered. */
        if (!raw_current) fail("raw stray motion");
        raw_receive(raw_current,0);
        fprintf(stderr,"RAW_NO_PREFIX\n");
    } else if (!strcmp(msg->name,"leave")) {
        if (!raw_current) fail("raw stray leave");
        if (raw_left) wl_data_offer_destroy(raw_left);
        raw_left=raw_current; raw_current=NULL;
        fprintf(stderr,"RAW_LEAVE\n");
    } else if (!strcmp(msg->name,"drop")) {
        if (!raw_current || !raw_left || raw_current==raw_left) fail("raw missing re-entry");
        raw_receive(raw_left,0);
        raw_receive(raw_current,1);
        wl_data_offer_finish(raw_current);
        wl_data_offer_destroy(raw_current); wl_data_offer_destroy(raw_left);
        raw_current=raw_left=NULL;
        fprintf(stderr,"RAW_DROP_EXACT\n");
    }
    return 0;
}
static int raw_fixture(void) {
    if (!fixture_base || !fixture_seat || !raw_manager) fail("raw globals");
    raw_device=wl_data_device_manager_get_data_device(raw_manager,fixture_seat);
    wl_proxy_add_dispatcher((void *)raw_device,raw_device_event,NULL,NULL);
    wl_proxy_add_dispatcher((void *)wl_seat_get_pointer(fixture_seat),raw_input,&wl_pointer_interface,NULL);
    wl_proxy_add_dispatcher((void *)wl_seat_get_keyboard(fixture_seat),raw_input,&wl_keyboard_interface,NULL);
    struct fixture_role state={0};
    static void (*configure[])(void)={(void(*)(void))fixture_configure};
    static void (*events[])(void)={(void(*)(void))fixture_size,(void(*)(void))fixture_close};
    struct wl_surface *s=fixture_windows[0]=wl_compositor_create_surface(compositor);
    struct wl_proxy *xd=wl_proxy_marshal_constructor(fixture_base,2,&shell_surface,NULL,s);
    struct wl_proxy *top=wl_proxy_marshal_constructor(xd,1,&shell_top,NULL);
    wl_proxy_add_listener(xd,configure,&state); wl_proxy_add_listener(top,events,&state);
    wl_surface_commit(s);
    while (!state.ready) if (wl_display_dispatch(display)<0) fail("raw configure");
    wl_surface_attach(s,fixture_buffer(64,48),0,0); wl_surface_commit(s);
    while (wl_display_dispatch(display)>=0) {}
    int error=wl_display_get_error(display);
    wl_display_disconnect(display);
    return error!=EPIPE && error!=ECONNRESET;
}
