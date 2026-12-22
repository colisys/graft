#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dlfcn.h>

#define FN(t,n,...) t (*n)(__VA_ARGS__)=dlsym(lib,#n); if(!n){puts(dlerror());return 1;}
static void *pop;
static void *win;
static void *content;
typedef struct { int x,y,width,height; } Rect;
static void (*pointing)(void*,const Rect*);
static void (*show_popover)(void*);
static int (*gw)(void*);
static int (*gh)(void*);
static int (*child_visible)(void*);
static int (*visible)(void*);
static int (*mapped)(void*);
static void *(*first_child)(void*);
static void *(*next_sibling)(void*);
static int (*bounds)(void*,void*,float*);
static void (*native_xform)(void*,double*,double*);
static const char *(*type_name)(void*);
static const char *(*label_text)(void*);
static int (*get_int)(void*,const char*);
static void (*set_prop)(void*,const char*,...);
static unsigned (*timeout_add)(unsigned,void*,void*);
static unsigned long (*signal_connect)(void*,const char*,void(*)(void),void*,void*,int);
static int debug_layout;
static int watcher_started;
static void *seen_pops[16];
static int seen_count;

static void press(void *gesture,int n,double x,double y,void *ignored) {
    (void)gesture;(void)n;(void)ignored;
    Rect r={(int)x,(int)y,1,1};
    fprintf(stderr,"G4_ANCHOR %d %d 1 1\n",r.x,r.y);
    pointing(pop,&r); show_popover(pop);
}
static void activated(void*a,void*b,void*c){(void)a;(void)b;(void)c;fprintf(stderr,"G4_ACTIVATED\n");}
static void closed(void*p,void*c){(void)p;(void)c;fprintf(stderr,"G4_DISMISSED\n");}

static void dump_tree(void *w, void *root, int depth) {
    if (!w || depth > 12) return;
    const char *t = type_name ? type_name(w) : "?";
    int ww = gw ? gw(w) : -1, hh = gh ? gh(w) : -1;
    float r[4] = {0,0,0,0};
    int ok = bounds ? bounds(w, root, r) : 0;
    const char *txt = "";
    if (label_text && t && !strcmp(t, "GtkLabel")) {
        const char *s = label_text(w);
        if (s) txt = s;
    }
    fprintf(stderr, "G4_T %d %s %dx%d @%d,%d %dx%d cv=%d v=%d m=%d%s%s\n",
            depth, t ? t : "?", ww, hh,
            ok ? (int)r[0] : -999, ok ? (int)r[1] : -999,
            ok ? (int)r[2] : -999, ok ? (int)r[3] : -999,
            child_visible ? child_visible(w) : -1,
            visible ? visible(w) : -1,
            mapped ? mapped(w) : -1,
            txt[0] ? " text=" : "", txt);
    for (void *c = first_child ? first_child(w) : NULL; c; c = next_sibling ? next_sibling(c) : NULL)
        dump_tree(c, root, depth + 1);
}

static void dump_all(void) {
    if (!debug_layout) return;
    fprintf(stderr, "G4_DUMP_BEGIN\n");
    for (int i = 0; i < seen_count; i++) {
        void *p = seen_pops[i];
        const char *t = type_name ? type_name(p) : "?";
        int ww = gw ? gw(p) : -1, hh = gh ? gh(p) : -1;
        int sub = -1;
        if (get_int) { sub = 0; /* property read below via g_object_get is string */ }
        (void)sub;
        fprintf(stderr, "G4_POP %p %s %dx%d\n", p, t ? t : "?", ww, hh);
        dump_tree(p, p, 1);
    }
    fprintf(stderr, "G4_DUMP_END\n");
}

static int nested_popover(void *w) {
    const char *t = type_name ? type_name(w) : NULL;
    return t && (!strcmp(t, "GtkPopoverMenu") || !strcmp(t, "GtkPopover"));
}

/* Locate labels inside a specific popover target (surface coordinates). */
static void locate_tree(void *w, void *root, double sx, double sy) {
    if (!w) return;
    const char *t = type_name ? type_name(w) : NULL;
    if (mapped && mapped(w) && child_visible && child_visible(w) && t && label_text && bounds && !strcmp(t, "GtkLabel")) {
        const char *s = label_text(w);
        float r[4];
        if (s && (!strcmp(s, "Choose") || !strcmp(s, "More")) && bounds(w, root, r))
            fprintf(stderr, "G4_LEAF %s %d %d %d %d\n", s,
                    (int)(r[0] + sx), (int)(r[1] + sy), (int)r[2], (int)r[3]);
    }
    for (void *c = first_child ? first_child(w) : NULL; c; c = next_sibling ? next_sibling(c) : NULL) {
        if (nested_popover(c)) continue;
        locate_tree(c, root, sx, sy);
    }
}

