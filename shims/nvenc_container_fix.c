#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdint.h>
#include <stdarg.h>
#include <dirent.h>
#include <unistd.h>

static int (*real_ioctl)(int, unsigned long, ...) = NULL;
static pthread_once_t init_once = PTHREAD_ONCE_INIT;
static uint32_t allowed_ids[32];
static int allowed_cnt = 0;

struct nvos54 {
    uint32_t hClient, hObject, cmd, flags;
    uint64_t params;
    uint32_t paramsSize, status;
};

static void do_init(void) {
    real_ioctl = dlsym(RTLD_NEXT, "ioctl");
    DIR *d = opendir("/proc/driver/nvidia/gpus");
    if (!d) return;
    struct dirent *de;
    while ((de = readdir(d)) != NULL && allowed_cnt < 32) {
        if (de->d_name[0] == '.') continue;
        unsigned dom = 0, bus = 0, dev = 0, fn = 0;
        if (sscanf(de->d_name, "%x:%x:%x.%x", &dom, &bus, &dev, &fn) != 4) continue;
        char infopath[512];
        snprintf(infopath, sizeof(infopath), "/proc/driver/nvidia/gpus/%s/information", de->d_name);
        FILE *f = fopen(infopath, "r");
        if (!f) continue;
        int minor = -1;
        char line[256];
        while (fgets(line, sizeof(line), f)) {
            if (sscanf(line, "Device Minor: %d", &minor) == 1) break;
        }
        fclose(f);
        if (minor >= 0) {
            char devnode[64];
            snprintf(devnode, sizeof(devnode), "/dev/nvidia%d", minor);
            if (access(devnode, R_OK | W_OK) == 0) {
                allowed_ids[allowed_cnt++] =
                    ((dom & 0xffffU) << 16) | ((bus & 0xffU) << 8) | ((dev & 0x1fU) << 3) | (fn & 0x7U);
            }
        }
    }
    closedir(d);
}

int ioctl(int fd, unsigned long req, ...) {
    pthread_once(&init_once, do_init);
    va_list ap;
    va_start(ap, req);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    struct nvos54 *p = (req == 0xc020462aUL && arg) ? (struct nvos54 *)arg : NULL;
    if (p && p->cmd == 0x00000215U && p->params && p->paramsSize >= 128 && allowed_cnt > 0) {
        uint32_t *ids = (uint32_t *)(uintptr_t)p->params;
        if (ids[0] == 0x0000ffffU) {
            for (int i = 0; i < 32; i++) ids[i] = (i < allowed_cnt) ? allowed_ids[i] : 0xffffffffU;
        }
    }
    int rc = real_ioctl(fd, req, arg);
    if (rc == 0 && p && p->status == 0 &&
        (p->cmd == 0x00000201U || p->cmd == 0x00000214U) &&
        p->params && p->paramsSize >= 128 && allowed_cnt > 0) {
        uint32_t *ids = (uint32_t *)(uintptr_t)p->params;
        uint32_t out[32];
        int k = 0;
        for (int i = 0; i < 32; i++) {
            if (ids[i] == 0xffffffffU) break;
            for (int j = 0; j < allowed_cnt; j++) {
                if (allowed_ids[j] == ids[i]) {
                    out[k++] = ids[i];
                    break;
                }
            }
        }
        for (int i = 0; i < 32; i++) ids[i] = (i < k) ? out[i] : 0xffffffffU;
    }
    return rc;
}
