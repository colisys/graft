// Synthetic single-credit ANIMATION peer; never linked into the compositor.
#undef NDEBUG
#define _GNU_SOURCE
#include <assert.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "wire.h"

#ifndef STATX_ATTR_DAX
#define STATX_ATTR_DAX 0x00200000 /* Linux UAPI; absent in Zig musl headers */
#endif

enum { SIZE = 640*360*4, PAGE = 4096 };
static unsigned char src[SIZE];
static long ns(clockid_t id) {
    struct timespec t;
    assert(!clock_gettime(id,&t));
    return t.tv_sec*1000000000L+t.tv_nsec;
}
static void exchange(int binary, unsigned tick) {
    char buf[128];
    if (binary) {
        assert(!EMIT(animationFrame,AnimationFrame,640,360,tick,0));
    } else {
        int n=snprintf(buf,sizeof buf,"FRAME 640 360 %u 0\n",tick);
        assert(write(1,buf,n)==n);
    }
    Record r={0};
    int used=0;
    while (used < sizeof buf) {
        int n=read(0,buf+used,sizeof buf-used);
        assert(n>0);
        if (binary) {
            for (int i=0;i<n;i++) {
                int rc=m2_feed(buf[i],&r);
                assert(rc>=0);
                if (rc) {
                    assert(i+1==n && r.which_payload==TAG(animationAck));
                    assert(r.payload.animationAck.tick==tick && !r.payload.animationAck.slot);
                    return;
                }
            }
        }
        used+=n;
        if (!binary && buf[used-1]=='\n') {
            char want[64];
            assert(snprintf(want,sizeof want,"ACK %u 0\n",tick)==used && !memcmp(want,buf,used));
            return;
        }
    }
    abort();
}
int main(int argc,char **argv) {
    assert(argc==5);
    int binary=atoi(argv[1]), count=atoi(argv[2]), bytes=atoi(argv[3]), hz=atoi(argv[4]);
    assert(count>0 && bytes<=SIZE && bytes>=-1 && hz>=0);
    int fd=open("/mnt/frame",O_CREAT|O_RDWR,0600);
    assert(fd>=0 && !ftruncate(fd,PAGE+SIZE));
    unsigned char *map=mmap(NULL,PAGE+SIZE,PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);
    assert(map!=MAP_FAILED);
    struct statx sx;
    assert(!statx(fd,"",AT_EMPTY_PATH,STATX_BASIC_STATS,&sx) && (sx.stx_attributes & STATX_ATTR_DAX));
    memset(map,0,PAGE+SIZE);
    memcpy(map,"TRANSPORT-DAX-1!",16);
    pid_t load=0;
    if (bytes==-1) {
        load=fork(); assert(load>=0);
        if (!load) for (;;) __asm__ volatile("pause");
    }
    if (binary) assert(!m2_session_start(1,LANE(ANIMATION)));
    exchange(binary,0); // start gate
    long start=ns(CLOCK_MONOTONIC), cpu=ns(CLOCK_PROCESS_CPUTIME_ID), copy=0;
    for (unsigned i=1;i<=count;i++) {
        if (hz) {
            long deadline=start+(i-1)*1000000000L/hz;
            struct timespec t={deadline/1000000000,deadline%1000000000};
            assert(!clock_nanosleep(CLOCK_MONOTONIC,TIMER_ABSTIME,&t,NULL));
            long due=(ns(CLOCK_MONOTONIC)-start)*hz/1000000000L+1;
            if (due>count) break;
            i=due;
        }
        if (bytes>0) {
            memset(src,i%251,bytes);
            memcpy(src,&i,4);
            if (hz) for (int a=3;a<bytes;a+=4) src[a]=255;
            long a=ns(CLOCK_MONOTONIC);
            memcpy(map+PAGE,src,bytes);
            copy+=ns(CLOCK_MONOTONIC)-a;
        }
        exchange(binary,i);
    }
    cpu=ns(CLOCK_PROCESS_CPUTIME_ID)-cpu;
    long elapsed=ns(CLOCK_MONOTONIC)-start;
    if (load) { assert(!kill(load,SIGKILL)); assert(waitpid(load,NULL,0)==load); }
    if (binary) assert(!EMIT(done,Done,0));
    else assert(write(1,"DONE\n",5)==5);
    fprintf(stderr,"METRICS %ld %ld %ld\n",elapsed,cpu,copy);
    return 0;
}
