#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef void (*gl_void_fn)(void);
typedef void *(*get_proc_fn)(const char *);
typedef void *(*glx_get_proc_fn)(const unsigned char *);

static gl_void_fn real_glFlush = NULL;
static gl_void_fn real_glFinish = NULL;
static get_proc_fn real_eglGetProcAddress = NULL;
static glx_get_proc_fn real_glXGetProcAddress = NULL;
static glx_get_proc_fn real_glXGetProcAddressARB = NULL;

static int shim_active = 0;
static int logged_once = 0;
static char proc_comm[64] = "";
static pthread_once_t init_once = PTHREAD_ONCE_INIT;

static void write_once_log(void) {
    if (__atomic_exchange_n(&logged_once, 1, __ATOMIC_RELAXED)) return;
    int fd = open("/tmp/wlroots_glfinish_shim.log", O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0666);
    if (fd < 0) return;
    char buf[160];
    int n = snprintf(buf, sizeof(buf), "GLFINISH_ACTIVE pid=%d comm=%s\n", (int)getpid(), proc_comm);
    if (n > 0) {
        if ((size_t)n > sizeof(buf)) n = (int)sizeof(buf);
        ssize_t ignored = write(fd, buf, (size_t)n);
        (void)ignored;
    }
    close(fd);
}

static void init_shim_impl(void) {
    int fd = open("/proc/self/comm", O_RDONLY | O_CLOEXEC);
    if (fd >= 0) {
        ssize_t n = read(fd, proc_comm, sizeof(proc_comm) - 1);
        close(fd);
        if (n > 0) {
            proc_comm[n] = '\0';
            char *nl = strchr(proc_comm, '\n');
            if (nl) *nl = '\0';
        }
    }

    const char *force = getenv("GLFINISH_SHIM_FORCE");
    if (strcmp(proc_comm, "labwc") == 0 ||
        strcmp(proc_comm, "Xwayland") == 0 ||
        (force && force[0] == '1')) {
        shim_active = 1;
    }

    real_glFlush = (gl_void_fn)dlsym(RTLD_NEXT, "glFlush");
    real_glFinish = (gl_void_fn)dlsym(RTLD_NEXT, "glFinish");
    real_eglGetProcAddress = (get_proc_fn)dlsym(RTLD_NEXT, "eglGetProcAddress");
    real_glXGetProcAddress = (glx_get_proc_fn)dlsym(RTLD_NEXT, "glXGetProcAddress");
    real_glXGetProcAddressARB = (glx_get_proc_fn)dlsym(RTLD_NEXT, "glXGetProcAddressARB");
}

static gl_void_fn resolve_finish_lazy(void) {
    gl_void_fn fn = __atomic_load_n(&real_glFinish, __ATOMIC_ACQUIRE);
    if (fn) return fn;
    fn = (gl_void_fn)dlsym(RTLD_NEXT, "glFinish");
    if (!fn && real_eglGetProcAddress) {
        fn = (gl_void_fn)real_eglGetProcAddress("glFinish");
    }
    if (!fn && real_glXGetProcAddress) {
        fn = (gl_void_fn)real_glXGetProcAddress((const unsigned char *)"glFinish");
    }
    if (fn) __atomic_store_n(&real_glFinish, fn, __ATOMIC_RELEASE);
    return fn;
}

static gl_void_fn resolve_flush_lazy(void);

void glFlush(void) {
    pthread_once(&init_once, init_shim_impl);
    if (shim_active) {
        gl_void_fn finish_fn = resolve_finish_lazy();
        if (finish_fn) {
            write_once_log();
            finish_fn();
            return;
        }
    }
    gl_void_fn flush_fn = resolve_flush_lazy();
    if (flush_fn) flush_fn();
}

static gl_void_fn resolve_flush_lazy(void) {
    gl_void_fn fn = __atomic_load_n(&real_glFlush, __ATOMIC_ACQUIRE);
    if (fn && fn != glFlush) return fn;
    fn = (gl_void_fn)dlsym(RTLD_NEXT, "glFlush");
    if ((!fn || fn == glFlush) && real_eglGetProcAddress) {
        fn = (gl_void_fn)real_eglGetProcAddress("glFlush");
    }
    if ((!fn || fn == glFlush) && real_glXGetProcAddress) {
        fn = (gl_void_fn)real_glXGetProcAddress((const unsigned char *)"glFlush");
    }
    if (fn && fn != glFlush) {
        __atomic_store_n(&real_glFlush, fn, __ATOMIC_RELEASE);
        return fn;
    }
    return NULL;
}

void *eglGetProcAddress(const char *procname) {
    pthread_once(&init_once, init_shim_impl);
    if (shim_active && procname && strcmp(procname, "glFlush") == 0) {
        return (void *)glFlush;
    }
    if (!real_eglGetProcAddress) {
        real_eglGetProcAddress = (get_proc_fn)dlsym(RTLD_NEXT, "eglGetProcAddress");
    }
    return real_eglGetProcAddress ? real_eglGetProcAddress(procname) : NULL;
}

void *glXGetProcAddress(const unsigned char *procname) {
    pthread_once(&init_once, init_shim_impl);
    if (shim_active && procname && strcmp((const char *)procname, "glFlush") == 0) {
        return (void *)glFlush;
    }
    if (!real_glXGetProcAddress) {
        real_glXGetProcAddress = (glx_get_proc_fn)dlsym(RTLD_NEXT, "glXGetProcAddress");
    }
    return real_glXGetProcAddress ? real_glXGetProcAddress(procname) : NULL;
}

void *glXGetProcAddressARB(const unsigned char *procname) {
    pthread_once(&init_once, init_shim_impl);
    if (shim_active && procname && strcmp((const char *)procname, "glFlush") == 0) {
        return (void *)glFlush;
    }
    if (!real_glXGetProcAddressARB) {
        real_glXGetProcAddressARB = (glx_get_proc_fn)dlsym(RTLD_NEXT, "glXGetProcAddressARB");
    }
    return real_glXGetProcAddressARB ? real_glXGetProcAddressARB(procname) : NULL;
}
