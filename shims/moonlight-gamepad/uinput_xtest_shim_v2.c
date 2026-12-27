#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <stdint.h>
#include <errno.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <pthread.h>
#include <sys/time.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <linux/uinput.h>
#include <linux/input.h>
#include <linux/close_range.h>
#include <X11/Xlib.h>
#include <X11/keysym.h>
#include <X11/extensions/XTest.h>

#include "mgp_proto.h"

#define MAX_DEV 64
#define MAX_CLIENTS 32
#define UI_GET_VERSION_IO 0x8004552dL
#define UINPUT_ABS_CNT 64

struct uinput_user_dev_shim {
    char name[80];
    struct input_id id;
    __u32 ff_effects_max;
    __s32 absmax[UINPUT_ABS_CNT];
    __s32 absmin[UINPUT_ABS_CNT];
    __s32 absfuzz[UINPUT_ABS_CNT];
    __s32 absflat[UINPUT_ABS_CNT];
};

typedef int (*open_fn)(const char *, int, ...);
typedef int (*openat_fn)(int, const char *, int, ...);
typedef int (*access_fn)(const char *, int);
typedef int (*faccessat_fn)(int, const char *, int, int);
typedef int (*ioctl_fn)(int, unsigned long, ...);
typedef ssize_t (*write_fn)(int, const void *, size_t);
typedef int (*close_fn)(int);

static open_fn real_open, real_open64;
static openat_fn real_openat, real_openat64;
static access_fn real_access;
static faccessat_fn real_faccessat;
static ioctl_fn real_ioctl;
static write_fn real_write;
static close_fn real_close;

static pthread_once_t real_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t dev_mtx = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t x11_mtx = PTHREAD_MUTEX_INITIALIZER;

static Display *dpy = NULL;

struct uidev {
    int used;
    int fd;
    int write_end;
    int created;
    int is_gamepad;
    int has_kbd_keys;
    int has_mouse_btns;
    int has_gamepad_btns;
    int has_gamepad_axes;
    char name[80];
    struct input_id id;
    uint8_t ev_bits[MGP_EV_BYTES];
    uint8_t key_bits[MGP_KEY_BYTES];
    uint8_t abs_bits[MGP_ABS_BYTES];
    struct input_absinfo absinfo[ABS_CNT];
    int has_absinfo[ABS_CNT];
    int cur_x, cur_y;
};

static struct uidev devs[MAX_DEV];

static pthread_mutex_t gp_mtx = PTHREAD_MUTEX_INITIALIZER;
static int gp_active = 0;
static int gp_owner_fd = -1;
static int gp_srv_fd = -1;
static int gp_clients[MAX_CLIENTS];
static pthread_t gp_accept_tid;
static int gp_accept_running = 0;
static struct mgp_shm *gp_shm = NULL;

__attribute__((constructor))
static void shim_ctor(void) {
    XInitThreads();
}

static void shim_log(const char *fmt, ...) {
    if (!real_open) return;
    int fd = real_open("/tmp/uinput_shim_v2.log", O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0666);
    if (fd < 0) return;
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n > 0 && real_write) {
        if ((size_t)n > sizeof(buf)) n = (int)sizeof(buf);
        if (real_write(fd, buf, (size_t)n) < 0) {}
    }
    if (real_close) real_close(fd);
}

static void init_real_impl(void) {
    real_open      = (open_fn)dlsym(RTLD_NEXT, "open");
    real_open64    = (open_fn)dlsym(RTLD_NEXT, "open64");
    real_openat    = (openat_fn)dlsym(RTLD_NEXT, "openat");
    real_openat64  = (openat_fn)dlsym(RTLD_NEXT, "openat64");
    real_access    = (access_fn)dlsym(RTLD_NEXT, "access");
    real_faccessat = (faccessat_fn)dlsym(RTLD_NEXT, "faccessat");
    real_ioctl     = (ioctl_fn)dlsym(RTLD_NEXT, "ioctl");
    real_write     = (write_fn)dlsym(RTLD_NEXT, "write");
    real_close     = (close_fn)dlsym(RTLD_NEXT, "close");
    if (!real_open64) real_open64 = real_open;
    if (!real_openat64) real_openat64 = real_openat;
    for (int i = 0; i < MAX_CLIENTS; i++) gp_clients[i] = -1;
}

