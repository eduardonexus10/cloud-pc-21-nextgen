#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <stdint.h>
#include <errno.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>
#include <dirent.h>
#include <time.h>
#include <pthread.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <linux/uinput.h>
#include <linux/input.h>
#include <linux/close_range.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "wlr-virtual-pointer-unstable-v1-client-protocol.h"
#include "virtual-keyboard-unstable-v1-client-protocol.h"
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
static pthread_mutex_t wl_mtx = PTHREAD_MUTEX_INITIALIZER;

/* Estado Wayland (pointer + keyboard virtuais + XKB BR) */
static struct wl_display *wl_dpy = NULL;
static struct wl_registry *wl_reg = NULL;
static struct wl_seat *wl_seat_obj = NULL;
static struct zwlr_virtual_pointer_manager_v1 *vptr_mgr = NULL;
static struct zwp_virtual_keyboard_manager_v1 *vkbd_mgr = NULL;
static struct zwlr_virtual_pointer_v1 *vptr = NULL;
static struct zwp_virtual_keyboard_v1 *vkbd = NULL;
static struct xkb_context *xkb_ctx = NULL;
static struct xkb_keymap *xkb_km = NULL;
static struct xkb_state *xkb_st = NULL;
static int wl_failed_once = 0;
static int meta_down_l = 0;
static int meta_down_r = 0;
static int meta_used_combo = 0;
static uint8_t key_down[256];
static uint32_t last_wl_ts = 0;
static int debug_enabled = -1;

static int is_debug(void) {
    if (debug_enabled < 0) {
        const char *e = getenv("WLR_SHIM_DEBUG");
        debug_enabled = (e && e[0] == '1') ? 1 : 0;
    }
    return debug_enabled;
}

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
};

struct wl_ptr_state {
    int cur_x, cur_y;
    int abs_dirty;
    int rel_dx, rel_dy;
    int rel_dirty;
};

static struct uidev devs[MAX_DEV];
static struct wl_ptr_state ptr_states[MAX_DEV];

/* Estado gamepad virtual (protocolo identico ao uinput_xtest_shim_v2.c + FF_RUMBLE bidirecional) */
#define FF_PENDING_RING 64
struct gp_ff_upload_slot {
    int valid;
    uint32_t req_id;
    struct ff_effect effect;
    struct ff_effect old;
};
struct gp_ff_erase_slot {
    int valid;
    uint32_t req_id;
    uint32_t effect_id;
};
struct gp_client_rx {
    uint8_t buf[sizeof(struct mgp_ff_msg)];
    size_t len;
};

static pthread_mutex_t gp_mtx = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t ff_mtx = PTHREAD_MUTEX_INITIALIZER;
static int gp_active = 0;
static int gp_owner_fd = -1;
static int gp_owner_wfd = -1;
static int gp_srv_fd = -1;
static int gp_clients[MAX_CLIENTS];
static struct gp_client_rx gp_rx[MAX_CLIENTS];
static pthread_t gp_accept_tid;
static int gp_accept_running = 0;
static struct mgp_shm *gp_shm = NULL;
static struct ff_effect ff_effects[MGP_FF_MAX_EFFECTS];
static struct gp_ff_upload_slot ff_pending_upload[FF_PENDING_RING];
static struct gp_ff_erase_slot ff_pending_erase[FF_PENDING_RING];
static uint32_t ff_req_seq = 1;
static int ff_log_count = 0;

static uint32_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint32_t)((uint64_t)ts.tv_sec * 1000ULL + (uint64_t)ts.tv_nsec / 1000000ULL);
}

static uint32_t next_ts_locked(void) {
    uint32_t ts = now_ms();
    if (ts <= last_wl_ts) ts = last_wl_ts + 1;
    last_wl_ts = ts;
    return ts;
}

