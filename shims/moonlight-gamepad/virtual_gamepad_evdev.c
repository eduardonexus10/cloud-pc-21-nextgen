#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdatomic.h>
#include <errno.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <pthread.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <sys/un.h>
#include <linux/input.h>

#include "mgp_proto.h"

#define MAX_VFD 65536

typedef int (*open_fn)(const char *, int, ...);
typedef int (*openat_fn)(int, const char *, int, ...);
typedef int (*access_fn)(const char *, int);
typedef int (*faccessat_fn)(int, const char *, int, int);
typedef int (*stat_fn)(const char *, struct stat *);
typedef int (*stat64_fn)(const char *, struct stat64 *);
typedef int (*fstat_fn)(int, struct stat *);
typedef int (*fstat64_fn)(int, struct stat64 *);
typedef int (*fstatat_fn)(int, const char *, struct stat *, int);
typedef int (*fstatat64_fn)(int, const char *, struct stat64 *, int);
typedef int (*statx_fn)(int, const char *, int, unsigned int, struct statx *);
typedef int (*xstat_fn)(int, const char *, struct stat *);
typedef int (*fxstat_fn)(int, int, struct stat *);
typedef int (*ioctl_fn)(int, unsigned long, ...);
typedef ssize_t (*write_fn)(int, const void *, size_t);
typedef int (*close_fn)(int);
typedef int (*dup_fn)(int);
typedef int (*dup2_fn)(int, int);
typedef int (*dup3_fn)(int, int, int);

static open_fn real_open, real_open64;
static openat_fn real_openat, real_openat64;
static access_fn real_access;
static faccessat_fn real_faccessat;
static stat_fn real_stat, real_lstat;
static stat64_fn real_stat64, real_lstat64;
static fstat_fn real_fstat;
static fstat64_fn real_fstat64;
static fstatat_fn real_fstatat;
static fstatat64_fn real_fstatat64;
static statx_fn real_statx;
static xstat_fn real_xstat, real_lxstat;
static fxstat_fn real_fxstat;
static ioctl_fn real_ioctl;
static write_fn real_write;
static close_fn real_close;
static dup_fn real_dup;
static dup2_fn real_dup2;
static dup3_fn real_dup3;

static pthread_once_t real_once = PTHREAD_ONCE_INIT;
static atomic_int vfd_table[MAX_VFD];
static pthread_mutex_t ff_mtx = PTHREAD_MUTEX_INITIALIZER;
static uint8_t ff_slot_used[MGP_FF_MAX_EFFECTS];
static pthread_mutex_t shm_mtx = PTHREAD_MUTEX_INITIALIZER;
static struct mgp_shm *mapped_shm = NULL;
static struct mgp_shm fallback_shm;

static void init_real_impl(void) {
    real_open      = (open_fn)dlsym(RTLD_NEXT, "open");
    real_open64    = (open_fn)dlsym(RTLD_NEXT, "open64");
    real_openat    = (openat_fn)dlsym(RTLD_NEXT, "openat");
    real_openat64  = (openat_fn)dlsym(RTLD_NEXT, "openat64");
    real_access    = (access_fn)dlsym(RTLD_NEXT, "access");
    real_faccessat = (faccessat_fn)dlsym(RTLD_NEXT, "faccessat");
    real_stat      = (stat_fn)dlsym(RTLD_NEXT, "stat");
    real_lstat     = (stat_fn)dlsym(RTLD_NEXT, "lstat");
    real_stat64    = (stat64_fn)dlsym(RTLD_NEXT, "stat64");
    real_lstat64   = (stat64_fn)dlsym(RTLD_NEXT, "lstat64");
    real_fstat     = (fstat_fn)dlsym(RTLD_NEXT, "fstat");
    real_fstat64   = (fstat64_fn)dlsym(RTLD_NEXT, "fstat64");
    real_fstatat   = (fstatat_fn)dlsym(RTLD_NEXT, "fstatat");
    real_fstatat64 = (fstatat64_fn)dlsym(RTLD_NEXT, "fstatat64");
    real_statx     = (statx_fn)dlsym(RTLD_NEXT, "statx");
    real_xstat     = (xstat_fn)dlsym(RTLD_NEXT, "__xstat");
    real_lxstat    = (xstat_fn)dlsym(RTLD_NEXT, "__lxstat");
    real_fxstat    = (fxstat_fn)dlsym(RTLD_NEXT, "__fxstat");
    real_ioctl     = (ioctl_fn)dlsym(RTLD_NEXT, "ioctl");
    real_write     = (write_fn)dlsym(RTLD_NEXT, "write");
    real_close     = (close_fn)dlsym(RTLD_NEXT, "close");
    real_dup       = (dup_fn)dlsym(RTLD_NEXT, "dup");
    real_dup2      = (dup2_fn)dlsym(RTLD_NEXT, "dup2");
    real_dup3      = (dup3_fn)dlsym(RTLD_NEXT, "dup3");
    if (!real_open64) real_open64 = real_open;
    if (!real_openat64) real_openat64 = real_openat;
    mgp_init_x360_defaults(&fallback_shm);
}

