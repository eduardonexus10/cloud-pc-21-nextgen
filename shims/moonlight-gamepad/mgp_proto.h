#ifndef MGP_PROTO_H
#define MGP_PROTO_H

#include <stdint.h>
#include <stdio.h>
#include <linux/input.h>

#define MGP_MAGIC          0x4D475032U  /* "MGP2" (com suporte a EV_FF/FF_RUMBLE) */
#define MGP_FF_MAGIC       0x4D464631U  /* "MFF1" */
#define MGP_FF_MAX_EFFECTS 16
#define MGP_SHM_PATH       "/dev/shm/moonlight_gamepad0"
#define MGP_SOCK_PATH      "/tmp/moonlight_gamepad0.sock"
#define MGP_DEV_PATH       "/dev/input/event31"

#define MGP_EV_BYTES   ((EV_MAX  + 7) / 8 + 1)
#define MGP_KEY_BYTES  ((KEY_MAX + 7) / 8 + 1)
#define MGP_ABS_BYTES  ((ABS_MAX + 7) / 8 + 1)
#define MGP_FF_BYTES   ((FF_MAX  + 7) / 8 + 1)

enum mgp_ff_op {
    MGP_FF_OP_UPLOAD = 1,
    MGP_FF_OP_ERASE  = 2,
    MGP_FF_OP_PLAY   = 3
};

struct mgp_ff_msg {
    uint32_t magic;
    uint16_t op;
    int16_t  effect_id;
    uint16_t strong_magnitude;
    uint16_t weak_magnitude;
    uint16_t replay_length;
    uint16_t replay_delay;
    int32_t  play_value;
};

struct mgp_shm {
    uint32_t magic;
    uint32_t connected;
    struct input_id id;
    char name[80];
    uint8_t ev_bits[MGP_EV_BYTES];
    uint8_t key_bits[MGP_KEY_BYTES];
    uint8_t abs_bits[MGP_ABS_BYTES];
    uint8_t ff_bits[MGP_FF_BYTES];
    uint32_t ff_effects_max;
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
    mgp_set_bit(s->ev_bits, sizeof(s->ev_bits), EV_FF);

    mgp_set_bit(s->ff_bits, sizeof(s->ff_bits), FF_RUMBLE);
    s->ff_effects_max = MGP_FF_MAX_EFFECTS;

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
