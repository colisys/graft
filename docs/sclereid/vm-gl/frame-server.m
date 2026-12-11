// Compile against the existing AppKit endpoint without running Metal.
#define main unusedMetalMain
#include "../scene/window.m"
#undef main
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>
int main(void){@autoreleasepool{int s=socket(AF_INET,SOCK_STREAM,0);struct sockaddr_in a={.sin_family=AF_INET,.sin_addr.s_addr=htonl(INADDR_LOOPBACK)};assert(!bind(s,(void*)&a,sizeof(a))&&!listen(s,1));socklen_t len=sizeof(a);assert(!getsockname(s,(void*)&a,&len));printf("PORT=%d\n",ntohs(a.sin_port));fflush(stdout);int c=accept(s,NULL,NULL);assert(c>=0);close(s);[NSApplication sharedApplication];for(int w=256;w<=512;w*=2){unsigned char*p=malloc(4*w*w);__block unsigned char seq=0;visible(w,p,^(int mode){if(seq)assert(send(c,&seq,1,0)==1);seq++;assert(recv(c,p,4*w*w,MSG_WAITALL)==4*w*w);});assert(send(c,&seq,1,0)==1);free(p);}close(c);}return 0;}
