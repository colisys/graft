#include <arpa/inet.h>
#include <errno.h>
#include <poll.h>
#include <unistd.h>
#include <pb_decode.h>
#include <pb_encode.h>
#include "wire.h"

enum { LIMIT = 1024, MIN_LIMIT = 128, PROFILE = 2 };
static unsigned generation, limit = LIMIT;
static M2(Lane) active_lane;

static int accepts_command(unsigned tag) {
    switch (active_lane) {
    case LANE(ONESHOT): return tag == TAG(singleAck);
    case LANE(ANIMATION): return tag == TAG(animationAck);
    case LANE(WESTON): return tag == TAG(xdgAck) || tag == TAG(xdgSize) || tag == TAG(xdgClose);
    case LANE(SHARED): case LANE(POPUP): case LANE(KEYBOARD):
        switch (tag) {
        case TAG(stop): case TAG(surfaceAck): case TAG(motion): case TAG(blur):
        case TAG(key): case TAG(resize): case TAG(close): return 1;
        case TAG(legacyButton): case TAG(axis): return active_lane != LANE(KEYBOARD);
        case TAG(workArea): case TAG(rightDown): case TAG(rightUp): return active_lane != LANE(SHARED);
        case TAG(focus): case TAG(leftButton): case TAG(pointerButton): case TAG(scroll):
        case TAG(clipboardRead): case TAG(clipboardImport): return active_lane == LANE(KEYBOARD);
        default: return 0;
        }
    default: return 0;
    }
}
static uint8_t body[LIMIT];
static unsigned used, length;

static int transfer(int sending, void *buffer, size_t size) {
    unsigned char *p = buffer;
    int fd = sending ? STDOUT_FILENO : STDIN_FILENO;
    while (size) {
        ssize_t n = sending ? write(fd,p,size) : read(fd,p,size);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && errno == EAGAIN) {
            struct pollfd wait = {fd, sending ? POLLOUT : POLLIN, 0};
            int rc; do rc=poll(&wait,1,10000); while(rc<0 && errno==EINTR);
            if(rc>0) continue;
        }
        if (n <= 0) return -1;
        p += n; size -= (size_t)n;
    }
    return 0;
}
int m2_write(Record r) {
    uint8_t frame[4+LIMIT]; r.generation=generation;
    pb_ostream_t out=pb_ostream_from_buffer(frame+4,limit);
    if (!pb_encode(&out,M2(Session_fields),&r)) return -1;
    uint32_t prefix=htonl(out.bytes_written); memcpy(frame,&prefix,4);
    return transfer(1,frame,4+out.bytes_written);
}
void m2_fault(M2(Fault) reason) { if(generation) (void)EMIT(error,Error,reason); }
int m2_partial(void) { return used != 0; }
int m2_feed(unsigned char byte, Record *r) {
    if (used<4) {
        length=(length<<8)|byte;
        if (++used==4 && (!length || length>limit)) return -1;
        return 0;
    }
    body[used++-4]=byte;
    if(used!=4+length) return 0;
    pb_istream_t in=pb_istream_from_buffer(body,length);
    used=length=0;
    if(!pb_decode(&in,M2(Session_fields),r) || !accepts_command(r->which_payload) ||
       !r->generation || r->generation>generation) return -1;
    return r->generation==generation;
}
int m2_session_start(unsigned gen, M2(Lane) lane) {
    if(!gen || gen>65535 || lane<LANE(SHARED) || lane>LANE(POPUP)) return -1;
    active_lane=lane;
    if(EMIT(hello,Hello,2,gen,PROFILE,M2(PixelFormat_BGRA8888),LIMIT,lane)) return -1;
    uint32_t prefix;
    if(transfer(0,&prefix,4)) return -1;
    unsigned size=ntohl(prefix);
    if(!size || size>LIMIT || transfer(0,body,size)) return -1;
    Record r={0}; pb_istream_t in=pb_istream_from_buffer(body,size);
    if(!pb_decode(&in,M2(Session_fields),&r) || r.generation || r.which_payload!=TAG(ready)) return -1;
    M2(Ready) v=r.payload.ready;
    if(v.major!=2 || v.generation!=gen || v.selected_capabilities!=PROFILE || v.format!=M2(PixelFormat_BGRA8888) || v.lane!=lane || v.max_message_bytes<MIN_LIMIT || v.max_message_bytes>LIMIT) return -1;
    limit=v.max_message_bytes; generation=gen; return 0;
}