static void init_real(void) { pthread_once(&real_once, init_real_impl); }

static int sock_available(void) {
    return real_access && real_access(MGP_SOCK_PATH, F_OK) == 0;
}

static int is_event31_path(int dirfd, const char *path) {
    if (!path) return 0;
    if (strcmp(path, "/dev/input/event31") == 0 ||
        strcmp(path, "/dev/input//event31") == 0 ||
        strcmp(path, "/dev/input/./event31") == 0) return 1;
    if (dirfd >= 0 && (strcmp(path, "event31") == 0 || strcmp(path, "./event31") == 0)) {
        char linkp[64], target[256];
        snprintf(linkp, sizeof(linkp), "/proc/self/fd/%d", dirfd);
        ssize_t n = readlink(linkp, target, sizeof(target) - 1);
        if (n > 0) { target[n] = '\0'; if (strcmp(target, "/dev/input") == 0) return 1; }
    }
    return 0;
}

static int is_vfd(int fd) {
    return (fd >= 0 && fd < MAX_VFD && atomic_load(&vfd_table[fd]) != 0);
}

static const struct mgp_shm *get_shm(void) {
    if (mapped_shm && mapped_shm->magic == MGP_MAGIC) return mapped_shm;
    pthread_mutex_lock(&shm_mtx);
    if (!mapped_shm) {
        int sfd = real_open(MGP_SHM_PATH, O_RDONLY | O_CLOEXEC, 0);
        if (sfd >= 0) {
            void *p = mmap(NULL, sizeof(struct mgp_shm), PROT_READ, MAP_SHARED, sfd, 0);
            real_close(sfd);
            if (p != MAP_FAILED) mapped_shm = (struct mgp_shm *)p;
        }
    }
    pthread_mutex_unlock(&shm_mtx);
    if (mapped_shm && mapped_shm->magic == MGP_MAGIC) return mapped_shm;
    return &fallback_shm;
}

static int open_virtual_event31(int flags) {
    int stype = SOCK_STREAM | ((flags & O_CLOEXEC) ? SOCK_CLOEXEC : 0);
    int fd = socket(AF_UNIX, stype, 0);
    if (fd < 0) return -1;
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, MGP_SOCK_PATH, sizeof(addr.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int e = errno; real_close(fd); errno = e; return -1;
    }
    if (flags & O_NONBLOCK) {
        int fl = fcntl(fd, F_GETFL, 0);
        if (fl >= 0) fcntl(fd, F_SETFL, fl | O_NONBLOCK);
    }
    if (fd >= 0 && fd < MAX_VFD) atomic_store(&vfd_table[fd], 1);
    return fd;
}