static void wl_flush_and_drain_locked(void) {
    if (!wl_dpy) return;
    int fd = wl_display_get_fd(wl_dpy);
    for (int i = 0; i < 20; i++) {
        int ret = wl_display_flush(wl_dpy);
        if (ret >= 0) break;
        if (errno != EAGAIN) break;
        if (fd < 0) break;
        struct pollfd pfd = { .fd = fd, .events = POLLOUT, .revents = 0 };
        poll(&pfd, 1, 5);
    }
    if (wl_display_get_error(wl_dpy) != 0) return;
    while (wl_display_prepare_read(wl_dpy) != 0) {
        if (wl_display_dispatch_pending(wl_dpy) < 0) return;
    }
    if (fd >= 0) {
        struct pollfd pfd = { .fd = fd, .events = POLLIN, .revents = 0 };
        int pr = poll(&pfd, 1, 0);
        if (pr > 0 && (pfd.revents & POLLIN)) {
            wl_display_read_events(wl_dpy);
            wl_display_dispatch_pending(wl_dpy);
        } else {
            wl_display_cancel_read(wl_dpy);
        }
    } else {
        wl_display_cancel_read(wl_dpy);
    }
}

static void shim_log(const char *fmt, ...);
static void send_wlr_key_locked(uint32_t ts, uint32_t evcode, int pressed);

static void release_all_keys_locked(void) {
    if (!wl_dpy || !vkbd || wl_display_get_error(wl_dpy) != 0) {
        memset(key_down, 0, sizeof(key_down));
        meta_down_l = meta_down_r = meta_used_combo = 0;
        return;
    }
    int released = 0;
    for (uint32_t c = 1; c <= 247; c++) {
        if (key_down[c]) {
            send_wlr_key_locked(next_ts_locked(), c, 0);
            key_down[c] = 0;
            released++;
        }
    }
    meta_down_l = meta_down_r = meta_used_combo = 0;
    if (released > 0) {
        wl_flush_and_drain_locked();
        if (is_debug()) shim_log("RELEASE_ALL_KEYS count=%d\n", released);
    }
}