static void locate_all(void) {
    for (int i = 0; i < seen_count; i++) {
        double sx = 0, sy = 0;
        if (native_xform) native_xform(seen_pops[i], &sx, &sy);
        locate_tree(seen_pops[i], seen_pops[i], sx + 0.0, sy + 0.0);
    }
}

static void locate_all(void);
static int located(void *p);
static int settled(void *p) { (void)p; located(NULL); fprintf(stderr, "G4_SETTLED\n"); return 0; }
static int located(void *p) { (void)p; locate_all(); if (debug_layout) dump_all(); return 0; }
static void popped(void *p) {
    fprintf(stderr, "G4_POP_MAP %p\n", p);
    if (timeout_add) {
        timeout_add(80, (void*)located, p);
        timeout_add(320, (void*)located, p);
        timeout_add(800, (void*)located, p);
        timeout_add(1500, (void*)located, p);
        timeout_add(1700, (void*)settled, p);
    }
}

static void find_pops(void *w, int depth) {
    if (!w || depth > 12) return;
    const char *t = type_name ? type_name(w) : NULL;
    if (t && !strcmp(t, "GtkPopoverMenu")) {
        int found = 0;
        for (int i = 0; i < seen_count; i++) if (seen_pops[i] == w) found = 1;
        if (!found && seen_count < 16) {
            seen_pops[seen_count++] = w;
            fprintf(stderr, "G4_NEWPOP %p\n", w);
            if (signal_connect) signal_connect(w, "map", (void(*)(void))popped, NULL, NULL, 0);
        }
    }
    for (void *c = first_child ? first_child(w) : NULL; c; c = next_sibling ? next_sibling(c) : NULL)
        find_pops(c, depth + 1);
}

static int watch(void *d) {
    (void)d;
    find_pops(win, 0);
    return 1;
}

static void start_watch(void) {
    if (watcher_started || !timeout_add) return;
    watcher_started = 1;
    timeout_add(60, (void*)watch, NULL);
}

static void page(void*p,void*b,void*c){
    (void)b;(void)c;
    char *name=NULL;
    void (*get)(void*,const char*,...)=dlsym(RTLD_DEFAULT,"g_object_get");
    if(get){get(p,"visible-submenu",&name,NULL); if(name){ fprintf(stderr,"G4_PAGE %s\n",name); free(name); if(timeout_add){ timeout_add(80,(void*)located,p); timeout_add(300,(void*)located,p); timeout_add(800,(void*)located,p); timeout_add(1500,(void*)located,p); timeout_add(1700,(void*)settled,p); } find_pops(win,0); }}
}