static void fill_chr_stat(struct stat *st) {
    memset(st, 0, sizeof(*st));
    st->st_mode = S_IFCHR | 0666; st->st_nlink = 1;
    st->st_rdev = makedev(13, 95); st->st_ino = 13095; st->st_blksize = 4096;
}
static void fill_chr_stat64(struct stat64 *st) {
    memset(st, 0, sizeof(*st));
    st->st_mode = S_IFCHR | 0666; st->st_nlink = 1;
    st->st_rdev = makedev(13, 95); st->st_ino = 13095; st->st_blksize = 4096;
}
static void fill_chr_statx(struct statx *sx) {
    memset(sx, 0, sizeof(*sx));
    sx->stx_mask = STATX_TYPE | STATX_MODE | STATX_NLINK | STATX_INO | STATX_SIZE;
    sx->stx_mode = S_IFCHR | 0666; sx->stx_nlink = 1;
    sx->stx_rdev_major = 13; sx->stx_rdev_minor = 95; sx->stx_ino = 13095; sx->stx_blksize = 4096;
}

int access(const char *path, int mode) {
    init_real();
    if (is_event31_path(AT_FDCWD, path) && sock_available()) return 0;
    return real_access(path, mode);
}
int faccessat(int dirfd, const char *path, int mode, int flags) {
    init_real();
    if (is_event31_path(dirfd, path) && sock_available()) return 0;
    return real_faccessat(dirfd, path, mode, flags);
}
int open(const char *path, int flags, ...) {
    va_list ap; mode_t mode = 0; init_real();
    if (is_event31_path(AT_FDCWD, path) && sock_available()) return open_virtual_event31(flags);
    if (flags & (O_CREAT | O_TMPFILE)) { va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    return real_open(path, flags, mode);
}
int open64(const char *path, int flags, ...) {
    va_list ap; mode_t mode = 0; init_real();
    if (is_event31_path(AT_FDCWD, path) && sock_available()) return open_virtual_event31(flags);
    if (flags & (O_CREAT | O_TMPFILE)) { va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    return real_open64(path, flags, mode);
}
int __open_2(const char *path, int flags) {
    init_real();
    if (is_event31_path(AT_FDCWD, path) && sock_available()) return open_virtual_event31(flags);
    return real_open(path, flags, 0);
}
int __open64_2(const char *path, int flags) {
    init_real();
    if (is_event31_path(AT_FDCWD, path) && sock_available()) return open_virtual_event31(flags);
    return real_open64(path, flags, 0);
}
int openat(int dirfd, const char *path, int flags, ...) {
    va_list ap; mode_t mode = 0; init_real();
    if (is_event31_path(dirfd, path) && sock_available()) return open_virtual_event31(flags);
    if (flags & (O_CREAT | O_TMPFILE)) { va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    return real_openat(dirfd, path, flags, mode);
}
int openat64(int dirfd, const char *path, int flags, ...) {
    va_list ap; mode_t mode = 0; init_real();
    if (is_event31_path(dirfd, path) && sock_available()) return open_virtual_event31(flags);
    if (flags & (O_CREAT | O_TMPFILE)) { va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    return real_openat64(dirfd, path, flags, mode);
}
int stat(const char *path, struct stat *st) {
    init_real(); if (is_event31_path(AT_FDCWD, path) && sock_available()) { fill_chr_stat(st); return 0; }
    return real_stat(path, st);
}
int lstat(const char *path, struct stat *st) {
    init_real(); if (is_event31_path(AT_FDCWD, path) && sock_available()) { fill_chr_stat(st); return 0; }
    return real_lstat(path, st);
}
int stat64(const char *path, struct stat64 *st) {
    init_real(); if (is_event31_path(AT_FDCWD, path) && sock_available()) { fill_chr_stat64(st); return 0; }
    return real_stat64(path, st);
}
int lstat64(const char *path, struct stat64 *st) {
    init_real(); if (is_event31_path(AT_FDCWD, path) && sock_available()) { fill_chr_stat64(st); return 0; }
    return real_lstat64(path, st);
}
int fstat(int fd, struct stat *st) {
    init_real(); if (is_vfd(fd)) { fill_chr_stat(st); return 0; }
    return real_fstat(fd, st);
}
int fstat64(int fd, struct stat64 *st) {
    init_real(); if (is_vfd(fd)) { fill_chr_stat64(st); return 0; }
    return real_fstat64(fd, st);
}
int fstatat(int dirfd, const char *path, struct stat *st, int flags) {
    init_real(); if (is_event31_path(dirfd, path) && sock_available()) { fill_chr_stat(st); return 0; }
    return real_fstatat(dirfd, path, st, flags);
}
int fstatat64(int dirfd, const char *path, struct stat64 *st, int flags) {
    init_real(); if (is_event31_path(dirfd, path) && sock_available()) { fill_chr_stat64(st); return 0; }
    return real_fstatat64(dirfd, path, st, flags);
}
int statx(int dirfd, const char *path, int flags, unsigned int mask, struct statx *sx) {
    init_real();
    if (((flags & AT_EMPTY_PATH) && is_vfd(dirfd)) || (is_event31_path(dirfd, path) && sock_available())) {
        fill_chr_statx(sx); return 0;
    }
    return real_statx(dirfd, path, flags, mask, sx);
}
int __xstat(int ver, const char *path, struct stat *st) {
    init_real(); if (is_event31_path(AT_FDCWD, path) && sock_available()) { fill_chr_stat(st); return 0; }
    return real_xstat ? real_xstat(ver, path, st) : real_stat(path, st);
}
int __lxstat(int ver, const char *path, struct stat *st) {
    init_real(); if (is_event31_path(AT_FDCWD, path) && sock_available()) { fill_chr_stat(st); return 0; }
    return real_lxstat ? real_lxstat(ver, path, st) : real_lstat(path, st);
}
int __fxstat(int ver, int fd, struct stat *st) {
    init_real(); if (is_vfd(fd)) { fill_chr_stat(st); return 0; }
    return real_fxstat ? real_fxstat(ver, fd, st) : real_fstat(fd, st);
}
static void send_ff_msg(int fd, const struct mgp_ff_msg *msg) {
    if (fd < 0 || !msg) return;
    (void)send(fd, msg, sizeof(*msg), MSG_NOSIGNAL | MSG_DONTWAIT);
}

static void ff_stop_all_on_close(int fd) {
    int active_ids[MGP_FF_MAX_EFFECTS];
    int n = 0;
    pthread_mutex_lock(&ff_mtx);
    for (int i = 0; i < MGP_FF_MAX_EFFECTS; i++) {
        if (ff_slot_used[i]) {
            active_ids[n++] = i;
            ff_slot_used[i] = 0;
        }
    }
    pthread_mutex_unlock(&ff_mtx);
    for (int i = 0; i < n; i++) {
        struct mgp_ff_msg msg;
        memset(&msg, 0, sizeof(msg));
        msg.magic = MGP_FF_MAGIC;
        msg.op = MGP_FF_OP_PLAY;
        msg.effect_id = (int16_t)active_ids[i];
        msg.play_value = 0;
        send_ff_msg(fd, &msg);
    }
}

int close(int fd) {
    init_real();
    if (is_vfd(fd)) {
        ff_stop_all_on_close(fd);
    }
    if (fd >= 0 && fd < MAX_VFD) atomic_store(&vfd_table[fd], 0);
    return real_close(fd);
}

ssize_t write(int fd, const void *buf, size_t count) {
    init_real();
    if (!is_vfd(fd)) return real_write(fd, buf, count);
    if (!buf || count == 0) return 0;
    size_t off = 0;
    while (off + sizeof(struct input_event) <= count) {
        const struct input_event *ev = (const struct input_event *)((const char *)buf + off);
        if (ev->type == EV_FF && ev->code < MGP_FF_MAX_EFFECTS) {
            struct mgp_ff_msg msg;
            memset(&msg, 0, sizeof(msg));
            msg.magic = MGP_FF_MAGIC;
            msg.op = MGP_FF_OP_PLAY;
            msg.effect_id = (int16_t)ev->code;
            msg.play_value = ev->value;
            send_ff_msg(fd, &msg);
        }
        off += sizeof(struct input_event);
    }
    return (ssize_t)count;
}
int dup(int oldfd) {
    init_real(); int nfd = real_dup(oldfd);
    if (nfd >= 0 && nfd < MAX_VFD) atomic_store(&vfd_table[nfd], is_vfd(oldfd) ? 1 : 0);
    return nfd;
}
int dup2(int oldfd, int newfd) {
    init_real(); int nfd = real_dup2(oldfd, newfd);
    if (nfd >= 0 && nfd < MAX_VFD) atomic_store(&vfd_table[nfd], is_vfd(oldfd) ? 1 : 0);
    return nfd;
}
int dup3(int oldfd, int newfd, int flags) {
    init_real(); int nfd = real_dup3(oldfd, newfd, flags);
    if (nfd >= 0 && nfd < MAX_VFD) atomic_store(&vfd_table[nfd], is_vfd(oldfd) ? 1 : 0);
    return nfd;
}

static int copy_bits(void *dst, size_t dst_len, const void *src, size_t src_len) {
    if (!dst) return -1;
    memset(dst, 0, dst_len);
    size_t n = dst_len < src_len ? dst_len : src_len;
    if (src && n > 0) memcpy(dst, src, n);
    return (int)dst_len;
}
static int copy_str(void *dst, size_t dst_len, const char *s) {
    if (!dst || dst_len == 0) return -1;
    size_t slen = strlen(s) + 1;
    size_t n = slen < dst_len ? slen : dst_len;
    memcpy(dst, s, n); ((char *)dst)[n - 1] = '\0';
    return (int)n;
}

int ioctl(int fd, unsigned long req, ...) {
    va_list ap; void *arg; init_real();
    va_start(ap, req); arg = va_arg(ap, void *); va_end(ap);
    if (!is_vfd(fd)) return real_ioctl(fd, req, arg);

    const struct mgp_shm *s = get_shm();
    unsigned int type = _IOC_TYPE(req), nr = _IOC_NR(req);
    size_t sz = _IOC_SIZE(req);
    if (type != 'E') return real_ioctl(fd, req, arg);

    if (req == EVIOCGVERSION) { if (arg) *(int *)arg = EV_VERSION; return 0; }
    if (req == EVIOCGID)      { if (arg) *(struct input_id *)arg = s->id; return 0; }
    if (req == EVIOCGEFFECTS) { if (arg) *(int *)arg = (int)(s->ff_effects_max ? s->ff_effects_max : MGP_FF_MAX_EFFECTS); return 0; }
    if (req == EVIOCGRAB)     { return 0; }
    if (nr == 0x06) return copy_str(arg, sz, s->name);
    if (nr == 0x07) return copy_str(arg, sz, "usb-moonlight-0/input0");
    if (nr == 0x08) return copy_str(arg, sz, "moonlight-pad-0");
    if (nr == 0x09) return copy_bits(arg, sz, NULL, 0);
    if (nr == 0x18) return copy_bits(arg, sz, s->key_state, sizeof(s->key_state));
    if (nr == 0x19 || nr == 0x1a || nr == 0x1b) return copy_bits(arg, sz, NULL, 0);

    if (nr >= 0x20 && nr < 0x20 + EV_MAX) {
        unsigned int ev = nr - 0x20;
        if (ev == 0)      return copy_bits(arg, sz, s->ev_bits, sizeof(s->ev_bits));
        if (ev == EV_KEY) return copy_bits(arg, sz, s->key_bits, sizeof(s->key_bits));
        if (ev == EV_ABS) return copy_bits(arg, sz, s->abs_bits, sizeof(s->abs_bits));
        if (ev == EV_FF)  return copy_bits(arg, sz, s->ff_bits, sizeof(s->ff_bits));
        return copy_bits(arg, sz, NULL, 0);
    }
    if (nr >= 0x40 && nr < 0x40 + ABS_CNT) {
        unsigned int abs_code = nr - 0x40;
        if (arg && sz >= sizeof(struct input_absinfo)) *(struct input_absinfo *)arg = s->absinfo[abs_code];
        return 0;
    }
    if (nr == 0x80) {
        struct ff_effect *eff = (struct ff_effect *)arg;
        if (!eff) { errno = EINVAL; return -1; }
        int id = eff->id;
        pthread_mutex_lock(&ff_mtx);
        if (id < 0 || id >= MGP_FF_MAX_EFFECTS) {
            int chosen = -1;
            for (int i = 0; i < MGP_FF_MAX_EFFECTS; i++) {
                if (!ff_slot_used[i]) { chosen = i; break; }
            }
            if (chosen < 0) {
                pthread_mutex_unlock(&ff_mtx);
                errno = ENOSPC;
                return -1;
            }
            id = chosen;
            eff->id = (int16_t)id;
        }
        ff_slot_used[id] = 1;
        pthread_mutex_unlock(&ff_mtx);

        struct mgp_ff_msg msg;
        memset(&msg, 0, sizeof(msg));
        msg.magic = MGP_FF_MAGIC;
        msg.op = MGP_FF_OP_UPLOAD;
        msg.effect_id = (int16_t)id;
        msg.replay_length = eff->replay.length;
        msg.replay_delay = eff->replay.delay;
        if (eff->type == FF_RUMBLE) {
            msg.strong_magnitude = eff->u.rumble.strong_magnitude;
            msg.weak_magnitude = eff->u.rumble.weak_magnitude;
        } else if (eff->type == FF_CONSTANT) {
            int mag = eff->u.constant.level;
            if (mag < 0) mag = -mag;
            if (mag > 32767) mag = 32767;
            msg.strong_magnitude = (uint16_t)(mag * 2);
            msg.weak_magnitude = (uint16_t)(mag * 2);
        } else {
            msg.strong_magnitude = 0;
            msg.weak_magnitude = 0;
        }
        send_ff_msg(fd, &msg);
        return 0;
    }
    if (nr == 0x81) {
        int id = (int)(intptr_t)arg;
        if (id < 0 || id >= MGP_FF_MAX_EFFECTS) { errno = EINVAL; return -1; }
        pthread_mutex_lock(&ff_mtx);
        ff_slot_used[id] = 0;
        pthread_mutex_unlock(&ff_mtx);

        struct mgp_ff_msg msg;
        memset(&msg, 0, sizeof(msg));
        msg.magic = MGP_FF_MAGIC;
        msg.op = MGP_FF_OP_ERASE;
        msg.effect_id = (int16_t)id;
        send_ff_msg(fd, &msg);
        return 0;
    }
    errno = ENOTTY;
    return -1;
}


typedef struct dirent *(*readdir_fn)(DIR *);
typedef struct dirent64 *(*readdir64_fn)(DIR *);
static readdir_fn real_readdir;
static readdir64_fn real_readdir64;

struct dirent *readdir(DIR *dirp) {
    init_real();
    if (!real_readdir) real_readdir = (readdir_fn)dlsym(RTLD_NEXT, "readdir");
    struct dirent *e = real_readdir(dirp);
    if (e && strcmp(e->d_name, "event31") == 0 && sock_available()) e->d_type = DT_CHR;
    return e;
}

struct dirent64 *readdir64(DIR *dirp) {
    init_real();
    if (!real_readdir64) real_readdir64 = (readdir64_fn)dlsym(RTLD_NEXT, "readdir64");
    struct dirent64 *e = real_readdir64(dirp);
    if (e && strcmp(e->d_name, "event31") == 0 && sock_available()) e->d_type = DT_CHR;
    return e;
}
