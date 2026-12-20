#ifndef MGP_PROTO_H
#define MGP_PROTO_H

#include <stdint.h>
#include <linux/input.h>

#define MGP_MAGIC     0x4D475031U  /* "MGP1" */
#define MGP_SHM_PATH  "/dev/shm/moonlight_gamepad0"
#define MGP_SOCK_PATH "/tmp/moonlight_gamepad0.sock"
#define MGP_DEV_PATH  "/dev/input/event31"

#define MGP_EV_BYTES   ((EV_MAX  + 7) / 8 + 1)
#define MGP_KEY_BYTES  ((KEY_MAX + 7) / 8 + 1)
#define MGP_ABS_BYTES  ((ABS_MAX + 7) / 8 + 1)

struct mgp_shm {
    uint32_t magic;
    uint32_t connected;
    struct input_id id;
    char name[80];
    uint8_t ev_bits[MGP_EV_BYTES];
    uint8_t key_bits[MGP_KEY_BYTES];
    uint8_t abs_bits[MGP_ABS_BYTES];
    uint8_t key_state[MGP_KEY_BYTES];
    struct input_absinfo absinfo[ABS_CNT];
};

static inline void mgp_set_bit(uint8_t *arr, size_t arr_len, unsigned int bit) {
    size_t idx = bit / 8;
    if (idx < arr_len) arr[idx] |= (uint8_t)(1U << (bit % 8));
}

static inline void mgp_clear_bit(uint8_t *arr, size_t arr_len, unsigned int bit) {
    size_t idx = bit / 8;
    if (idx < arr_len) arr[idx] &= (uint8_t)~(1U << (bit % 8));
}

static inline void mgp_init_x360_defaults(struct mgp_shm *s) {
    int i;
    s->magic = MGP_MAGIC;
    s->id.bustype = BUS_USB;
    s->id.vendor  = 0x045e;
    s->id.product = 0x028e;
    s->id.version = 0x0110;
    snprintf(s->name, sizeof(s->name), "Microsoft X-Box 360 pad");

    mgp_set_bit(s->ev_bits, sizeof(s->ev_bits), EV_SYN);
    mgp_set_bit(s->ev_bits, sizeof(s->ev_bits), EV_KEY);
    mgp_set_bit(s->ev_bits, sizeof(s->ev_bits), EV_ABS);

    static const unsigned int btns[] = {
        BTN_SOUTH, BTN_EAST, BTN_NORTH, BTN_WEST,
        BTN_TL, BTN_TR, BTN_SELECT, BTN_START, BTN_MODE,
        BTN_THUMBL, BTN_THUMBR
    };
    for (i = 0; i < (int)(sizeof(btns)/sizeof(btns[0])); i++)
        mgp_set_bit(s->key_bits, sizeof(s->key_bits), btns[i]);

    static const unsigned int axes[] = {
        ABS_X, ABS_Y, ABS_Z, ABS_RX, ABS_RY, ABS_RZ, ABS_HAT0X, ABS_HAT0Y
    };
    for (i = 0; i < (int)(sizeof(axes)/sizeof(axes[0])); i++)
        mgp_set_bit(s->abs_bits, sizeof(s->abs_bits), axes[i]);

    const unsigned int sticks[] = { ABS_X, ABS_Y, ABS_RX, ABS_RY };
    for (i = 0; i < 4; i++) {
        s->absinfo[sticks[i]].minimum = -32768;
        s->absinfo[sticks[i]].maximum =  32767;
        s->absinfo[sticks[i]].fuzz    = 16;
        s->absinfo[sticks[i]].flat    = 128;
    }
    s->absinfo[ABS_Z].minimum  = 0; s->absinfo[ABS_Z].maximum  = 255;
    s->absinfo[ABS_RZ].minimum = 0; s->absinfo[ABS_RZ].maximum = 255;
    s->absinfo[ABS_HAT0X].minimum = -1; s->absinfo[ABS_HAT0X].maximum = 1;
    s->absinfo[ABS_HAT0Y].minimum = -1; s->absinfo[ABS_HAT0Y].maximum = 1;
}

#endif