static void shim_log(const char *fmt, ...) {
    if (!real_open) return;
    int fd = real_open("/tmp/uinput_wlr_shim.log", O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0666);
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

static void reg_global(void *data, struct wl_registry *reg, uint32_t id, const char *iface, uint32_t ver) {
    (void)data;
    if (!strcmp(iface, wl_seat_interface.name) && !wl_seat_obj) {
        wl_seat_obj = wl_registry_bind(reg, id, &wl_seat_interface, ver < 7 ? ver : 7);
    } else if (!strcmp(iface, zwlr_virtual_pointer_manager_v1_interface.name) && !vptr_mgr) {
        vptr_mgr = wl_registry_bind(reg, id, &zwlr_virtual_pointer_manager_v1_interface, ver < 2 ? ver : 2);
    } else if (!strcmp(iface, zwp_virtual_keyboard_manager_v1_interface.name) && !vkbd_mgr) {
        vkbd_mgr = wl_registry_bind(reg, id, &zwp_virtual_keyboard_manager_v1_interface, 1);
    }
}

static void reg_remove(void *data, struct wl_registry *reg, uint32_t id) {
    (void)data; (void)reg; (void)id;
}

static const struct wl_registry_listener reg_listener = {
    .global = reg_global,
    .global_remove = reg_remove,
};

static void wl_teardown_locked(void) {
    if (wl_dpy && vkbd && wl_display_get_error(wl_dpy) == 0) {
        release_all_keys_locked();
    }
    memset(key_down, 0, sizeof(key_down));
    meta_down_l = meta_down_r = meta_used_combo = 0;
    if (xkb_st) { xkb_state_unref(xkb_st); xkb_st = NULL; }
    if (xkb_km) { xkb_keymap_unref(xkb_km); xkb_km = NULL; }
    if (xkb_ctx) { xkb_context_unref(xkb_ctx); xkb_ctx = NULL; }
    if (vkbd) { zwp_virtual_keyboard_v1_destroy(vkbd); vkbd = NULL; }
    if (vptr) { zwlr_virtual_pointer_v1_destroy(vptr); vptr = NULL; }
    if (vkbd_mgr) { zwp_virtual_keyboard_manager_v1_destroy(vkbd_mgr); vkbd_mgr = NULL; }
    if (vptr_mgr) { zwlr_virtual_pointer_manager_v1_destroy(vptr_mgr); vptr_mgr = NULL; }
    if (wl_seat_obj) { wl_seat_destroy(wl_seat_obj); wl_seat_obj = NULL; }
    if (wl_reg) { wl_registry_destroy(wl_reg); wl_reg = NULL; }
    if (wl_dpy) { wl_display_disconnect(wl_dpy); wl_dpy = NULL; }
}

static int wl_upload_keymap_locked(void) {
    const char *layout = getenv("XKB_DEFAULT_LAYOUT");
    if (!layout || !layout[0]) layout = "br";
    const char *variant = getenv("XKB_DEFAULT_VARIANT");
    if (!variant) variant = "";

    struct xkb_rule_names names = {
        .rules = "evdev",
        .model = "pc105",
        .layout = layout,
        .variant = variant,
        .options = "",
    };

    xkb_ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    if (!xkb_ctx) return -1;
    xkb_km = xkb_keymap_new_from_names(xkb_ctx, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
    if (!xkb_km) {
        shim_log("xkb_keymap_new_from_names('%s') falhou, tentando 'us'\n", layout);
        names.layout = "us";
        names.variant = "";
        xkb_km = xkb_keymap_new_from_names(xkb_ctx, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
        if (!xkb_km) return -1;
    }
    xkb_st = xkb_state_new(xkb_km);
    if (!xkb_st) return -1;

    char *map_str = xkb_keymap_get_as_string(xkb_km, XKB_KEYMAP_FORMAT_TEXT_V1);
    if (!map_str) return -1;
    size_t len = strlen(map_str) + 1;

    int mfd = memfd_create("uinput-wlr-keymap", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    if (mfd < 0) { free(map_str); return -1; }
    size_t off = 0;
    while (off < len) {
        ssize_t n = real_write(mfd, map_str + off, len - off);
        if (n <= 0) { real_close(mfd); free(map_str); return -1; }
        off += (size_t)n;
    }
    lseek(mfd, 0, SEEK_SET);
    free(map_str);

    zwp_virtual_keyboard_v1_keymap(vkbd, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, mfd, (uint32_t)len);
    wl_display_flush(wl_dpy);
    real_close(mfd);
    shim_log("XKB keymap carregado (layout=%s, size=%zu)\n", names.layout, len);
    return 0;
}

static int ensure_wl_locked(void) {
    if (wl_dpy && wl_display_get_error(wl_dpy) != 0) {
        shim_log("wl_display error=%d, reconectando\n", wl_display_get_error(wl_dpy));
        wl_teardown_locked();
        wl_failed_once = 0;
    }
    if (wl_dpy && vptr && vkbd) return 0;

    const char *wld = getenv("WAYLAND_DISPLAY");
    if (!wld || !wld[0]) wld = "wayland-0";
    wl_dpy = wl_display_connect(wld);
    if (!wl_dpy) {
        if (!wl_failed_once) {
            shim_log("wl_display_connect('%s') falhou errno=%d\n", wld, errno);
            wl_failed_once = 1;
        }
        return -1;
    }
    wl_reg = wl_display_get_registry(wl_dpy);
    wl_registry_add_listener(wl_reg, &reg_listener, NULL);
    wl_display_roundtrip(wl_dpy);

    if (!wl_seat_obj || !vptr_mgr || !vkbd_mgr) {
        shim_log("Globais Wayland ausentes seat=%p vptr_mgr=%p vkbd_mgr=%p\n",
                 (void *)wl_seat_obj, (void *)vptr_mgr, (void *)vkbd_mgr);
        wl_teardown_locked();
        return -1;
    }

    vptr = zwlr_virtual_pointer_manager_v1_create_virtual_pointer(vptr_mgr, wl_seat_obj);
    vkbd = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(vkbd_mgr, wl_seat_obj);
    if (!vptr || !vkbd) {
        shim_log("Falha ao criar vptr=%p ou vkbd=%p\n", (void *)vptr, (void *)vkbd);
        wl_teardown_locked();
        return -1;
    }
    if (wl_upload_keymap_locked() != 0) {
        shim_log("Falha ao enviar keymap XKB\n");
        wl_teardown_locked();
        return -1;
    }
    wl_display_roundtrip(wl_dpy);
    wl_failed_once = 0;
    shim_log("Wayland virtual input pronto ('%s' vptr=%p vkbd=%p)\n", wld, (void *)vptr, (void *)vkbd);
    return 0;
}

static void send_wlr_key_locked(uint32_t ts, uint32_t evcode, int pressed) {
    uint32_t st = pressed ? WL_KEYBOARD_KEY_STATE_PRESSED : WL_KEYBOARD_KEY_STATE_RELEASED;
    zwp_virtual_keyboard_v1_key(vkbd, ts, evcode, st);
    enum xkb_state_component changed =
        xkb_state_update_key(xkb_st, evcode + 8, pressed ? XKB_KEY_DOWN : XKB_KEY_UP);
    if (changed & (XKB_STATE_MODS_DEPRESSED | XKB_STATE_MODS_LATCHED |
                   XKB_STATE_MODS_LOCKED | XKB_STATE_LAYOUT_EFFECTIVE) ||
        evcode == KEY_LEFTSHIFT || evcode == KEY_RIGHTSHIFT ||
        evcode == KEY_LEFTCTRL || evcode == KEY_RIGHTCTRL ||
        evcode == KEY_LEFTALT || evcode == KEY_RIGHTALT ||
        evcode == KEY_LEFTMETA || evcode == KEY_RIGHTMETA ||
        evcode == KEY_CAPSLOCK || evcode == KEY_NUMLOCK) {
        uint32_t dep = xkb_state_serialize_mods(xkb_st, XKB_STATE_MODS_DEPRESSED);
        uint32_t lat = xkb_state_serialize_mods(xkb_st, XKB_STATE_MODS_LATCHED);
        uint32_t lck = xkb_state_serialize_mods(xkb_st, XKB_STATE_MODS_LOCKED);
        uint32_t grp = xkb_state_serialize_layout(xkb_st, XKB_STATE_LAYOUT_EFFECTIVE);
        zwp_virtual_keyboard_v1_modifiers(vkbd, dep, lat, lck, grp);
    }
}

static void handle_wlr_event(int idx, const struct input_absinfo *abs_x, const struct input_absinfo *abs_y, const struct input_event *ev) {
    pthread_mutex_lock(&wl_mtx);
    if (ensure_wl_locked() != 0) { pthread_mutex_unlock(&wl_mtx); return; }

    struct wl_ptr_state *ps = &ptr_states[idx];
    uint32_t ts = next_ts_locked();
    switch (ev->type) {
        case EV_KEY:
            if (ev->code == BTN_LEFT || ev->code == BTN_RIGHT || ev->code == BTN_MIDDLE ||
                ev->code == BTN_SIDE || ev->code == BTN_EXTRA ||
                ev->code == BTN_BACK || ev->code == BTN_FORWARD) {
                if (meta_down_l || meta_down_r) meta_used_combo = 1;
                uint32_t btn = ev->code;
                if (btn == BTN_BACK) btn = BTN_SIDE;
                else if (btn == BTN_FORWARD) btn = BTN_EXTRA;
                uint32_t st = ev->value ? WL_POINTER_BUTTON_STATE_PRESSED : WL_POINTER_BUTTON_STATE_RELEASED;
                zwlr_virtual_pointer_v1_button(vptr, ts, btn, st);
                zwlr_virtual_pointer_v1_frame(vptr);
                wl_flush_and_drain_locked();
            } else if (ev->code >= 1 && ev->code <= 247) {
                /* Wayland faz auto-repeat no compositor; ignora value == 2 */
                if (ev->value == 2) break;
                int pressed = ev->value ? 1 : 0;
                /* Deduplicacao estrita evita c->ccc e releases duplicados */
                if (pressed && key_down[ev->code]) {
                    if (is_debug()) shim_log("KEY_DUP_DROP code=%u val=1\n", ev->code);
                    break;
                }
                if (!pressed && !key_down[ev->code]) {
                    if (is_debug()) shim_log("KEY_DUP_DROP code=%u val=0\n", ev->code);
                    break;
                }
                key_down[ev->code] = (uint8_t)pressed;
                int is_meta = (ev->code == KEY_LEFTMETA || ev->code == KEY_RIGHTMETA);
                if (is_meta) {
                    if (pressed) {
                        if (!meta_down_l && !meta_down_r) meta_used_combo = 0;
                        if (ev->code == KEY_LEFTMETA) meta_down_l = 1;
                        else meta_down_r = 1;
                        send_wlr_key_locked(ts, ev->code, 1);
                    } else {
                        int was_tap = (meta_down_l || meta_down_r) && !meta_used_combo;
                        if (ev->code == KEY_LEFTMETA) meta_down_l = 0;
                        else meta_down_r = 0;
                        send_wlr_key_locked(ts, ev->code, 0);
                        /* Tap puro em Win -> envia F23 para abrir/fechar Menu Iniciar fuzzel sem engolir W-* */
                        if (was_tap && !meta_down_l && !meta_down_r) {
                            send_wlr_key_locked(next_ts_locked(), KEY_F23, 1);
                            send_wlr_key_locked(next_ts_locked(), KEY_F23, 0);
                            if (is_debug()) shim_log("WIN_TAP -> F23\n");
                        }
                        if (!meta_down_l && !meta_down_r) meta_used_combo = 0;
                    }
                } else {
                    if (pressed && (meta_down_l || meta_down_r)) meta_used_combo = 1;
                    send_wlr_key_locked(ts, ev->code, pressed);
                }
                if (is_debug()) shim_log("KEY code=%u val=%d meta_l=%d meta_r=%d combo=%d\n", ev->code, ev->value, meta_down_l, meta_down_r, meta_used_combo);
                wl_flush_and_drain_locked();
            }
            break;
        case EV_REL:
            if (ev->code == REL_X) {
                ps->rel_dx += ev->value;
                ps->rel_dirty = 1;
            } else if (ev->code == REL_Y) {
                ps->rel_dy += ev->value;
                ps->rel_dirty = 1;
            } else if (ev->code == REL_WHEEL) {
                zwlr_virtual_pointer_v1_axis_source(vptr, WL_POINTER_AXIS_SOURCE_WHEEL);
                zwlr_virtual_pointer_v1_axis_discrete(vptr, ts, WL_POINTER_AXIS_VERTICAL_SCROLL,
                                                      wl_fixed_from_double(-(double)ev->value * 15.0), -ev->value);
                zwlr_virtual_pointer_v1_frame(vptr);
                wl_flush_and_drain_locked();
            } else if (ev->code == REL_HWHEEL) {
                zwlr_virtual_pointer_v1_axis_source(vptr, WL_POINTER_AXIS_SOURCE_WHEEL);
                zwlr_virtual_pointer_v1_axis_discrete(vptr, ts, WL_POINTER_AXIS_HORIZONTAL_SCROLL,
                                                      wl_fixed_from_double(-(double)ev->value * 15.0), -ev->value);
                zwlr_virtual_pointer_v1_frame(vptr);
                wl_flush_and_drain_locked();
            }
            break;
        case EV_ABS:
            if (ev->code == ABS_X) { ps->cur_x = ev->value; ps->abs_dirty = 1; }
            else if (ev->code == ABS_Y) { ps->cur_y = ev->value; ps->abs_dirty = 1; }
            break;
        case EV_SYN:
            if (ev->code == SYN_REPORT) {
                int need_frame = 0;
                if (ps->rel_dirty) {
                    zwlr_virtual_pointer_v1_motion(vptr, ts,
                                                   wl_fixed_from_int(ps->rel_dx),
                                                   wl_fixed_from_int(ps->rel_dy));
                    ps->rel_dx = 0;
                    ps->rel_dy = 0;
                    ps->rel_dirty = 0;
                    need_frame = 1;
                }
                if (ps->abs_dirty) {
                    int min_x = abs_x->minimum;
                    int max_x = abs_x->maximum;
                    int min_y = abs_y->minimum;
                    int max_y = abs_y->maximum;
                    int ext_x = max_x - min_x;
                    int ext_y = max_y - min_y;
                    if (ext_x <= 0) { min_x = 0; ext_x = 65535; }
                    if (ext_y <= 0) { min_y = 0; ext_y = 65535; }
                    int px = ps->cur_x - min_x;
                    int py = ps->cur_y - min_y;
                    if (px < 0) px = 0;
                    if (px > ext_x) px = ext_x;
                    if (py < 0) py = 0;
                    if (py > ext_y) py = ext_y;
                    zwlr_virtual_pointer_v1_motion_absolute(vptr, ts,
                                                            (uint32_t)px, (uint32_t)py,
                                                            (uint32_t)ext_x, (uint32_t)ext_y);
                    ps->abs_dirty = 0;
                    need_frame = 1;
                }
                if (need_frame) {
                    zwlr_virtual_pointer_v1_frame(vptr);
                    wl_flush_and_drain_locked();
                }
            }
            break;
        case EV_MSC:
            break;
    }
    pthread_mutex_unlock(&wl_mtx);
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

static void handle_gp_ff_msg(const struct mgp_ff_msg *msg) {
    if (!msg || msg->magic != MGP_FF_MAGIC) return;
    if (msg->effect_id < 0 || msg->effect_id >= MGP_FF_MAX_EFFECTS) return;

    pthread_mutex_lock(&gp_mtx);
    int wfd = gp_owner_wfd;
    pthread_mutex_unlock(&gp_mtx);
    if (wfd < 0) return;

    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    gettimeofday(&ev.time, NULL);

    if (msg->op == MGP_FF_OP_UPLOAD) {
        struct ff_effect eff;
        memset(&eff, 0, sizeof(eff));
        eff.type = FF_RUMBLE;
        eff.id = msg->effect_id;
        eff.replay.length = msg->replay_length;
        eff.replay.delay = msg->replay_delay;
        eff.u.rumble.strong_magnitude = msg->strong_magnitude;
        eff.u.rumble.weak_magnitude = msg->weak_magnitude;

        pthread_mutex_lock(&ff_mtx);
        uint32_t req_id = ff_req_seq++;
        if (ff_req_seq == 0) ff_req_seq = 1;
        uint32_t slot = req_id % FF_PENDING_RING;
        ff_pending_upload[slot].valid = 1;
        ff_pending_upload[slot].req_id = req_id;
        ff_pending_upload[slot].old = ff_effects[msg->effect_id];
        ff_pending_upload[slot].effect = eff;
        ff_effects[msg->effect_id] = eff;
        int do_log = (ff_log_count < 30) ? (++ff_log_count) : 0;
        pthread_mutex_unlock(&ff_mtx);

        ev.type = EV_UINPUT;
        ev.code = UI_FF_UPLOAD;
        ev.value = (int32_t)req_id;
        if (real_write) { (void)real_write(wfd, &ev, sizeof(ev)); }
        if (do_log) {
            shim_log("GP_FF_UPLOAD req=%u id=%d strong=%u weak=%u len=%u\n",
                     req_id, msg->effect_id, msg->strong_magnitude, msg->weak_magnitude, msg->replay_length);
        }
    } else if (msg->op == MGP_FF_OP_ERASE) {
        pthread_mutex_lock(&ff_mtx);
        uint32_t req_id = ff_req_seq++;
        if (ff_req_seq == 0) ff_req_seq = 1;
        uint32_t slot = req_id % FF_PENDING_RING;
        ff_pending_erase[slot].valid = 1;
        ff_pending_erase[slot].req_id = req_id;
        ff_pending_erase[slot].effect_id = (uint32_t)msg->effect_id;
        memset(&ff_effects[msg->effect_id], 0, sizeof(ff_effects[msg->effect_id]));
        int do_log = (ff_log_count < 30) ? (++ff_log_count) : 0;
        pthread_mutex_unlock(&ff_mtx);

        ev.type = EV_UINPUT;
        ev.code = UI_FF_ERASE;
        ev.value = (int32_t)req_id;
        if (real_write) { (void)real_write(wfd, &ev, sizeof(ev)); }
        if (do_log) shim_log("GP_FF_ERASE req=%u id=%d\n", req_id, msg->effect_id);
    } else if (msg->op == MGP_FF_OP_PLAY) {
        pthread_mutex_lock(&ff_mtx);
        int do_log = (ff_log_count < 30) ? (++ff_log_count) : 0;
        pthread_mutex_unlock(&ff_mtx);

        ev.type = EV_FF;
        ev.code = (uint16_t)msg->effect_id;
        ev.value = msg->play_value;
        if (real_write) { (void)real_write(wfd, &ev, sizeof(ev)); }
        if (do_log) shim_log("GP_FF_PLAY id=%d val=%d\n", msg->effect_id, msg->play_value);
    }
}

static void *gp_accept_loop(void *arg) {
    (void)arg;
    while (1) {
        struct pollfd pfds[1 + MAX_CLIENTS];
        int pmap[1 + MAX_CLIENTS];
        int nfds = 0;

        pthread_mutex_lock(&gp_mtx);
        int srv = gp_srv_fd;
        int run = gp_accept_running;
        if (run && srv >= 0) {
            pfds[nfds].fd = srv;
            pfds[nfds].events = POLLIN;
            pfds[nfds].revents = 0;
            pmap[nfds] = -1;
            nfds++;
            for (int i = 0; i < MAX_CLIENTS; i++) {
                if (gp_clients[i] >= 0) {
                    pfds[nfds].fd = gp_clients[i];
                    pfds[nfds].events = POLLIN;
                    pfds[nfds].revents = 0;
                    pmap[nfds] = i;
                    nfds++;
                }
            }
        }
        pthread_mutex_unlock(&gp_mtx);
        if (!run || srv < 0) break;

        int pr = poll(pfds, (nfds_t)nfds, 100);
        if (pr <= 0) continue;

        for (int p = 0; p < nfds; p++) {
            if (!(pfds[p].revents & (POLLIN | POLLHUP | POLLERR))) continue;
            if (pmap[p] == -1) {
                while (1) {
                    int cfd = accept4(srv, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
                    if (cfd < 0) break;
                    pthread_mutex_lock(&gp_mtx);
                    int placed = 0;
                    for (int i = 0; i < MAX_CLIENTS; i++) {
                        if (gp_clients[i] < 0) {
                            gp_clients[i] = cfd;
                            gp_rx[i].len = 0;
                            placed = 1;
                            break;
                        }
                    }
                    pthread_mutex_unlock(&gp_mtx);
                    if (!placed) real_close(cfd);
                }
            } else {
                int idx = pmap[p];
                int cfd = pfds[p].fd;
                int drop = 0;
                struct mgp_ff_msg msgs[8];
                int nmsgs = 0;

                pthread_mutex_lock(&gp_mtx);
                if (gp_clients[idx] == cfd) {
                    while (1) {
                        size_t need = sizeof(struct mgp_ff_msg) - gp_rx[idx].len;
                        ssize_t r = recv(cfd, gp_rx[idx].buf + gp_rx[idx].len, need, MSG_DONTWAIT);
                        if (r > 0) {
                            gp_rx[idx].len += (size_t)r;
                            if (gp_rx[idx].len == sizeof(struct mgp_ff_msg)) {
                                if (nmsgs < 8) {
                                    memcpy(&msgs[nmsgs++], gp_rx[idx].buf, sizeof(struct mgp_ff_msg));
                                }
                                gp_rx[idx].len = 0;
                            }
                            if (nmsgs >= 8) break;
                        } else if (r == 0) {
                            drop = 1;
                            break;
                        } else {
                            if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) drop = 1;
                            break;
                        }
                    }
                    if (drop) {
                        real_close(cfd);
                        gp_clients[idx] = -1;
                        gp_rx[idx].len = 0;
                    }
                }
                pthread_mutex_unlock(&gp_mtx);

                for (int m = 0; m < nmsgs; m++) {
                    handle_gp_ff_msg(&msgs[m]);
                }
            }
        }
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
        int srv = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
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
    gp_owner_wfd = d->write_end;
    pthread_mutex_unlock(&gp_mtx);
    shim_log("GP_START fd=%d wfd=%d name='%s' dev=%s (FF_RUMBLE=1)\n", d->fd, d->write_end, d->name, MGP_DEV_PATH);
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
    gp_owner_wfd = -1;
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

    int rc = 0, trigger_gp_start = 0, trigger_gp_stop = 0, trigger_kbd_release = 0;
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
            if (d->has_kbd_keys) trigger_kbd_release = 1;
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
            break;
        case UI_BEGIN_FF_UPLOAD: {
            struct uinput_ff_upload *up = (struct uinput_ff_upload *)arg;
            if (up) {
                pthread_mutex_lock(&ff_mtx);
                uint32_t slot = up->request_id % FF_PENDING_RING;
                if (ff_pending_upload[slot].valid && ff_pending_upload[slot].req_id == up->request_id) {
                    up->effect = ff_pending_upload[slot].effect;
                    up->old = ff_pending_upload[slot].old;
                    up->retval = 0;
                    ff_pending_upload[slot].valid = 0;
                    if (ff_log_count < 30) {
                        ff_log_count++;
                        shim_log("UI_BEGIN_FF_UPLOAD req=%u id=%d strong=%u weak=%u\n",
                                 up->request_id, up->effect.id,
                                 up->effect.u.rumble.strong_magnitude,
                                 up->effect.u.rumble.weak_magnitude);
                    }
                } else {
                    up->retval = -EINVAL;
                }
                pthread_mutex_unlock(&ff_mtx);
            }
            break;
        }
        case UI_END_FF_UPLOAD:
            break;
        case UI_BEGIN_FF_ERASE: {
            struct uinput_ff_erase *er = (struct uinput_ff_erase *)arg;
            if (er) {
                pthread_mutex_lock(&ff_mtx);
                uint32_t slot = er->request_id % FF_PENDING_RING;
                if (ff_pending_erase[slot].valid && ff_pending_erase[slot].req_id == er->request_id) {
                    er->effect_id = ff_pending_erase[slot].effect_id;
                    er->retval = 0;
                    ff_pending_erase[slot].valid = 0;
                } else {
                    er->retval = -EINVAL;
                }
                pthread_mutex_unlock(&ff_mtx);
            }
            break;
        }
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
    if (trigger_kbd_release) {
        pthread_mutex_lock(&wl_mtx);
        release_all_keys_locked();
        pthread_mutex_unlock(&wl_mtx);
    }
    return rc;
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

    int idx = (int)(d - devs);
    int is_gp = d->is_gamepad;
    int is_created = d->created;
    struct input_absinfo abs_x = d->absinfo[ABS_X];
    struct input_absinfo abs_y = d->absinfo[ABS_Y];
    /* Solta dev_mtx ANTES de qualquer chamada wl, xkb, close ou open para evitar self-deadlock */
    pthread_mutex_unlock(&dev_mtx);

    if (is_gp) {
        if (is_created && count >= sizeof(struct input_event)) gp_broadcast_events(buf, count);
        return (ssize_t)count;
    }

    size_t consumed = 0;
    while (consumed + sizeof(struct input_event) <= count) {
        const struct input_event *ev = (const struct input_event *)((const char *)buf + consumed);
        if (is_created) handle_wlr_event(idx, &abs_x, &abs_y, ev);
        consumed += sizeof(struct input_event);
    }
    return (ssize_t)consumed;
}

int close(int fd) {
    init_real();
    pthread_mutex_lock(&dev_mtx);
    struct uidev *d = find_dev_locked(fd);
    if (!d) { pthread_mutex_unlock(&dev_mtx); return real_close(fd); }
    int idx = (int)(d - devs);
    int rfd = d->fd, wfd = d->write_end, is_gp = d->is_gamepad, has_kbd = d->has_kbd_keys;
    d->used = 0; d->fd = -1; d->write_end = -1;
    pthread_mutex_unlock(&dev_mtx);

    pthread_mutex_lock(&wl_mtx);
    memset(&ptr_states[idx], 0, sizeof(ptr_states[idx]));
    if (has_kbd) release_all_keys_locked();
    pthread_mutex_unlock(&wl_mtx);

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