static void init_real(void) { pthread_once(&real_once, init_real_impl); }

static int is_uinput_path(const char *path) {
    return path && strcmp(path, "/dev/uinput") == 0;
}

static int classify_is_gamepad(const struct uidev *d) {
    /* Regras explicitas por nome primeiro: teclado/mouse/touch NUNCA sao gamepad */
    if (d->name[0]) {
        if (strcasestr(d->name, "keyboard") != NULL ||
            strcasestr(d->name, "mouse") != NULL ||
            strcasestr(d->name, "touch") != NULL ||
            strcasestr(d->name, "trackpad") != NULL ||
            strcasestr(d->name, "pen") != NULL ||
            strcasestr(d->name, "tablet") != NULL) {
            return 0;
        }
        if (strcasestr(d->name, "xbox") != NULL ||
            strcasestr(d->name, "x-box") != NULL ||
            strcasestr(d->name, "gamepad") != NULL ||
            strcasestr(d->name, "controller") != NULL ||
            strcasestr(d->name, "8bitdo") != NULL ||
            strcasestr(d->name, "dualshock") != NULL ||
            strcasestr(d->name, "dualsense") != NULL) {
            return 1;
        }
    }
    if (d->has_kbd_keys || d->has_mouse_btns) return 0;
    if (d->has_gamepad_btns && d->has_gamepad_axes) return 1;
    if (d->has_gamepad_btns) return 1;
    return 0;
}

static Display *get_dpy_locked(void) {
    if (!dpy) {
        const char *disp = getenv("DISPLAY");
        if (!disp || !disp[0]) disp = ":21";
        dpy = XOpenDisplay(disp);
        shim_log("XOpenDisplay('%s') -> %p\n", disp, (void *)dpy);
    }
    return dpy;
}

static struct uidev *find_dev_locked(int fd) {
    if (fd < 0) return NULL;
    for (int i = 0; i < MAX_DEV; i++) {
        if (devs[i].used && devs[i].fd == fd) return &devs[i];
    }
    return NULL;
}

static int alloc_uinput_fd(void) {
    int pfd[2];
    if (pipe2(pfd, O_NONBLOCK | O_CLOEXEC) != 0) return -1;
    pthread_mutex_lock(&dev_mtx);
    for (int i = 0; i < MAX_DEV; i++) {
        if (!devs[i].used) {
            memset(&devs[i], 0, sizeof(devs[i]));
            devs[i].used = 1;
            devs[i].fd = pfd[0];
            devs[i].write_end = pfd[1];
            pthread_mutex_unlock(&dev_mtx);
            return pfd[0];
        }
    }
    pthread_mutex_unlock(&dev_mtx);
    real_close(pfd[0]);
    real_close(pfd[1]);
    errno = EMFILE;
    return -1;
}

static void *gp_accept_loop(void *arg) {
    (void)arg;
    while (1) {
        pthread_mutex_lock(&gp_mtx);
        int srv = gp_srv_fd;
        int run = gp_accept_running;
        pthread_mutex_unlock(&gp_mtx);
        if (!run || srv < 0) break;

        int cfd = accept4(srv, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
        if (cfd < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) { usleep(10000); continue; }
            break;
        }
        pthread_mutex_lock(&gp_mtx);
        int placed = 0;
        for (int i = 0; i < MAX_CLIENTS; i++) {
            if (gp_clients[i] < 0) { gp_clients[i] = cfd; placed = 1; break; }
        }
        pthread_mutex_unlock(&gp_mtx);
        if (!placed) real_close(cfd);
    }
    return NULL;
}

