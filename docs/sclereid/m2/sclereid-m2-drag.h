/* Narrow copy-only drag (v3 finish/action, legacy v1 offers). Snapshot at start; never route a target's fd
 * directly to an untrusted source. Retain the offer through drop/receive. */
static struct {
    struct wl_resource *source,*target_device,*offer;
    struct shared_surface *origin,*target;
    struct wl_event_source *io,*timer;
    int fd,ready,accepted,dropped,copy;
    int incoming,exporting,received;
    char pending; /* one outstanding native enter/drop */
    const char *mime;
    unsigned char bytes[4097]; size_t len;
} drag={.fd=-1};
static void probe_reply(char status);
static void drag_close_io(void) {
    if(drag.io) wl_event_source_remove(drag.io);
    if(drag.timer) wl_event_source_remove(drag.timer);
    if(drag.fd>=0) close(drag.fd);
    drag.io=drag.timer=NULL; drag.fd=-1;
}
static void drag_leave(void) {
    if(drag.target_device && !drag.dropped) wl_data_device_send_leave(drag.target_device);
    drag.target= NULL; drag.target_device=drag.offer=NULL; drag.accepted=0; drag.copy=0;
}
static void drag_end(int cancel) {
    if(drag.pending) probe_reply('N');
    drag.incoming=drag.exporting=drag.received=0;
    drag_close_io(); drag_leave();
    if(cancel && drag.source) wl_data_source_send_cancelled(drag.source);
    drag.source=NULL; drag.origin=NULL; drag.len=0; drag.ready=drag.dropped=0;
}
static int drag_timeout(void *arg) { (void)arg; drag_end(1); return 0; }
static int drag_read(int fd,uint32_t mask,void *arg) {
    (void)mask;(void)arg;
    for(;;) {
        ssize_t n=read(fd,drag.bytes+drag.len,sizeof drag.bytes-drag.len);
        if(n<0 && errno==EINTR) continue;
        if(n<0 && errno==EAGAIN) return 0;
        if(n<0 || (drag.len+=(size_t)n)>4096 || (!n && !valid_text(drag.bytes,drag.len))) { drag_end(1); return 0; }
        if(!n) {
            drag_close_io(); drag.ready=1;
            if(drag.exporting) {
                if(!drag.len || drag.len>96) drag_end(1);
                else probe_reply('T');
            } else fprintf(stderr,"M2_DRAG_READY bytes=%zu\n",drag.len);
            return 0;
        }
    }
}
static void drag_report_acceptance(int was_accepted) {
    if(drag.pending=='E' && drag.accepted && drag.copy) probe_reply('Y');
    if (!was_accepted && drag.accepted && drag.copy) fprintf(stderr,"M2_DRAG_ACCEPTED_COPY\n");
}
static void drag_accept(struct wl_client *c,struct wl_resource *r,uint32_t serial,const char *mime) {
    (void)c;(void)serial;
    if(r==drag.offer && (drag.source || drag.incoming) && !drag.dropped) {
        int was_accepted=drag.accepted && drag.copy;
        drag.accepted=mime && !strcmp(mime,drag.mime);
        if(drag.source) wl_data_source_send_target(drag.source,drag.accepted ? drag.mime : NULL);
        drag_report_acceptance(was_accepted);
    }
}
static void drag_receive(struct wl_client *c,struct wl_resource *r,const char *mime,int fd) {
    (void)c;
    if(r==drag.offer && drag.ready && (!drag.incoming || drag.dropped) && !strcmp(mime,drag.mime)) {
        int flags=fcntl(fd,F_GETFL); struct stat st;
        if(!fstat(fd,&st) && S_ISFIFO(st.st_mode) && flags>=0 && !fcntl(fd,F_SETFL,flags|O_NONBLOCK)
           && write(fd,drag.bytes,drag.len)==(ssize_t)drag.len) {
            drag.received=1;
            fprintf(stderr,"M2_DRAG_RECEIVE bytes=%zu\n",drag.len);
        }
    }
    close(fd);
}
static void drag_offer_gone(struct wl_resource *r) {
    if(r==drag.offer) { drag.offer=NULL; drag.accepted=0; if(drag.dropped) drag_end(0); }
}
static void drag_actions(struct wl_client *c,struct wl_resource *r,uint32_t actions,uint32_t preferred) {
    (void)c;
    if((actions & ~7u) || (preferred && ((preferred & (preferred-1)) || !(preferred & actions)))) { wl_resource_post_error(r,WL_DATA_OFFER_ERROR_INVALID_ACTION,"invalid preferred action"); return; }
    if(r!=drag.offer || (!drag.source && !drag.incoming) || drag.dropped) return;
    int was_accepted=drag.accepted && drag.copy;
    drag.copy=!!(actions & WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);
    drag_report_acceptance(was_accepted);
    wl_data_offer_send_action(r,drag.copy);
    if(drag.source && wl_resource_get_version(drag.source)>=3) wl_data_source_send_action(drag.source,drag.copy);
}
static void drag_finish(struct wl_client *c,struct wl_resource *r) {
    (void)c;
    if(r!=drag.offer || !drag.dropped || !drag.accepted || !drag.copy) { wl_resource_post_error(r,WL_DATA_OFFER_ERROR_INVALID_FINISH,"no accepted drop"); return; }
    if(drag.incoming && drag.received) probe_reply('Y');
    if(drag.source && wl_resource_get_version(drag.source)>=3) wl_data_source_send_dnd_finished(drag.source);
    drag_end(0);
}
/* Probe-only, a separate inherited virtserialport. No Session changes. */
enum { PROBE_BYTES=102 };
static struct {
    struct wl_event_source *watch;
    struct wl_listener destroy;
    unsigned sid;
    unsigned char packet[PROBE_BYTES];
    size_t used;
} probe;
static int drag_begin(struct wl_resource *source,struct wl_resource *origin,uint32_t serial) {
    if(drag.incoming || drag.exporting || !keyboard_mode || !source || !((struct text_source *)wl_resource_get_user_data(source))->mime || !((struct text_source *)wl_resource_get_user_data(source))->copy || !pointer_focus || !pressed
       || pointer_focus->s!=origin || !serial || pointer_focus->button_serial!=serial || grab || selection_owner==source) return 0;
    drag_end(1);
    int fds[2]; if(pipe2(fds,O_CLOEXEC)) return 0;
    drag.fd=fds[0]; struct wl_event_loop *loop=wl_display_get_event_loop(display);
    if(fcntl(drag.fd,F_SETFL,O_NONBLOCK)<0 || !(drag.io=wl_event_loop_add_fd(loop,drag.fd,WL_EVENT_READABLE,drag_read,NULL))
       || !(drag.timer=wl_event_loop_add_timer(loop,drag_timeout,NULL)) || wl_event_source_timer_update(drag.timer,2000)<0) {
        close(fds[1]); drag_end(0); return 0;
    }
    drag.source=source; drag.origin=pointer_focus; drag.mime=((struct text_source *)wl_resource_get_user_data(source))->mime;
    if(probe.watch && probe.sid==pointer_focus->id && wl_resource_get_version(source)>=3) {
        drag.exporting=1; drag.pending='T';
    }
    wl_data_source_send_send(source,drag.mime,fds[1]); close(fds[1]); return 1;
}
static void drag_motion(unsigned id,int x,int y) {
    struct shared_surface *p=NULL;
    for(int i=0;i<NSURF;i++) if(windows[i].id==id && windows[i].s && !windows[i].dismissed && x>=0 && y>=0 && x<windows[i].mapped_w && y<windows[i].mapped_h) p=&windows[i];
    if(p!=drag.target) {
        drag_leave(); if(!p) return;
        struct wl_resource *d;
        wl_resource_for_each(d,&selection_devices) if(wl_resource_get_client(d)==wl_resource_get_client(p->s)) {
            if(drag.incoming && wl_resource_get_version(d)<3) continue;
            struct wl_client *c=wl_resource_get_client(d);
            struct wl_resource *offer=wl_resource_create(c,&wl_data_offer_interface,wl_resource_get_version(d),0);
            if(!offer) { wl_client_post_no_memory(c); return; }
            static const struct wl_data_offer_interface ops={.accept=drag_accept,.receive=drag_receive,.destroy=destroy_resource,.finish=drag_finish,.set_actions=drag_actions};
            wl_resource_set_implementation(offer,&ops,NULL,drag_offer_gone);
            drag.target_device=d; drag.target=p; drag.offer=offer;
            wl_data_device_send_data_offer(d,offer); wl_data_offer_send_offer(offer,drag.mime);
            drag.copy=wl_resource_get_version(offer)<3;
            if(!drag.copy) wl_data_offer_send_source_actions(offer,WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);
            wl_data_device_send_enter(d,wl_display_next_serial(display),p->s,wl_fixed_from_int(x+p->input_x),wl_fixed_from_int(y+p->input_y),offer);
            break;
        }
    } else if(p && drag.target_device) wl_data_device_send_motion(drag.target_device,monotonic_ns()/1000000,wl_fixed_from_int(x+p->input_x),wl_fixed_from_int(y+p->input_y));
}
static void drag_release(void) {
    if(!drag.target_device || !drag.ready || !drag.accepted || !drag.copy) { drag_end(1); return; }
    wl_data_device_send_drop(drag.target_device); drag.dropped=1;
    if(drag.source && wl_resource_get_version(drag.source)>=3) wl_data_source_send_dnd_drop_performed(drag.source);
    fprintf(stderr,"M2_DRAG_DROP\n");
}
static void drag_source_gone(struct wl_resource *r) { if(r==drag.source) drag_end(0); }

#include "sclereid-m2-dnd.h"