int main(void){
    setenv("GDK_BACKEND","wayland",1);
    setenv("GSK_RENDERER","cairo",1);
    setenv("GTK_A11Y","none",1);
    void *lib=dlopen("libgtk-4.so.1",RTLD_NOW|RTLD_GLOBAL);
    if(!lib){puts(dlerror());return 1;}
    FN(unsigned,gtk_get_major_version,void);
    FN(unsigned,gtk_get_minor_version,void);
    FN(unsigned,gtk_get_micro_version,void);
    fprintf(stderr,"GTK_RUNTIME %u.%u.%u\n",gtk_get_major_version(),gtk_get_minor_version(),gtk_get_micro_version());
    FN(int,gtk_init_check,void);
    if(!gtk_init_check()){puts("gtk_init_check failed");return 2;}
    gw=dlsym(RTLD_DEFAULT,"gtk_widget_get_width");
    gh=dlsym(RTLD_DEFAULT,"gtk_widget_get_height");
    child_visible=dlsym(RTLD_DEFAULT,"gtk_widget_get_child_visible");
    visible=dlsym(RTLD_DEFAULT,"gtk_widget_get_visible");
    mapped=dlsym(RTLD_DEFAULT,"gtk_widget_get_mapped");
    first_child=dlsym(RTLD_DEFAULT,"gtk_widget_get_first_child");
    next_sibling=dlsym(RTLD_DEFAULT,"gtk_widget_get_next_sibling");
    bounds=dlsym(RTLD_DEFAULT,"gtk_widget_compute_bounds");
    native_xform=dlsym(RTLD_DEFAULT,"gtk_native_get_surface_transform");
    type_name=dlsym(RTLD_DEFAULT,"g_type_name_from_instance");
    label_text=dlsym(RTLD_DEFAULT,"gtk_label_get_text");
    timeout_add=dlsym(RTLD_DEFAULT,"g_timeout_add");
    signal_connect=dlsym(RTLD_DEFAULT,"g_signal_connect_data");
    set_prop=dlsym(RTLD_DEFAULT,"g_object_set");
    debug_layout = getenv("G4_DEBUG_LAYOUT") != NULL;
    if(getenv("G4_NO_ANIM")){
        void *(*settings)(void)=dlsym(lib,"gtk_settings_get_default");
        if(settings && set_prop){ void *st=settings(); if(st) set_prop(st,"gtk-enable-animations",0,NULL); fprintf(stderr,"G4_ANIM 0\n"); }
    }
    FN(void*,gtk_window_new,void);
    FN(void*,gtk_header_bar_new,void);
    FN(void,gtk_window_set_titlebar,void*,void*);
    FN(void,gtk_window_set_title,void*,const char*);
    FN(void*,gtk_drawing_area_new,void);
    FN(void*,gtk_box_new,int,int);
    FN(void,gtk_box_append,void*,void*);
    FN(void,gtk_widget_set_size_request,void*,int,int);
    FN(void,gtk_window_set_child,void*,void*);
    FN(void,gtk_window_present,void*);
    FN(void*,gtk_window_get_toplevels,void);
    FN(unsigned,g_list_model_get_n_items,void*);
    FN(int,g_main_context_iteration,void*,int);
    void *outer;
    win=gtk_window_new(); content=gtk_drawing_area_new(); outer=gtk_box_new(1,0);
    gtk_widget_set_size_request(outer,128,96);
    gtk_widget_set_size_request(content,128,96);
    gtk_box_append(outer,content);
    gtk_window_set_title(win,"GTK4 menu test");
    if(getenv("M2_GTK_HEADERBAR")) gtk_window_set_titlebar(win,gtk_header_bar_new());
    gtk_window_set_child(win,outer);
    FN(void*,g_menu_new,void);
    FN(void,g_menu_append,void*,const char*,const char*);
    FN(void,g_menu_append_submenu,void*,const char*,void*);
    FN(void*,gtk_popover_menu_new_from_model_full,void*,int);
    FN(void*,g_simple_action_group_new,void);
    FN(void*,g_simple_action_new,const char*,void*);
    FN(void,g_action_map_add_action,void*,void*);
    FN(void,gtk_widget_insert_action_group,void*,const char*,void*);
    FN(unsigned long,g_signal_connect_data,void*,const char*,void(*)(void),void*,void*,int);
    FN(void,gtk_widget_set_parent,void*,void*);
    FN(void*,gtk_gesture_click_new,void);
    FN(void,gtk_gesture_single_set_button,void*,unsigned);
    FN(void,gtk_widget_add_controller,void*,void*);
    pointing=dlsym(lib,"gtk_popover_set_pointing_to");
    show_popover=dlsym(lib,"gtk_popover_popup");
    if(!pointing || !show_popover){puts(dlerror());return 1;}
    int nested=getenv("G4_NESTED") && strcmp(getenv("G4_NESTED"),"0");
    fprintf(stderr,"G4_MODE %s\n",nested?"nested":"slide");
    void *m=g_menu_new(), *sub=g_menu_new();
    g_menu_append(sub,"Choose","probe.choose");
    g_menu_append_submenu(m,"More",sub);
    pop=gtk_popover_menu_new_from_model_full(m, nested ? 1 : 0);
    gtk_widget_set_parent(pop,outer);
    void *ag=g_simple_action_group_new(), *a=g_simple_action_new("choose",NULL);
    g_signal_connect_data(a,"activate",(void(*)(void))activated,NULL,NULL,0);
    g_action_map_add_action(ag,a);
    gtk_widget_insert_action_group(win,"probe",ag);
    g_signal_connect_data(pop,"closed",(void(*)(void))closed,NULL,NULL,0);
    g_signal_connect_data(pop,"notify::visible-submenu",(void(*)(void))page,NULL,NULL,0);
    void *g=gtk_gesture_click_new();
    gtk_gesture_single_set_button(g,3);
    g_signal_connect_data(g,"pressed",(void(*)(void))press,NULL,NULL,0);
    gtk_widget_add_controller(content,g);
    gtk_window_present(win);
    find_pops(win,0);
    if(timeout_add) timeout_add(80,(void*)located,pop);
    start_watch();
    while(g_list_model_get_n_items(gtk_window_get_toplevels())) g_main_context_iteration(NULL,1);
    return 0;
}
