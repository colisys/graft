#include <stdio.h>
#include <stdint.h>
extern void *eglGetDisplay(void*),*eglCreateContext(void*,void*,void*,int*),*eglCreatePbufferSurface(void*,void*,int*); extern int eglInitialize(void*,int*,int*),eglGetError(void),eglChooseConfig(void*,int*,void**,int,int*),eglMakeCurrent(void*,void*,void*,void*);extern const char*glGetString(int);
#include <dlfcn.h>
int main(){void*e=dlopen("/Applications/UTM.app/Contents/Frameworks/EGL.framework/EGL",RTLD_NOW),*g=dlopen("/Applications/UTM.app/Contents/Frameworks/GLESv2.framework/GLESv2",RTLD_NOW);if(!e||!g){puts(dlerror());return 4;}
#define LOAD(n,h) __typeof__(&n) f_##n=dlsym(h,#n);
LOAD(eglGetDisplay,e)
#define eglGetDisplay f_eglGetDisplay
LOAD(eglInitialize,e)
#define eglInitialize f_eglInitialize
LOAD(eglChooseConfig,e)
#define eglChooseConfig f_eglChooseConfig
LOAD(eglGetError,e)
#define eglGetError f_eglGetError
LOAD(eglCreateContext,e)
#define eglCreateContext f_eglCreateContext
LOAD(eglCreatePbufferSurface,e)
#define eglCreatePbufferSurface f_eglCreatePbufferSurface
LOAD(eglMakeCurrent,e)
#define eglMakeCurrent f_eglMakeCurrent
LOAD(glGetString,g)
#define glGetString f_glGetString
void*d=eglGetDisplay(0),*cfg=0;int n=0,a,b;printf("init=%d ",eglInitialize(d,&a,&b)); int ca[]={0x3040,0x40,0x3033,1,0x3038};eglChooseConfig(d,ca,&cfg,1,&n);printf("configs=%d error=%x\n",n,eglGetError()); if(!n)return 1;int cx[]={0x3098,3,0x3038},pa[]={0x3057,8,0x3056,8,0x3038};void*c=eglCreateContext(d,cfg,0,cx),*p=eglCreatePbufferSurface(d,cfg,pa);if(!eglMakeCurrent(d,p,p,c)||!c)return 2;printf("renderer=%s version=%s\n",glGetString(0x1f01),glGetString(0x1f02));}
