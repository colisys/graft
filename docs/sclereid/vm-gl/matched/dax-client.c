#define _GNU_SOURCE
#include <assert.h>
#include <fcntl.h>
#include <linux/stat.h>
#include <sys/syscall.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>
#include <string.h>
#define CAP (1u<<20)
static unsigned char *slot;
static unsigned counter;
// Substitute the payload send only. The original client still blocks on its ACK.
static ssize_t publish(int sock, const void *pixels, size_t n, int flags) {
    if (!slot) {
        int f=open("/mnt/frame",O_CREAT|O_EXCL|O_RDWR,0600); assert(f>=0 && !ftruncate(f,CAP+4096));
        struct statx st={0}; assert(!syscall(SYS_statx,f,"",AT_EMPTY_PATH,STATX_BASIC_STATS,&st));
        assert(st.stx_attributes & st.stx_attributes_mask & STATX_ATTR_DAX);
        slot=mmap(NULL,CAP+4096,PROT_READ|PROT_WRITE,MAP_SHARED,f,0); assert(slot!=MAP_FAILED); close(f);
        for(size_t i=0;i<CAP+4096;i++) slot[i]=(i*13+i/4096+79)&255;
        __atomic_thread_fence(__ATOMIC_SEQ_CST);
        unsigned char b=0; assert(send(sock,&b,1,0)==1 && recv(sock,&b,1,0)==1 && b==0);
        puts("STATX_ATTR_DAX=1 mask=1 MAP_SHARED calibrated");
    }
    unsigned char seq=counter++%158+1;
    assert(n==(counter<=158?262144:CAP)); memcpy(slot+4096,pixels,n);
    *(volatile uint32_t*)slot=counter; __atomic_thread_fence(__ATOMIC_SEQ_CST);
    assert(send(sock,&seq,1,flags)==1); return n;
}
#define send publish
#include "frame-client.c"
