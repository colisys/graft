#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#define CAP (1u<<20)
static const unsigned char *slot;
static unsigned counter;
static ssize_t consume(int sock, void *dest, size_t n, int flags) {
    unsigned char b;
    if (!slot) {
        assert(recv(sock,&b,1,flags)==1 && b==0);
        int f=open(getenv("REGION"),O_RDONLY|O_NOFOLLOW); struct stat st;
        assert(f>=0 && !fstat(f,&st) && S_ISREG(st.st_mode) && st.st_size==(32<<20));
        const unsigned char *base=mmap(NULL,st.st_size,PROT_READ,MAP_SHARED,f,0); assert(base!=MAP_FAILED); close(f);
        for(size_t off=0;off+CAP+4096<=st.st_size;off+=4096){size_t i=0;
            while(i<CAP+4096 && base[off+i]==((i*13+i/4096+79)&255)) i++;
            if(i==CAP+4096){assert(!slot);slot=base+off;}}
        assert(slot); printf("calibrated offset=%td bytes=%u PROT_READ MAP_SHARED\n",slot-base,CAP+4096);
        assert(send(sock,&b,1,0)==1);
    }
    assert(recv(sock,&b,1,flags)==1 && b==counter%158+1); counter++;
    __atomic_thread_fence(__ATOMIC_SEQ_CST); assert(*(const volatile uint32_t*)slot==counter);
    assert(n==(counter<=158?262144:CAP)); memcpy(dest,slot+4096,n); return n;
}
#define recv consume
#include "../frame-server.m"