static void gp_ensure_server_ready_locked(void) {
    if (!gp_shm) {
        int sfd = real_open(MGP_SHM_PATH, O_RDWR | O_CREAT | O_CLOEXEC, 0666);
        if (sfd >= 0) {
            fchmod(sfd, 0666);
            if (ftruncate(sfd, sizeof(struct mgp_shm)) == 0) {
                void *p = mmap(NULL, sizeof(struct mgp_shm), PROT_READ | PROT_WRITE, MAP_SHARED, sfd, 0);
                if (p != MAP_FAILED) gp_shm = (struct mgp_shm *)p;
            }
            real_close(sfd);
        }
        if (gp_shm && gp_shm->magic != MGP_MAGIC) {
            memset(gp_shm, 0, sizeof(*gp_shm));
            mgp_init_x360_defaults(gp_shm);
        }
        if (gp_shm) gp_shm->connected = 1;
    }

    if (gp_srv_fd < 0) {
        unlink(MGP_SOCK_PATH);
        int srv = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
        if (srv >= 0) {
            struct sockaddr_un addr;
            memset(&addr, 0, sizeof(addr));
            addr.sun_family = AF_UNIX;
            strncpy(addr.sun_path, MGP_SOCK_PATH, sizeof(addr.sun_path) - 1);
            if (bind(srv, (struct sockaddr *)&addr, sizeof(addr)) == 0 && listen(srv, 16) == 0) {
                chmod(MGP_SOCK_PATH, 0666);
                gp_srv_fd = srv;
                gp_accept_running = 1;
                if (pthread_create(&gp_accept_tid, NULL, gp_accept_loop, NULL) != 0) {
                    gp_accept_running = 0;
                    real_close(gp_srv_fd);
                    gp_srv_fd = -1;
                }
            } else {
                real_close(srv);
            }
        }
    }

    if (real_access(MGP_DEV_PATH, F_OK) != 0) {
        int mfd = real_open(MGP_DEV_PATH, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0666);
        if (mfd >= 0) { fchmod(mfd, 0666); real_close(mfd); }
    }
}

static void gp_ensure_server_ready(void) {
    pthread_mutex_lock(&gp_mtx);
    int was_ready = (gp_srv_fd >= 0 && gp_shm != NULL);
    gp_ensure_server_ready_locked();
    int now_ready = (gp_srv_fd >= 0 && gp_shm != NULL);
    pthread_mutex_unlock(&gp_mtx);
    if (!was_ready && now_ready) {
        shim_log("GP_PREARM dev=%s sock=%s\n", MGP_DEV_PATH, MGP_SOCK_PATH);
    }
}

static void gp_start(struct uidev *d) {
    pthread_mutex_lock(&gp_mtx);
    gp_ensure_server_ready_locked();
    if (gp_shm) {
        memset(gp_shm, 0, sizeof(*gp_shm));
        mgp_init_x360_defaults(gp_shm);
        for (int c = 0; c < ABS_CNT; c++) {
            if (d->has_absinfo[c]) {
                gp_shm->absinfo[c] = d->absinfo[c];
                mgp_set_bit(gp_shm->abs_bits, sizeof(gp_shm->abs_bits), (unsigned int)c);
            }
        }
        gp_shm->connected = 1;
    }
    gp_active = 1;
    gp_owner_fd = d->fd;
    pthread_mutex_unlock(&gp_mtx);
    shim_log("GP_START fd=%d name='%s' dev=%s\n", d->fd, d->name, MGP_DEV_PATH);
}

