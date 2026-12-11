/* Substitute only the measurement loop in a separate transport run. */
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>
#include "scene.h"
static int fd;
static void connect_host(void){struct sockaddr_in a={.sin_family=AF_INET,.sin_port=htons(atoi(getenv("FRAME_PORT")))};a.sin_addr.s_addr=htonl(0x0a000202);fd=socket(AF_INET,SOCK_STREAM,0);assert(!connect(fd,(void*)&a,sizeof(a)));}
static void transfer(unsigned char*p,int w,int seq){size_t left=4*w*w;while(left){ssize_t n=send(fd,p,left,0);assert(n>0);p+=n;left-=n;}unsigned char ack;assert(recv(fd,&ack,1,0)==1&&ack==seq);}
#undef MEASURE
#define MEASURE(frame) do{if(w==256)connect_host();int mode=1; double start=0;for(int seq=1;seq<=158;seq++){if(seq>=9&&(seq-9)%30==0)start=clockms();frame;transfer(pixels,w,seq);if(seq>=38&&(seq-38)%30==0){printf("width=%d seq=%d render_to_ack_ms/frame=%.4f\n",w,seq,(clockms()-start)/30);fflush(stdout);}}}while(0)
/* gl.c includes scene.h; the driver builds against a scratch copy with an include guard. */
#include "gl.c"
