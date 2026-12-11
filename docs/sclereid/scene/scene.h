#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

typedef struct { float p[3], n[3]; } Vertex;
static Vertex mesh[9*16*24*6];
static int count;
static Vertex point(int k,int i,int j) {
    double a=i*M_PI/16,b=j*M_PI/12;
    float x=sin(a)*cos(b), y=cos(a), z=sin(a)*sin(b);
    return (Vertex){{(k%3-1)*.60f+.28f*x,(k/3-1)*.60f+.28f*y,.5f-.3f*z},{x,y,z}};
}
static void generate(void) {
    int di[]={0,1,1,0,1,0},dj[]={0,0,1,0,1,1};
    for(int k=0;k<9;k++)for(int i=0;i<16;i++)for(int j=0;j<24;j++)for(int t=0;t<6;t++)mesh[count++]=point(k,i+di[t],j+dj[t]);
}
static double clockms(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1000.+t.tv_nsec*1e-6;}
static void check(unsigned char *p,int w){
    long lit=0,sum=0;for(int i=0;i<w*w;i++){lit+=p[4*i]>0;sum+=p[4*i];assert(p[4*i+3]==255);}
    printf("image width=%d lit=%ld red_sum=%ld\n",w,lit,sum);assert(lit>w*w*.5 && lit<w*w*.6 && sum>lit*60);
}
#define MEASURE(frame) for(int mode=0;mode<2;mode++){for(int i=0;i<8;i++){frame;} for(int r=0;r<5;r++){double start=clockms();for(int i=0;i<30;i++){frame;}printf("width=%d read=%d repeat=%d ms/frame=%.4f\n",w,mode,r,(clockms()-start)/30);fflush(stdout);}}