static void gp_stop_if_owner(int fd) {
    /* Mantem socket/event31/clientes ativos para nao derrubar jogos em reconexoes do Moonlight/8BitDo */
    struct input_event neutral[20];
    size_t n = 0;
    struct timeval tv;
    gettimeofday(&tv, NULL);
    static const unsigned int btns[] = {
        BTN_SOUTH, BTN_EAST, BTN_NORTH, BTN_WEST,
        BTN_TL, BTN_TR, BTN_SELECT, BTN_START, BTN_MODE,
        BTN_THUMBL, BTN_THUMBR
    };
    static const unsigned int axes[] = {
        ABS_X, ABS_Y, ABS_Z, ABS_RX, ABS_RY, ABS_RZ, ABS_HAT0X, ABS_HAT0Y
    };

    pthread_mutex_lock(&gp_mtx);
    if (!gp_active || gp_owner_fd != fd) { pthread_mutex_unlock(&gp_mtx); return; }
    gp_active = 0;
    gp_owner_fd = -1;
    if (gp_shm) {
        memset(gp_shm->key_state, 0, sizeof(gp_shm->key_state));
        for (size_t i = 0; i < sizeof(axes)/sizeof(axes[0]); i++) {
            gp_shm->absinfo[axes[i]].value = 0;
        }
        gp_shm->connected = 1;
    }
    for (size_t i = 0; i < sizeof(btns)/sizeof(btns[0]); i++) {
        neutral[n].time = tv; neutral[n].type = EV_KEY; neutral[n].code = (uint16_t)btns[i]; neutral[n].value = 0; n++;
    }
    for (size_t i = 0; i < sizeof(axes)/sizeof(axes[0]); i++) {
        neutral[n].time = tv; neutral[n].type = EV_ABS; neutral[n].code = (uint16_t)axes[i]; neutral[n].value = 0; n++;
    }
    neutral[n].time = tv; neutral[n].type = EV_SYN; neutral[n].code = SYN_REPORT; neutral[n].value = 0; n++;
    for (int i = 0; i < MAX_CLIENTS; i++) {
        int cfd = gp_clients[i];
        if (cfd < 0) continue;
        ssize_t sent = send(cfd, neutral, n * sizeof(neutral[0]), MSG_NOSIGNAL | MSG_DONTWAIT);
        if (sent < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
            real_close(cfd);
            gp_clients[i] = -1;
        }
    }
    pthread_mutex_unlock(&gp_mtx);
    shim_log("GP_PAUSE fd=%d (socket persistente mantido)\n", fd);
}

static void gp_broadcast_events(const void *buf, size_t count) {
    pthread_mutex_lock(&gp_mtx);
    if (gp_shm) {
        size_t off = 0;
        while (off + sizeof(struct input_event) <= count) {
            const struct input_event *ev = (const struct input_event *)((const char *)buf + off);
            if (ev->type == EV_KEY && ev->code < KEY_CNT) {
                if (ev->value) mgp_set_bit(gp_shm->key_state, sizeof(gp_shm->key_state), ev->code);
                else mgp_clear_bit(gp_shm->key_state, sizeof(gp_shm->key_state), ev->code);
            } else if (ev->type == EV_ABS && ev->code < ABS_CNT) {
                gp_shm->absinfo[ev->code].value = ev->value;
            }
            off += sizeof(struct input_event);
        }
    }
    for (int i = 0; i < MAX_CLIENTS; i++) {
        int cfd = gp_clients[i];
        if (cfd < 0) continue;
        ssize_t n = send(cfd, buf, count, MSG_NOSIGNAL | MSG_DONTWAIT);
        if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
            real_close(cfd);
            gp_clients[i] = -1;
        }
    }
    pthread_mutex_unlock(&gp_mtx);
}

int access(const char *path, int mode) {
    init_real();
    if (is_uinput_path(path)) return 0;
    return real_access(path, mode);
}

int faccessat(int dirfd, const char *path, int mode, int flags) {
    init_real();
    if (is_uinput_path(path)) return 0;
    return real_faccessat(dirfd, path, mode, flags);
}

