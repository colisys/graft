#include "scene.h"
#ifdef __APPLE__
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>
#include <OpenGL/CGLRenderers.h>
#define VERSION "#version 150\n"
#else
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#define VERSION "#version 300 es\nprecision highp float;\n"
#endif
static GLuint shader(GLenum kind,const char *src){GLuint s=glCreateShader(kind);glShaderSource(s,1,&src,0);glCompileShader(s);GLint ok;glGetShaderiv(s,GL_COMPILE_STATUS,&ok);assert(ok);return s;}
int main(void){
#ifdef __APPLE__
    CGLPixelFormatAttribute attrs[]={kCGLPFARendererID,(CGLPixelFormatAttribute)kCGLRendererGenericFloatID,kCGLPFAOpenGLProfile,(CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,0};CGLPixelFormatObj fmt;GLint nf;CGLContextObj ctx;assert(!CGLChoosePixelFormat(attrs,&fmt,&nf)&&nf);assert(!CGLCreateContext(fmt,0,&ctx));assert(!CGLSetCurrentContext(ctx));
#else
    EGLDisplay d=eglGetDisplay(EGL_DEFAULT_DISPLAY);assert(eglInitialize(d,0,0));EGLConfig cfg;EGLint num,attrs[]={EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_RENDERABLE_TYPE,EGL_OPENGL_ES3_BIT,EGL_NONE},ctxattr[]={EGL_CONTEXT_CLIENT_VERSION,3,EGL_NONE};assert(eglChooseConfig(d,attrs,&cfg,1,&num)&&num);EGLContext ctx=eglCreateContext(d,cfg,EGL_NO_CONTEXT,ctxattr);assert(eglMakeCurrent(d,EGL_NO_SURFACE,EGL_NO_SURFACE,ctx));
#endif
    printf("renderer=%s version=%s\n",glGetString(GL_RENDERER),glGetString(GL_VERSION));generate();GLuint pg=glCreateProgram();glAttachShader(pg,shader(GL_VERTEX_SHADER,VERSION "in vec3 p,n;out vec3 v;void main(){gl_Position=vec4(p.xy,2.0*p.z-1.0,1.0);v=n;}"));glAttachShader(pg,shader(GL_FRAGMENT_SHADER,VERSION "in vec3 v;out vec4 c;void main(){float l=0.2+0.8*max(0.0,dot(normalize(v),vec3(0.36,0.48,0.8)));c=vec4(l,l*0.6,l*0.3,1.0);}"));glBindAttribLocation(pg,0,"p");glBindAttribLocation(pg,1,"n");glLinkProgram(pg);GLint ok;glGetProgramiv(pg,GL_LINK_STATUS,&ok);assert(ok);glUseProgram(pg);
    GLuint vao,b,f,rb[2];glGenVertexArrays(1,&vao);glBindVertexArray(vao);glGenBuffers(1,&b);glBindBuffer(GL_ARRAY_BUFFER,b);glBufferData(GL_ARRAY_BUFFER,sizeof(mesh),mesh,GL_STATIC_DRAW);for(int i=0;i<2;i++){glEnableVertexAttribArray(i);glVertexAttribPointer(i,3,GL_FLOAT,0,sizeof(Vertex),(void*)(intptr_t)(12*i));}glGenFramebuffers(1,&f);glBindFramebuffer(GL_FRAMEBUFFER,f);glGenRenderbuffers(2,rb);glClearColor(0,0,0,1);glEnable(GL_DEPTH_TEST);glDisable(GL_DITHER);
    for(int w=256;w<=512;w*=2){unsigned char *pixels=malloc(w*w*4);for(int i=0;i<2;i++){glBindRenderbuffer(GL_RENDERBUFFER,rb[i]);glRenderbufferStorage(GL_RENDERBUFFER,i?GL_DEPTH_COMPONENT32F:GL_RGBA8,w,w);glFramebufferRenderbuffer(GL_FRAMEBUFFER,i?GL_DEPTH_ATTACHMENT:GL_COLOR_ATTACHMENT0,GL_RENDERBUFFER,rb[i]);}assert(glCheckFramebufferStatus(GL_FRAMEBUFFER)==GL_FRAMEBUFFER_COMPLETE);glViewport(0,0,w,w);
        MEASURE({glClear(GL_COLOR_BUFFER_BIT|GL_DEPTH_BUFFER_BIT);glDrawArrays(GL_TRIANGLES,0,count);if(mode)glReadPixels(0,0,w,w,GL_RGBA,GL_UNSIGNED_BYTE,pixels);glFinish();});assert(!glGetError());check(pixels,w);free(pixels);}
}
