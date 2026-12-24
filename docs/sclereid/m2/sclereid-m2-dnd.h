/* Only the dedicated one-window probe inherits fd 4. Fixed packets:
 * opcode, x/y (big-endian u16), length, 96 bytes (zero padded).
 * A short write or EOF disables the port, never retry a partial frame. */
static void probe_close(void) {
    if(probe.watch) {
        wl_event_source_remove(probe.watch);
        probe.watch=NULL;
        close(4);
    }
}
static void probe_destroy(struct wl_listener *listener,void *data) {
    (void)data;
    wl_list_remove(&listener->link);
    probe_close();
}
static void probe_reply(char status) {
    unsigned char out[PROBE_BYTES]={status};
    drag.pending=0;
    if(status=='T') {
        out[5]=drag.len;
        memcpy(out+6,drag.bytes,drag.len);
    }
    if(probe.watch && write(4,out,sizeof out)!=sizeof out) {
        probe_close();
        if(drag.incoming || drag.exporting) drag_end(1);
    }
}
static int probe_target(unsigned x,unsigned y) {
    return key_focus && key_focus->id==probe.sid && key_focus->s && !grab &&
        !key_focus->dismissed && (int)x<key_focus->mapped_w && (int)y<key_focus->mapped_h;
}
static void probe_request(const unsigned char *p) {
    unsigned x=p[1]*256+p[2], y=p[3]*256+p[4], n=p[5];
    if(drag.pending || n>96 || (p[0]!='E' && n)) goto reject;
    for(unsigned i=n;i<96;i++) if(p[6+i]) goto reject;
    switch(p[0]) {
    case 'E': /* defer response until the Wayland destination accepts COPY */
        if(!n || !valid_text(p+6,n) || pressed || drag.source || drag.incoming || !probe_target(x,y)) break;
        drag.incoming=drag.ready=1; drag.pending='E'; drag.mime=utf8_text;
        memcpy(drag.bytes,p+6,n); drag.len=n;
        drag_motion(probe.sid,x,y);
        if(!drag.offer) drag_end(1);
        return;
    case 'M':
        if(!drag.incoming || drag.dropped || !drag.offer || !probe_target(x,y)) break;
        drag_motion(probe.sid,x,y);
        probe_reply(drag.accepted && drag.copy ? 'Y':'N'); return;
    case 'D':
        if(!drag.incoming || drag.dropped || !drag.offer || !probe_target(x,y)) break;
        drag.pending='D'; drag_release(); return; /* finish acknowledges receive */
    case 'C': /* AppKit reports a completed COPY, not merely drag start */
        if(!drag.exporting || !drag.ready || !drag.source || !pressed) break;
        wl_data_source_send_target(drag.source,drag.mime);
        wl_data_source_send_action(drag.source,WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);
        wl_data_source_send_dnd_drop_performed(drag.source);
        wl_data_source_send_dnd_finished(drag.source);
        drag_end(0); probe_reply('Y'); return;
    case 'X':
        if(!drag.incoming && !drag.exporting) break;
        drag_end(1); probe_reply('Y'); return;
    }
reject:
    if(drag.pending) { drag_end(1); return; }
    probe_reply('N');
}
static int probe_input(int fd,uint32_t mask,void *data) {
    (void)mask; (void)data;
    ssize_t n=read(fd,probe.packet+probe.used,PROBE_BYTES-probe.used);
    if(n<0 && (errno==EAGAIN || errno==EINTR)) return 0;
    if(n<=0) {
        probe_close();
        if(drag.incoming || drag.exporting) drag_end(1);
    } else if((probe.used+=(size_t)n)==PROBE_BYTES) {
        probe.used=0; probe_request(probe.packet);
    }
    return 0;
}
static void probe_enable(unsigned id) {
    const char *enabled=getenv("M2_NATIVE_DND");
    if(probe.sid || !enabled || strcmp(enabled,"1")) return;
    probe.sid=id;
    if(fcntl(4,F_SETFL,O_NONBLOCK)<0) return;
    probe.watch=wl_event_loop_add_fd(wl_display_get_event_loop(display),4,WL_EVENT_READABLE,probe_input,NULL);
    if(!probe.watch) { close(4); return; }
    probe.destroy.notify=probe_destroy;
    wl_display_add_destroy_listener(display,&probe.destroy);
    probe_reply('R');
}