int open(const char *path, int flags, ...) {
    va_list ap; mode_t mode = 0; init_real();
    if (is_uinput_path(path)) return alloc_uinput_fd();
    if (flags & (O_CREAT | O_TMPFILE)) { va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    return real_open(path, flags, mode);
}
int open64(const char *path, int flags, ...) {
    va_list ap; mode_t mode = 0; init_real();
    if (is_uinput_path(path)) return alloc_uinput_fd();
    if (flags & (O_CREAT | O_TMPFILE)) { va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    return real_open64(path, flags, mode);
}
int __open_2(const char *path, int flags) {
    init_real();
    if (is_uinput_path(path)) return alloc_uinput_fd();
    return real_open(path, flags, 0);
}
int __open64_2(const char *path, int flags) {
    init_real();
    if (is_uinput_path(path)) return alloc_uinput_fd();
    return real_open64(path, flags, 0);
}
int openat(int dirfd, const char *path, int flags, ...) {
    va_list ap; mode_t mode = 0; init_real();
    if (is_uinput_path(path)) return alloc_uinput_fd();
    if (flags & (O_CREAT | O_TMPFILE)) { va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    return real_openat(dirfd, path, flags, mode);
}
int openat64(int dirfd, const char *path, int flags, ...) {
    va_list ap; mode_t mode = 0; init_real();
    if (is_uinput_path(path)) return alloc_uinput_fd();
    if (flags & (O_CREAT | O_TMPFILE)) { va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    return real_openat64(dirfd, path, flags, mode);
}

int ioctl(int fd, unsigned long request, ...) {
    va_list ap; void *arg; init_real();
    va_start(ap, request); arg = va_arg(ap, void *); va_end(ap);

    pthread_mutex_lock(&dev_mtx);
    struct uidev *d = find_dev_locked(fd);
    if (!d) { pthread_mutex_unlock(&dev_mtx); return real_ioctl(fd, request, arg); }

    int rc = 0, trigger_gp_start = 0, trigger_gp_stop = 0;
    struct uidev copy_for_gp;

    switch (request) {
        case UI_DEV_CREATE:
            d->is_gamepad = classify_is_gamepad(d);
            d->created = 1;
            shim_log("UI_DEV_CREATE fd=%d name='%s' is_gp=%d kbd=%d mouse=%d gpbtn=%d gpabs=%d\n",
                     fd, d->name, d->is_gamepad, d->has_kbd_keys, d->has_mouse_btns,
                     d->has_gamepad_btns, d->has_gamepad_axes);
            if (d->is_gamepad) { copy_for_gp = *d; trigger_gp_start = 1; }
            break;
        case UI_DEV_DESTROY:
            d->created = 0;
            if (d->is_gamepad) trigger_gp_stop = 1;
            break;
        case UI_DEV_SETUP: {
            const struct uinput_setup *us = (const struct uinput_setup *)arg;
            if (us) {
                memcpy(d->name, us->name, sizeof(d->name) - 1);
                d->name[sizeof(d->name) - 1] = '\0';
                d->id = us->id;
            }
            break;
        }
        case UI_ABS_SETUP: {
            const struct uinput_abs_setup *a = (const struct uinput_abs_setup *)arg;
            if (a && a->code < ABS_CNT) {
                d->absinfo[a->code] = a->absinfo;
                d->has_absinfo[a->code] = 1;
                mgp_set_bit(d->abs_bits, sizeof(d->abs_bits), a->code);
                if (a->code == ABS_RX || a->code == ABS_RY || a->code == ABS_Z ||
                    a->code == ABS_RZ || a->code == ABS_HAT0X || a->code == ABS_HAT0Y)
                    d->has_gamepad_axes = 1;
            }
            break;
        }
        case UI_SET_EVBIT: {
            unsigned long bit = (unsigned long)arg;
            if (bit < EV_CNT) mgp_set_bit(d->ev_bits, sizeof(d->ev_bits), (unsigned int)bit);
            break;
        }
        case UI_SET_KEYBIT: {
            unsigned long bit = (unsigned long)arg;
            if (bit < KEY_CNT) mgp_set_bit(d->key_bits, sizeof(d->key_bits), (unsigned int)bit);
            if (bit == KEY_A || bit == KEY_ENTER || bit == KEY_SPACE || bit == KEY_ESC) d->has_kbd_keys = 1;
            if (bit == BTN_LEFT || bit == BTN_RIGHT) d->has_mouse_btns = 1;
            if (bit >= BTN_GAMEPAD && bit <= BTN_THUMBR) d->has_gamepad_btns = 1;
            break;
        }
        case UI_SET_ABSBIT: {
            unsigned long bit = (unsigned long)arg;
            if (bit < ABS_CNT) mgp_set_bit(d->abs_bits, sizeof(d->abs_bits), (unsigned int)bit);
            if (bit == ABS_RX || bit == ABS_RY || bit == ABS_Z ||
                bit == ABS_RZ || bit == ABS_HAT0X || bit == ABS_HAT0Y)
                d->has_gamepad_axes = 1;
            break;
        }
        case UI_SET_RELBIT: {
            unsigned long bit = (unsigned long)arg;
            if (bit == REL_X || bit == REL_Y) d->has_mouse_btns = 1;
            break;
        }
        case UI_SET_MSCBIT:
        case UI_SET_PROPBIT:
        case UI_SET_FFBIT:
        case UI_SET_SNDBIT:
        case UI_SET_LEDBIT:
        case UI_BEGIN_FF_UPLOAD:
        case UI_END_FF_UPLOAD:
        case UI_BEGIN_FF_ERASE:
        case UI_END_FF_ERASE:
            break;
        case UI_GET_VERSION_IO:
            if (arg) *(unsigned int *)arg = 5;
            break;
        default:
            if (_IOC_TYPE(request) == 'U' && _IOC_NR(request) == 44) {
                if (arg) {
                    size_t len = _IOC_SIZE(request);
                    if (len == 0 || len > 64) len = 64;
                    snprintf((char *)arg, len, "%s", d->is_gamepad ? "event31" : "input/fake0");
                }
            } else {
                errno = ENOTTY;
                rc = -1;
            }
            break;
    }

    pthread_mutex_unlock(&dev_mtx);
    if (request == UI_DEV_CREATE) gp_ensure_server_ready();
    if (trigger_gp_start) gp_start(&copy_for_gp);
    if (trigger_gp_stop) gp_stop_if_owner(fd);
    return rc;
}

static void handle_xtest_event(struct uidev *d, const struct input_event *ev) {
    pthread_mutex_lock(&x11_mtx);
    Display *dp = get_dpy_locked();
    if (!dp) { pthread_mutex_unlock(&x11_mtx); return; }

    switch (ev->type) {
        case EV_KEY:
            if (ev->code == BTN_LEFT) {
                XTestFakeButtonEvent(dp, 1, ev->value ? True : False, CurrentTime);
            } else if (ev->code == BTN_MIDDLE) {
                XTestFakeButtonEvent(dp, 2, ev->value ? True : False, CurrentTime);
            } else if (ev->code == BTN_RIGHT) {
                XTestFakeButtonEvent(dp, 3, ev->value ? True : False, CurrentTime);
            } else if (ev->code == BTN_SIDE || ev->code == BTN_BACK) {
                XTestFakeButtonEvent(dp, 8, ev->value ? True : False, CurrentTime);
            } else if (ev->code == BTN_EXTRA || ev->code == BTN_FORWARD) {
                XTestFakeButtonEvent(dp, 9, ev->value ? True : False, CurrentTime);
            } else if (ev->code >= 1 && ev->code <= 247) {
                if (ev->value == 2) {
                    /* Auto-repeat: solta e aperta de novo para XTest repetir tecla */
                    XTestFakeKeyEvent(dp, (KeyCode)(ev->code + 8), False, CurrentTime);
                    XTestFakeKeyEvent(dp, (KeyCode)(ev->code + 8), True, CurrentTime);
                } else {
                    XTestFakeKeyEvent(dp, (KeyCode)(ev->code + 8), ev->value ? True : False, CurrentTime);
                }
            }
            XFlush(dp);
            break;
        case EV_REL:
            switch (ev->code) {
                case REL_X: XTestFakeRelativeMotionEvent(dp, ev->value, 0, CurrentTime); break;
                case REL_Y: XTestFakeRelativeMotionEvent(dp, 0, ev->value, CurrentTime); break;
                case REL_WHEEL:
                    XTestFakeButtonEvent(dp, ev->value > 0 ? 4 : 5, True, CurrentTime);
                    XTestFakeButtonEvent(dp, ev->value > 0 ? 4 : 5, False, CurrentTime);
                    break;
                case REL_HWHEEL:
                    XTestFakeButtonEvent(dp, ev->value > 0 ? 6 : 7, True, CurrentTime);
                    XTestFakeButtonEvent(dp, ev->value > 0 ? 6 : 7, False, CurrentTime);
                    break;
            }
            break;
        case EV_ABS:
            if (ev->code == ABS_X) d->cur_x = ev->value;
            else if (ev->code == ABS_Y) d->cur_y = ev->value;
            break;
        case EV_SYN:
            if (ev->code == SYN_REPORT) {
                int ax = d->absinfo[ABS_X].maximum > d->absinfo[ABS_X].minimum;
                int ay = d->absinfo[ABS_Y].maximum > d->absinfo[ABS_Y].minimum;
                if (ax || ay) {
                    int sx = DisplayWidth(dp, 0);
                    int sy = DisplayHeight(dp, 0);
                    int x = ax ? (d->cur_x - d->absinfo[ABS_X].minimum) * sx / (d->absinfo[ABS_X].maximum - d->absinfo[ABS_X].minimum) : d->cur_x;
                    int y = ay ? (d->cur_y - d->absinfo[ABS_Y].minimum) * sy / (d->absinfo[ABS_Y].maximum - d->absinfo[ABS_Y].minimum) : d->cur_y;
                    XTestFakeMotionEvent(dp, 0, x, y, CurrentTime);
                }
                XFlush(dp);
            }
            break;
        case EV_MSC:
            break;
    }
    pthread_mutex_unlock(&x11_mtx);
}

ssize_t write(int fd, const void *buf, size_t count) {
    init_real();
    pthread_mutex_lock(&dev_mtx);
    struct uidev *d = find_dev_locked(fd);
    if (!d) { pthread_mutex_unlock(&dev_mtx); return real_write(fd, buf, count); }

    if (count == sizeof(struct uinput_user_dev_shim)) {
        const struct uinput_user_dev_shim *ud = (const struct uinput_user_dev_shim *)buf;
        d->created = 0;
        memcpy(d->name, ud->name, sizeof(d->name) - 1);
        d->name[sizeof(d->name) - 1] = '\0';
        d->id = ud->id;
        for (int c = 0; c < UINPUT_ABS_CNT && c < ABS_CNT; c++) {
            if (ud->absmax[c] != 0 || ud->absmin[c] != 0) {
                d->absinfo[c].minimum = ud->absmin[c];
                d->absinfo[c].maximum = ud->absmax[c];
                d->absinfo[c].fuzz    = ud->absfuzz[c];
                d->absinfo[c].flat    = ud->absflat[c];
                d->has_absinfo[c] = 1;
            }
        }
        pthread_mutex_unlock(&dev_mtx);
        return (ssize_t)count;
    }

    int is_gp = d->is_gamepad;
    int is_created = d->created;
    if (is_gp) {
        pthread_mutex_unlock(&dev_mtx);
        if (is_created && count >= sizeof(struct input_event)) gp_broadcast_events(buf, count);
        return (ssize_t)count;
    }

    size_t consumed = 0;
    while (consumed + sizeof(struct input_event) <= count) {
        const struct input_event *ev = (const struct input_event *)((const char *)buf + consumed);
        if (is_created) handle_xtest_event(d, ev);
        consumed += sizeof(struct input_event);
    }
    pthread_mutex_unlock(&dev_mtx);
    return (ssize_t)consumed;
}

int close(int fd) {
    init_real();
    pthread_mutex_lock(&dev_mtx);
    struct uidev *d = find_dev_locked(fd);
    if (!d) { pthread_mutex_unlock(&dev_mtx); return real_close(fd); }
    int rfd = d->fd, wfd = d->write_end, is_gp = d->is_gamepad;
    d->used = 0; d->fd = -1; d->write_end = -1;
    pthread_mutex_unlock(&dev_mtx);

    if (is_gp) gp_stop_if_owner(rfd);
    if (wfd >= 0) real_close(wfd);
    if (rfd >= 0) real_close(rfd);
    return 0;
}

int close_range(unsigned int first, unsigned int last, int flags) {
    DIR *d = opendir("/proc/self/fd");
    struct dirent *e;
    int dfd;
    if (!d) return 0;
    dfd = dirfd(d);
    while ((e = readdir(d))) {
        char *end;
        long fd = strtol(e->d_name, &end, 10);
        if (*end || fd < (long)first || (unsigned long)fd > last) continue;
        if (fd == dfd || fd == 0 || fd == 1 || fd == 2) continue;
        if (flags & CLOSE_RANGE_CLOEXEC) fcntl((int)fd, F_SETFD, FD_CLOEXEC);
        else close((int)fd);
    }
    closedir(d);
    return 0;
}
