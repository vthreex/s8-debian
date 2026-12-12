/*
 * s8_osk.c - Framebuffer Touch On-Screen Keyboard + Live s6e3ha6 OLED Tuner
 * Target: Samsung Galaxy S8 (dreamlte, 1440x2960 simplefb + s6sy761 + DSIM0)
 *
 * Controls:
 *   - Touch screen: Full 5-row QWERTY keyboard (uinput -> /dev/tty1)
 *   - POS key:      Toggle TOP compact layout (above green zone) <-> FULL layout
 *   - Volume Up:    Step OLED brightness/AOR UP (13 real s6e3ha6 presets + HLPM)
 *   - Volume Down:  Step OLED brightness/AOR DOWN
 *   - Bixby button: Live AOD enter->exit OLED reset + redraw OSK
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

/* Compact 8x8 ASCII bitmap font (32..126) */
static const uint8_t font8x8[96][8] = {
    [' ' - 32] = {0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00},
    ['!' - 32] = {0x18,0x3C,0x3C,0x18,0x18,0x00,0x18,0x00},
    ['"' - 32] = {0x6C,0x6C,0x48,0x00,0x00,0x00,0x00,0x00},
    ['#' - 32] = {0x6C,0x6C,0xFE,0x6C,0xFE,0x6C,0x6C,0x00},
    ['$' - 32] = {0x18,0x7E,0xC0,0x7C,0x06,0xFC,0x18,0x00},
    ['%' - 32] = {0x00,0xC6,0xCC,0x18,0x30,0x66,0xC6,0x00},
    ['&' - 32] = {0x38,0x6C,0x38,0x76,0xDC,0xCC,0x76,0x00},
    ['\'' - 32]= {0x18,0x18,0x30,0x00,0x00,0x00,0x00,0x00},
    ['(' - 32] = {0x0C,0x18,0x30,0x30,0x30,0x18,0x0C,0x00},
    [')' - 32] = {0x30,0x18,0x0C,0x0C,0x0C,0x18,0x30,0x00},
    ['*' - 32] = {0x00,0x66,0x3C,0xFF,0x3C,0x66,0x00,0x00},
    ['+' - 32] = {0x00,0x18,0x18,0x7E,0x18,0x18,0x00,0x00},
    [',' - 32] = {0x00,0x00,0x00,0x00,0x00,0x18,0x18,0x30},
    ['-' - 32] = {0x00,0x00,0x00,0x7E,0x00,0x00,0x00,0x00},
    ['.' - 32] = {0x00,0x00,0x00,0x00,0x00,0x18,0x18,0x00},
    ['/' - 32] = {0x06,0x0C,0x18,0x30,0x60,0xC0,0x80,0x00},
    ['0' - 32] = {0x7C,0xC6,0xCE,0xDE,0xF6,0xE6,0x7C,0x00},
    ['1' - 32] = {0x18,0x38,0x18,0x18,0x18,0x18,0x7E,0x00},
    ['2' - 32] = {0x7C,0xC6,0x06,0x1C,0x30,0x60,0xFE,0x00},
    ['3' - 32] = {0x7C,0xC6,0x06,0x3C,0x06,0xC6,0x7C,0x00},
    ['4' - 32] = {0x0C,0x1C,0x3C,0x6C,0xFE,0x0C,0x0C,0x00},
    ['5' - 32] = {0xFE,0xC0,0xFC,0x06,0x06,0xC6,0x7C,0x00},
    ['6' - 32] = {0x3C,0x60,0xC0,0xFC,0xC6,0xC6,0x7C,0x00},
    ['7' - 32] = {0xFE,0xC6,0x0C,0x18,0x30,0x30,0x30,0x00},
    ['8' - 32] = {0x7C,0xC6,0xC6,0x7C,0xC6,0xC6,0x7C,0x00},
    ['9' - 32] = {0x7C,0xC6,0xC6,0x7E,0x06,0x0C,0x78,0x00},
    [':' - 32] = {0x00,0x18,0x18,0x00,0x00,0x18,0x18,0x00},
    [';' - 32] = {0x00,0x18,0x18,0x00,0x00,0x18,0x18,0x30},
    ['<' - 32] = {0x0C,0x18,0x30,0x60,0x30,0x18,0x0C,0x00},
    ['=' - 32] = {0x00,0x00,0x7E,0x00,0x7E,0x00,0x00,0x00},
    ['>' - 32] = {0x60,0x30,0x18,0x0C,0x18,0x30,0x60,0x00},
    ['?' - 32] = {0x7C,0xC6,0x0C,0x18,0x18,0x00,0x18,0x00},
    ['@' - 32] = {0x7C,0xC6,0xDE,0xDE,0xDC,0xC0,0x7C,0x00},
    ['A' - 32] = {0x38,0x6C,0xC6,0xC6,0xFE,0xC6,0xC6,0x00},
    ['B' - 32] = {0xFC,0xC6,0xC6,0xFC,0xC6,0xC6,0xFC,0x00},
    ['C' - 32] = {0x7C,0xC6,0xC0,0xC0,0xC0,0xC6,0x7C,0x00},
    ['D' - 32] = {0xF8,0xCC,0xC6,0xC6,0xC6,0xCC,0xF8,0x00},
    ['E' - 32] = {0xFE,0xC0,0xC0,0xF8,0xC0,0xC0,0xFE,0x00},
    ['F' - 32] = {0xFE,0xC0,0xC0,0xF8,0xC0,0xC0,0xC0,0x00},
    ['G' - 32] = {0x7C,0xC6,0xC0,0xCE,0xC6,0xC6,0x7E,0x00},
    ['H' - 32] = {0xC6,0xC6,0xC6,0xFE,0xC6,0xC6,0xC6,0x00},
    ['I' - 32] = {0x7E,0x18,0x18,0x18,0x18,0x18,0x7E,0x00},
    ['J' - 32] = {0x1E,0x06,0x06,0x06,0xC6,0xC6,0x7C,0x00},
    ['K' - 32] = {0xC6,0xCC,0xD8,0xF0,0xD8,0xCC,0xC6,0x00},
    ['L' - 32] = {0xC0,0xC0,0xC0,0xC0,0xC0,0xC0,0xFE,0x00},
    ['M' - 32] = {0xC6,0xEE,0xFE,0xD6,0xC6,0xC6,0xC6,0x00},
    ['N' - 32] = {0xC6,0xE6,0xF6,0xDE,0xCE,0xC6,0xC6,0x00},
    ['O' - 32] = {0x7C,0xC6,0xC6,0xC6,0xC6,0xC6,0x7C,0x00},
    ['P' - 32] = {0xFC,0xC6,0xC6,0xFC,0xC0,0xC0,0xC0,0x00},
    ['Q' - 32] = {0x7C,0xC6,0xC6,0xC6,0xD6,0xDE,0x7C,0x06},
    ['R' - 32] = {0xFC,0xC6,0xC6,0xFC,0xD8,0xCC,0xC6,0x00},
    ['S' - 32] = {0x7C,0xC6,0xC0,0x7C,0x06,0xC6,0x7C,0x00},
    ['T' - 32] = {0xFE,0x18,0x18,0x18,0x18,0x18,0x18,0x00},
    ['U' - 32] = {0xC6,0xC6,0xC6,0xC6,0xC6,0xC6,0x7C,0x00},
    ['V' - 32] = {0xC6,0xC6,0xC6,0xC6,0x6C,0x38,0x10,0x00},
    ['W' - 32] = {0xC6,0xC6,0xC6,0xD6,0xFE,0xEE,0xC6,0x00},
    ['X' - 32] = {0xC6,0x6C,0x38,0x10,0x38,0x6C,0xC6,0x00},
    ['Y' - 32] = {0xC6,0xC6,0x6C,0x38,0x18,0x18,0x18,0x00},
    ['Z' - 32] = {0xFE,0x0C,0x18,0x30,0x60,0xC0,0xFE,0x00},
    ['[' - 32] = {0x3C,0x30,0x30,0x30,0x30,0x30,0x3C,0x00},
    ['\\' - 32]= {0xC0,0x60,0x30,0x18,0x0C,0x06,0x02,0x00},
    [']' - 32] = {0x3C,0x0C,0x0C,0x0C,0x0C,0x0C,0x3C,0x00},
    ['^' - 32] = {0x10,0x38,0x6C,0xC6,0x00,0x00,0x00,0x00},
    ['_' - 32] = {0x00,0x00,0x00,0x00,0x00,0x00,0xFE,0x00},
    ['`' - 32] = {0x30,0x18,0x0C,0x00,0x00,0x00,0x00,0x00},
    ['a' - 32] = {0x00,0x00,0x78,0x0C,0x7C,0xCC,0x76,0x00},
    ['b' - 32] = {0xC0,0xC0,0xDC,0xE6,0xC6,0xE6,0xDC,0x00},
    ['c' - 32] = {0x00,0x00,0x7C,0xC6,0xC0,0xC6,0x7C,0x00},
    ['d' - 32] = {0x06,0x06,0x76,0xCE,0xC6,0xCE,0x76,0x00},
    ['e' - 32] = {0x00,0x00,0x7C,0xC6,0xFE,0xC0,0x7C,0x00},
    ['f' - 32] = {0x1C,0x30,0x7C,0x30,0x30,0x30,0x30,0x00},
    ['g' - 32] = {0x00,0x00,0x76,0xCE,0xC6,0x7E,0x06,0x7C},
    ['h' - 32] = {0xC0,0xC0,0xDC,0xE6,0xC6,0xC6,0xC6,0x00},
    ['i' - 32] = {0x18,0x00,0x38,0x18,0x18,0x18,0x3C,0x00},
    ['j' - 32] = {0x0C,0x00,0x1C,0x0C,0x0C,0x0C,0xCC,0x78},
    ['k' - 32] = {0xC0,0xC0,0xCC,0xD8,0xF0,0xD8,0xCC,0x00},
    ['l' - 32] = {0x38,0x18,0x18,0x18,0x18,0x18,0x3C,0x00},
    ['m' - 32] = {0x00,0x00,0xEC,0xFE,0xD6,0xC6,0xC6,0x00},
    ['n' - 32] = {0x00,0x00,0xDC,0xE6,0xC6,0xC6,0xC6,0x00},
    ['o' - 32] = {0x00,0x00,0x7C,0xC6,0xC6,0xC6,0x7C,0x00},
    ['p' - 32] = {0x00,0x00,0xDC,0xE6,0xC6,0xFC,0xC0,0xC0},
    ['q' - 32] = {0x00,0x00,0x76,0xCE,0xC6,0x7E,0x06,0x06},
    ['r' - 32] = {0x00,0x00,0xDC,0xE6,0xC0,0xC0,0xC0,0x00},
    ['s' - 32] = {0x00,0x00,0x7E,0xC0,0x7C,0x06,0xFC,0x00},
    ['t' - 32] = {0x30,0x30,0x7C,0x30,0x30,0x36,0x1C,0x00},
    ['u' - 32] = {0x00,0x00,0xC6,0xC6,0xC6,0xCE,0x76,0x00},
    ['v' - 32] = {0x00,0x00,0xC6,0xC6,0x6C,0x38,0x10,0x00},
    ['w' - 32] = {0x00,0x00,0xC6,0xC6,0xD6,0xFE,0x6C,0x00},
    ['x' - 32] = {0x00,0x00,0xC6,0x6C,0x38,0x6C,0xC6,0x00},
    ['y' - 32] = {0x00,0x00,0xC6,0xC6,0xC6,0x7E,0x06,0x7C},
    ['z' - 32] = {0x00,0x00,0xFE,0x0C,0x38,0x60,0xFE,0x00},
    ['{' - 32] = {0x0E,0x18,0x18,0x70,0x18,0x18,0x0E,0x00},
    ['|' - 32] = {0x18,0x18,0x18,0x18,0x18,0x18,0x18,0x00},
    ['}' - 32] = {0x70,0x18,0x18,0x0E,0x18,0x18,0x70,0x00},
    ['~' - 32] = {0x76,0xDC,0x00,0x00,0x00,0x00,0x00,0x00},
};

/* =========================================================================
 * Exynos 8895 DECON_F (0x12860000) & DSIM0 (0x12870000) Live OLED Control
 * ========================================================================= */
#define DECON_F_PHYS       0x12860000UL
#define DSIM0_PHYS         0x12870000UL
#define HW_SW_TRIG_CONTROL 0x70
#define DSIM_INTSRC        0x50
#define DSIM_PKTHDR        0x58
#define DSIM_PAYLOAD       0x5C
#define DSIM_FIFOCTRL      0x68
#define DSIM_CMD_CONFIG    0x80

static volatile uint32_t *decon_mmio = NULL;
static volatile uint32_t *dsim_mmio  = NULL;

typedef struct {
    const char *name;
    int is_hlpm;
    uint8_t aor_hi;
    uint8_t aor_lo;
    uint8_t elvss;
} OledPreset;

static const OledPreset oled_presets[] = {
    {"HLPM60", 1, 0x0B, 0x80, 0x0A}, /* 0: AOD HLPM 60nit mode */
    {"5%",     0, 0x0B, 0x51, 0x08}, /* 1 */
    {"10%",    0, 0x0A, 0xAD, 0x0F}, /* 2 */
    {"20%",    0, 0x09, 0x70, 0x17}, /* 3 */
    {"30%",    0, 0x07, 0xCA, 0x17}, /* 4 */
    {"40%",    0, 0x06, 0x0E, 0x17}, /* 5 */
    {"50%",    0, 0x04, 0x7F, 0x16}, /* 6 */
    {"65%",    0, 0x03, 0x0F, 0x12}, /* 7 */
    {"75%",    0, 0x01, 0x6D, 0x11}, /* 8 */
    {"85%",    0, 0x00, 0xCE, 0x0B}, /* 9 */
    {"95%",    0, 0x00, 0x32, 0x0B}, /* 10 */
    {"100%",   0, 0x00, 0x0C, 0x0A}, /* 11 */
    {"HBM",    0, 0x00, 0x0C, 0x00}, /* 12 */
};
#define NUM_PRESETS ((int)(sizeof(oled_presets)/sizeof(oled_presets[0])))
static int cur_preset = 11;
static int cur_in_hlpm = 0;

static void mmio_init(void) {
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) {
        fprintf(stderr, "s8-osk: /dev/mem open failed: %s\n", strerror(errno));
        return;
    }
    void *m1 = mmap(NULL, 0x1000, PROT_READ | PROT_WRITE, MAP_SHARED, fd, DECON_F_PHYS);
    void *m2 = mmap(NULL, 0x1000, PROT_READ | PROT_WRITE, MAP_SHARED, fd, DSIM0_PHYS);
    close(fd);
    if (m1 != MAP_FAILED && m2 != MAP_FAILED) {
        decon_mmio = (volatile uint32_t *)m1;
        dsim_mmio  = (volatile uint32_t *)m2;
        fprintf(stderr, "s8-osk: DSIM0+DECON_F mapped via /dev/mem!\n");
    } else {
        fprintf(stderr, "s8-osk: /dev/mem mmap failed: %s\n", strerror(errno));
    }
}

static inline uint32_t r32(volatile uint32_t *base, uint32_t off) {
    return base[off / 4];
}
static inline void w32(volatile uint32_t *base, uint32_t off, uint32_t val) {
    base[off / 4] = val;
    __asm__ volatile("dsb sy" ::: "memory");
}

static void dsim_wait_empty(void) {
    uint32_t mask = (1u << 10) | (1u << 8);
    for (int i = 0; i < 150000; i++) {
        if ((r32(dsim_mmio, DSIM_FIFOCTRL) & mask) == mask) return;
    }
}

static void dsim_send(const uint8_t *cmd, uint32_t len) {
    if (!dsim_mmio || !cmd || len == 0) return;
    dsim_wait_empty();
    w32(dsim_mmio, DSIM_INTSRC, 1u << 28);
    if (len == 1) {
        w32(dsim_mmio, DSIM_PKTHDR, 0x05u | ((uint32_t)cmd[0] << 8));
    } else if (len == 2) {
        w32(dsim_mmio, DSIM_PKTHDR, 0x15u | ((uint32_t)cmd[0] << 8) | ((uint32_t)cmd[1] << 16));
    } else {
        for (uint32_t pos = 0; pos < len; pos += 4) {
            uint32_t w = 0;
            for (uint32_t b = 0; b < 4 && pos + b < len; b++)
                w |= ((uint32_t)cmd[pos + b]) << (b * 8);
            w32(dsim_mmio, DSIM_PAYLOAD, w);
        }
        w32(dsim_mmio, DSIM_PKTHDR, 0x39u | ((len & 0xffu) << 8) | (((len >> 8) & 0xffu) << 16));
    }
    dsim_wait_empty();
}
#define DSEND(a) dsim_send((a), sizeof(a))

static void oled_apply_preset(int idx, int force_aod_reset) {
    if (!decon_mmio || !dsim_mmio) return;
    if (idx < 0) idx = 0;
    if (idx >= NUM_PRESETS) idx = NUM_PRESETS - 1;
    cur_preset = idx;
    const OledPreset *p = &oled_presets[idx];

    static const uint8_t key1_en[]      = { 0x9F, 0xA5, 0xA5 };
    static const uint8_t key1_dis[]     = { 0x9F, 0x5A, 0x5A };
    static const uint8_t key2_en[]      = { 0xF0, 0x5A, 0x5A };
    static const uint8_t key2_dis[]     = { 0xF0, 0xA5, 0xA5 };
    static const uint8_t gamma_upd[]    = { 0xF7, 0x03 };
    static const uint8_t lpm_aor[]      = { 0xB1, 0x0B, 0x80 };
    static const uint8_t lpm_on_ltps[]  = {
        0xCB,
        0x04, 0x01, 0x00, 0x00, 0x00, 0x60, 0x80, 0x00,
        0x00, 0x0C, 0x06, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x1D, 0x9C, 0x00, 0x00, 0x00, 0x00, 0x0A,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xDB
    };
    static const uint8_t lpm_nit_60[]   = { 0xBB, 0x15, 0x0C, 0x0B, 0x10, 0x4F, 0x04 };
    static const uint8_t lpm_mode_60[]  = { 0x53, 0x02 };
    static const uint8_t irc_off[]      = { 0xB8, 0x00, 0x00 };
    static const uint8_t lpm_off_n0[]   = { 0xB0, 0x02 };
    static const uint8_t lpm_off_n1[]   = { 0xBB, 0xBB, 0x4F };
    static const uint8_t lpm_off_ltps[] = {
        0xCB,
        0x04, 0x01, 0x00, 0x00, 0x00, 0x60, 0x80, 0x00,
        0x00, 0x0C, 0x06, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x1D, 0x9C, 0x00, 0x00, 0x00, 0x00, 0x0A,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xB8
    };
    static const uint8_t exit_alpm[]    = { 0x53, 0x00 };
    static const uint8_t vgh_vint[]     = { 0xF4, 0xEB, 0x17 };
    static const uint8_t acl_off[]      = { 0x55, 0x00 };
    static const uint8_t disp_on[]      = { 0x29 };

    /* Pause DECON continuous trigger cleanly while sending DSI commands */
    w32(decon_mmio, HW_SW_TRIG_CONTROL, 0x0000);
    usleep(22000);

    uint32_t saved_cfg = r32(dsim_mmio, DSIM_CMD_CONFIG);
    w32(dsim_mmio, DSIM_CMD_CONFIG, saved_cfg & ~((1u << 16) | (1u << 8)));

    if (p->is_hlpm || force_aod_reset) {
        DSEND(key2_en);
        DSEND(lpm_aor);
        DSEND(gamma_upd);
        DSEND(key2_dis);
        usleep(20000);

        DSEND(key2_en);
        DSEND(lpm_on_ltps);
        DSEND(gamma_upd);
        DSEND(lpm_nit_60);
        DSEND(lpm_mode_60);
        DSEND(irc_off);
        DSEND(gamma_upd);
        DSEND(key2_dis);
        cur_in_hlpm = 1;
        if (force_aod_reset) usleep(350000);
    }

    if (!p->is_hlpm) {
        if (cur_in_hlpm || force_aod_reset) {
            DSEND(key2_en);
            DSEND(lpm_off_n0);
            DSEND(lpm_off_n1);
            DSEND(gamma_upd);
            DSEND(key2_dis);
            usleep(40000);

            DSEND(key2_en);
            DSEND(lpm_off_ltps);
            DSEND(gamma_upd);
            DSEND(exit_alpm);
            DSEND(key2_dis);
            cur_in_hlpm = 0;
        }

        uint8_t aor_cmd[3] = { 0xB1, p->aor_hi, p->aor_lo };
        uint8_t elvss_cmd[25] = {
            0xB5, 0x19, 0xDC, p->elvss,
            0x01, 0x01, 0x34, 0x67, 0x9A, 0xCD, 0x01, 0x22,
            0x33, 0x44, 0x00, 0x00, 0x08, 0x88, 0xFF, 0x0F,
            0x01, 0x11, 0x11, 0x10, 0x0C
        };
        DSEND(key2_en);
        DSEND(aor_cmd);
        DSEND(elvss_cmd);
        DSEND(vgh_vint);
        DSEND(acl_off);
        DSEND(gamma_upd);
        DSEND(key2_dis);
    }

    DSEND(key1_en);
    DSEND(disp_on);
    DSEND(key1_dis);

    w32(dsim_mmio, DSIM_CMD_CONFIG, saved_cfg);
    w32(decon_mmio, HW_SW_TRIG_CONTROL, 0x1281);
}

/* =========================================================================
 * On-Screen Keyboard Layout & Framebuffer Renderer
 * ========================================================================= */
#define ACT_SHIFT  -1
#define ACT_CTRL   -2
#define ACT_POS    -3
#define ACT_BL_DN  -4
#define ACT_BL_UP  -5
#define ACT_AOD    -6

typedef struct {
    const char *label;
    const char *slabel;
    int code;
    int w_units;
} KeyDef;

typedef struct {
    int x, y, w, h;
    KeyDef def;
} KeyRect;

static const KeyDef row0[] = {
    {"ESC","ESC", KEY_ESC, 12}, {"1","!", KEY_1, 10}, {"2","@", KEY_2, 10},
    {"3","#", KEY_3, 10}, {"4","$", KEY_4, 10}, {"5","%", KEY_5, 10},
    {"6","^", KEY_6, 10}, {"7","&", KEY_7, 10}, {"8","*", KEY_8, 10},
    {"9","(", KEY_9, 10}, {"0",")", KEY_0, 10}, {"-","_", KEY_MINUS, 10},
    {"=","+", KEY_EQUAL, 10}, {"BS","BS", KEY_BACKSPACE, 14}
};
static const KeyDef row1[] = {
    {"TAB","TAB", KEY_TAB, 13}, {"q","Q", KEY_Q, 10}, {"w","W", KEY_W, 10},
    {"e","E", KEY_E, 10}, {"r","R", KEY_R, 10}, {"t","T", KEY_T, 10},
    {"y","Y", KEY_Y, 10}, {"u","U", KEY_U, 10}, {"i","I", KEY_I, 10},
    {"o","O", KEY_O, 10}, {"p","P", KEY_P, 10}, {"[","{", KEY_LEFTBRACE, 10},
    {"]","}", KEY_RIGHTBRACE, 10}, {"\\","|", KEY_BACKSLASH, 11}
};
static const KeyDef row2[] = {
    {"CTL","CTL", ACT_CTRL, 15}, {"a","A", KEY_A, 10}, {"s","S", KEY_S, 10},
    {"d","D", KEY_D, 10}, {"f","F", KEY_F, 10}, {"g","G", KEY_G, 10},
    {"h","H", KEY_H, 10}, {"j","J", KEY_J, 10}, {"k","K", KEY_K, 10},
    {"l","L", KEY_L, 10}, {";",":", KEY_SEMICOLON, 10}, {"'","\"", KEY_APOSTROPHE, 10},
    {"ENT","RET", KEY_ENTER, 19}
};
static const KeyDef row3[] = {
    {"SHF","SHF", ACT_SHIFT, 16}, {"z","Z", KEY_Z, 10}, {"x","X", KEY_X, 10},
    {"c","C", KEY_C, 10}, {"v","V", KEY_V, 10}, {"b","B", KEY_B, 10},
    {"n","N", KEY_N, 10}, {"m","M", KEY_M, 10}, {",","<", KEY_COMMA, 10},
    {".",">", KEY_DOT, 10}, {"/","?", KEY_SLASH, 10}, {"`","~", KEY_GRAVE, 10},
    {"UP","UP", KEY_UP, 14}
};
static const KeyDef row4[] = {
    {"^C","^C", -10, 12}, {"BL-","BL-", ACT_BL_DN, 13}, {"BL+","BL+", ACT_BL_UP, 13},
    {"AOD","AOD", ACT_AOD, 13}, {"SPACE","SPACE", KEY_SPACE, 38},
    {"<","<", KEY_LEFT, 12}, {"DN","DN", KEY_DOWN, 12}, {">",">", KEY_RIGHT, 12},
    {"POS","POS", ACT_POS, 15}
};

static uint32_t *fb_mem = NULL;
static int fb_w = 1440, fb_h = 2960, fb_stride = 1440;
static KeyRect keys[128];
static int num_keys = 0;

/* layout_mode: 0 = TOP-COMPACT (y=1408..2240, flush above crack!), 1 = FULL (y=1936..2959) */
static int layout_mode = 0;
static int bar_y = 1408;
static int kbd_top_y = 1460;
static int kbd_bot_y = 2240;

static int mod_shift = 0;
static int mod_ctrl = 0;
static int active_key = -1;
static int last_tx = -1, last_ty = -1;
static char touch_name[48] = "searching...";

static void fill_rect(int x, int y, int w, int h, uint32_t col) {
    if (x < 0) { w += x; x = 0; }
    if (y < 0) { h += y; y = 0; }
    if (x + w > fb_w) w = fb_w - x;
    if (y + h > fb_h) h = fb_h - y;
    for (int j = 0; j < h; j++) {
        uint32_t *row = fb_mem + (y + j) * fb_stride + x;
        for (int i = 0; i < w; i++) row[i] = col;
    }
}

static void draw_rect_border(int x, int y, int w, int h, uint32_t col) {
    fill_rect(x, y, w, 3, col);
    fill_rect(x, y + h - 3, w, 3, col);
    fill_rect(x, y, 3, h, col);
    fill_rect(x + w - 3, y, 3, h, col);
}

static void draw_char(int x, int y, char c, int scale, uint32_t col) {
    if (c < 32 || c > 126) c = '?';
    const uint8_t *g = font8x8[(int)c - 32];
    for (int row = 0; row < 8; row++) {
        uint8_t bits = g[row];
        for (int col_i = 0; col_i < 8; col_i++) {
            if (bits & (0x80 >> col_i))
                fill_rect(x + col_i * scale, y + row * scale, scale, scale, col);
        }
    }
}

static void draw_text(int x, int y, const char *s, int scale, uint32_t col) {
    int cx = x;
    while (*s) {
        draw_char(cx, y, *s++, scale, col);
        cx += 8 * scale;
    }
}

static void build_layout(void) {
    if (layout_mode == 0) {
        /* TOP-COMPACT: sits flush right above the cracked bottom OLED stripe! */
        bar_y     = 1408;
        kbd_top_y = 1460;
        kbd_bot_y = 2240;
    } else {
        /* FULL: full-height terminal + bottom OSK */
        bar_y     = 1936;
        kbd_top_y = 1992;
        kbd_bot_y = fb_h;
    }

    const KeyDef *rows[5] = {row0, row1, row2, row3, row4};
    const int counts[5] = {
        sizeof(row0)/sizeof(row0[0]),
        sizeof(row1)/sizeof(row1[0]),
        sizeof(row2)/sizeof(row2[0]),
        sizeof(row3)/sizeof(row3[0]),
        sizeof(row4)/sizeof(row4[0])
    };
    num_keys = 0;
    int pad = 6;
    int total_h = kbd_bot_y - kbd_top_y;
    int row_h = (total_h - pad * 6) / 5;
    for (int r = 0; r < 5; r++) {
        int sum_u = 0;
        for (int i = 0; i < counts[r]; i++) sum_u += rows[r][i].w_units;
        int avail_w = fb_w - pad * (counts[r] + 1);
        int cx = pad;
        int cy = kbd_top_y + pad + r * (row_h + pad);
        for (int i = 0; i < counts[r]; i++) {
            int kw = (avail_w * rows[r][i].w_units) / sum_u;
            if (i == counts[r] - 1) kw = fb_w - pad - cx;
            keys[num_keys].x = cx;
            keys[num_keys].y = cy;
            keys[num_keys].w = kw;
            keys[num_keys].h = row_h;
            keys[num_keys].def = rows[r][i];
            num_keys++;
            cx += kw + pad;
        }
    }
}

static void draw_key(int idx, int pressed) {
    KeyRect *k = &keys[idx];
    uint32_t bg = 0xFF1A2028;
    uint32_t fg = 0xFFFFFFFF;
    uint32_t bd = 0xFF455568;

    if (k->def.code == ACT_SHIFT && mod_shift) bg = 0xFF007ACC;
    else if (k->def.code == ACT_CTRL && mod_ctrl) bg = 0xFFD9534F;
    else if (k->def.code == KEY_ENTER) bg = 0xFF1F6F50;
    else if (k->def.code == ACT_BL_DN || k->def.code == ACT_BL_UP || k->def.code == ACT_AOD || k->def.code == ACT_POS)
        bg = 0xFF3A2E58;
    else if (k->def.code < 0 || k->def.code == KEY_BACKSPACE || k->def.code == KEY_ESC || k->def.code == KEY_TAB)
        bg = 0xFF283240;

    if (pressed) {
        bg = 0xFF00D8E8;
        fg = 0xFF000000;
        bd = 0xFFFFFFFF;
    }

    fill_rect(k->x, k->y, k->w, k->h, bg);
    draw_rect_border(k->x, k->y, k->w, k->h, bd);

    const char *lbl = mod_shift ? k->def.slabel : k->def.label;
    int len = (int)strlen(lbl);
    int scale = (len <= 1) ? 4 : (len <= 3 ? 3 : 2);
    int tw = len * 8 * scale;
    int th = 8 * scale;
    int tx = k->x + (k->w - tw) / 2;
    int ty = k->y + (k->h - th) / 2;
    draw_text(tx, ty, lbl, scale, fg);
}

static void draw_keyboard(void) {
    /* Paint keyboard region dark */
    fill_rect(0, bar_y, fb_w, kbd_bot_y - bar_y, 0xFF0B0E12);
    fill_rect(0, bar_y, fb_w, 4, 0xFF00D8E8);

    /* In TOP-COMPACT mode, paint the damaged bottom area SOLID PURE BLACK (0 current!) */
    if (kbd_bot_y < fb_h) {
        fill_rect(0, kbd_bot_y, fb_w, fb_h - kbd_bot_y, 0xFF000000);
    }

    const OledPreset *p = &oled_presets[cur_preset];
    char status[140];
    snprintf(status, sizeof(status),
             "BL:%d/%d[%s] AOR=%02X%02X | POS:%s | %s | (%d,%d)",
             cur_preset, NUM_PRESETS - 1, p->name, p->aor_hi, p->aor_lo,
             layout_mode == 0 ? "TOP" : "FULL", touch_name, last_tx, last_ty);
    draw_text(14, bar_y + 16, status, 3, 0xFF9BE7FF);

    for (int i = 0; i < num_keys; i++)
        draw_key(i, i == active_key);
}

static void apply_tty_region(void) {
    int tfd = open("/dev/tty1", O_WRONLY | O_NONBLOCK);
    if (tfd >= 0) {
        const char *seq = (layout_mode == 0) ? "\033[3;43r" : "\033[3;59r";
        (void)write(tfd, seq, strlen(seq));
        close(tfd);
    }
}

static int setup_uinput(void) {
    int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
    if (fd < 0) return -1;
    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_EVBIT, EV_SYN);
    for (int k = 1; k < 248; k++)
        ioctl(fd, UI_SET_KEYBIT, k);

    struct uinput_setup usetup;
    memset(&usetup, 0, sizeof(usetup));
    usetup.id.bustype = BUS_VIRTUAL;
    usetup.id.vendor  = 0x1234;
    usetup.id.product = 0x5678;
    snprintf(usetup.name, sizeof(usetup.name), "s8-debian-osk");
    ioctl(fd, UI_DEV_SETUP, &usetup);
    ioctl(fd, UI_DEV_CREATE);
    return fd;
}

static void emit_ev(int ufd, uint16_t type, uint16_t code, int32_t val) {
    if (ufd < 0) return;
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.code = code;
    ev.value = val;
    (void)write(ufd, &ev, sizeof(ev));
}

static void send_key(int ufd, int code) {
    if (code == ACT_SHIFT) { mod_shift = !mod_shift; draw_keyboard(); return; }
    if (code == ACT_CTRL)  { mod_ctrl  = !mod_ctrl;  draw_keyboard(); return; }
    if (code == ACT_POS) {
        /* Clear old area to black before switching TOP <-> FULL */
        fill_rect(0, 1408, fb_w, fb_h - 1408, 0xFF000000);
        layout_mode = !layout_mode;
        build_layout();
        apply_tty_region();
        draw_keyboard();
        return;
    }
    if (code == ACT_BL_DN) {
        oled_apply_preset(cur_preset - 1, 0);
        draw_keyboard();
        return;
    }
    if (code == ACT_BL_UP) {
        oled_apply_preset(cur_preset + 1, 0);
        draw_keyboard();
        return;
    }
    if (code == ACT_AOD) {
        oled_apply_preset(cur_preset, 1);
        draw_keyboard();
        return;
    }
    if (code == -10) { /* Ctrl+C */
        emit_ev(ufd, EV_KEY, KEY_LEFTCTRL, 1); emit_ev(ufd, EV_SYN, SYN_REPORT, 0);
        emit_ev(ufd, EV_KEY, KEY_C, 1); emit_ev(ufd, EV_SYN, SYN_REPORT, 0);
        emit_ev(ufd, EV_KEY, KEY_C, 0); emit_ev(ufd, EV_SYN, SYN_REPORT, 0);
        emit_ev(ufd, EV_KEY, KEY_LEFTCTRL, 0); emit_ev(ufd, EV_SYN, SYN_REPORT, 0);
        return;
    }

    int use_shift = mod_shift;
    int use_ctrl = mod_ctrl;
    if (use_ctrl)  { emit_ev(ufd, EV_KEY, KEY_LEFTCTRL, 1);  emit_ev(ufd, EV_SYN, SYN_REPORT, 0); }
    if (use_shift) { emit_ev(ufd, EV_KEY, KEY_LEFTSHIFT, 1); emit_ev(ufd, EV_SYN, SYN_REPORT, 0); }

    emit_ev(ufd, EV_KEY, code, 1); emit_ev(ufd, EV_SYN, SYN_REPORT, 0);
    usleep(12000);
    emit_ev(ufd, EV_KEY, code, 0); emit_ev(ufd, EV_SYN, SYN_REPORT, 0);

    if (use_shift) { emit_ev(ufd, EV_KEY, KEY_LEFTSHIFT, 0); emit_ev(ufd, EV_SYN, SYN_REPORT, 0); }
    if (use_ctrl)  { emit_ev(ufd, EV_KEY, KEY_LEFTCTRL, 0);  emit_ev(ufd, EV_SYN, SYN_REPORT, 0); }

    if (mod_shift || mod_ctrl) {
        mod_shift = 0;
        mod_ctrl = 0;
        draw_keyboard();
    }
}

static int find_key_at(int x, int y) {
    for (int i = 0; i < num_keys; i++) {
        if (x >= keys[i].x && x < keys[i].x + keys[i].w &&
            y >= keys[i].y && y < keys[i].y + keys[i].h)
            return i;
    }
    return -1;
}

typedef struct {
    int fd;
    int is_touch;
    int is_gpio_keys;
    int min_x, max_x, min_y, max_y;
    int raw_x, raw_y;
    int touching;
    int slot;
    int active_slot;
} InDev;

static int test_bit(const unsigned long *bits, int bit) {
    return (bits[bit / (8 * sizeof(long))] >> (bit % (8 * sizeof(long)))) & 1;
}

int main(void) {
    int fbfd = open("/dev/fb0", O_RDWR);
    if (fbfd < 0) {
        fprintf(stderr, "s8-osk: open /dev/fb0 failed: %s\n", strerror(errno));
        return 1;
    }

    struct fb_var_screeninfo vinfo;
    struct fb_fix_screeninfo finfo;
    if (ioctl(fbfd, FBIOGET_VSCREENINFO, &vinfo) == 0 &&
        ioctl(fbfd, FBIOGET_FSCREENINFO, &finfo) == 0) {
        fb_w = vinfo.xres;
        fb_h = vinfo.yres;
        fb_stride = finfo.line_length / 4;
    }
    fprintf(stderr, "s8-osk: fb0 %dx%d stride=%d\n", fb_w, fb_h, fb_stride);

    size_t fb_bytes = (size_t)fb_stride * fb_h * 4;
    fb_mem = mmap(NULL, fb_bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fbfd, 0);
    if (fb_mem == MAP_FAILED) {
        fprintf(stderr, "s8-osk: mmap /dev/fb0 failed: %s\n", strerror(errno));
        return 1;
    }

    mmio_init();
    int ufd = setup_uinput();
    fprintf(stderr, "s8-osk: uinput fd=%d\n", ufd);

    InDev devs[16];
    struct pollfd pfds[16];
    int ndevs = 0;

    for (int i = 0; i < 16 && ndevs < 16; i++) {
        char path[32];
        snprintf(path, sizeof(path), "/dev/input/event%d", i);
        int fd = open(path, O_RDONLY | O_NONBLOCK);
        if (fd < 0) continue;

        char name[64] = "unknown";
        ioctl(fd, EVIOCGNAME(sizeof(name)), name);
        if (strcmp(name, "s8-debian-osk") == 0) { close(fd); continue; }

        unsigned long evbits[(EV_MAX / (8 * sizeof(long))) + 1] = {0};
        unsigned long absbits[(ABS_MAX / (8 * sizeof(long))) + 1] = {0};
        ioctl(fd, EVIOCGBIT(0, sizeof(evbits)), evbits);

        InDev *d = &devs[ndevs];
        memset(d, 0, sizeof(*d));
        d->fd = fd;
        d->active_slot = -1;
        d->min_x = 0; d->max_x = fb_w - 1;
        d->min_y = 0; d->max_y = fb_h - 1;

        if (test_bit(evbits, EV_ABS)) {
            ioctl(fd, EVIOCGBIT(EV_ABS, sizeof(absbits)), absbits);
            struct input_absinfo ai;
            if (test_bit(absbits, ABS_MT_POSITION_X) && test_bit(absbits, ABS_MT_POSITION_Y)) {
                d->is_touch = 1;
                if (ioctl(fd, EVIOCGABS(ABS_MT_POSITION_X), &ai) == 0 && ai.maximum > ai.minimum) {
                    d->min_x = ai.minimum; d->max_x = ai.maximum;
                }
                if (ioctl(fd, EVIOCGABS(ABS_MT_POSITION_Y), &ai) == 0 && ai.maximum > ai.minimum) {
                    d->min_y = ai.minimum; d->max_y = ai.maximum;
                }
                snprintf(touch_name, sizeof(touch_name), "%.12s", name);
            }
        } else if (strstr(name, "gpio-keys") != NULL) {
            d->is_gpio_keys = 1;
            /* Grab gpio-keys so Vol+/Vol-/Bixby tune OLED without spamming ~ into bash */
            ioctl(fd, EVIOCGRAB, 1);
        }

        pfds[ndevs].fd = fd;
        pfds[ndevs].events = POLLIN;
        ndevs++;
    }

    if (strcmp(touch_name, "searching...") == 0)
        snprintf(touch_name, sizeof(touch_name), "NO-TOUCH");

    build_layout();
    draw_keyboard();

    while (1) {
        int ret = poll(pfds, ndevs, 1200);
        if (ret == 0) {
            draw_keyboard();
            continue;
        }
        for (int i = 0; i < ndevs; i++) {
            if (!(pfds[i].revents & POLLIN)) continue;
            struct input_event ev;
            InDev *d = &devs[i];
            while (read(d->fd, &ev, sizeof(ev)) == (ssize_t)sizeof(ev)) {
                if (d->is_gpio_keys) {
                    if (ev.type == EV_KEY && ev.value == 1) {
                        if (ev.code == KEY_VOLUMEUP) {
                            oled_apply_preset(cur_preset + 1, 0);
                            draw_keyboard();
                        } else if (ev.code == KEY_VOLUMEDOWN) {
                            oled_apply_preset(cur_preset - 1, 0);
                            draw_keyboard();
                        } else if (ev.code == KEY_CAMERA) {
                            oled_apply_preset(cur_preset, 1);
                            draw_keyboard();
                        }
                    }
                    continue;
                }
                if (!d->is_touch) continue;

                if (ev.type == EV_ABS) {
                    if (ev.code == ABS_MT_SLOT) {
                        d->slot = ev.value;
                    } else if (ev.code == ABS_MT_TRACKING_ID) {
                        if (ev.value >= 0) {
                            if (d->active_slot < 0) d->active_slot = d->slot;
                            if (d->slot == d->active_slot) d->touching = 1;
                        } else {
                            if (d->slot == d->active_slot || d->active_slot < 0) {
                                d->touching = 0;
                                d->active_slot = -1;
                            }
                        }
                    } else if (d->active_slot < 0 || d->slot == d->active_slot) {
                        if (ev.code == ABS_MT_POSITION_X || ev.code == ABS_X)
                            d->raw_x = ev.value;
                        else if (ev.code == ABS_MT_POSITION_Y || ev.code == ABS_Y)
                            d->raw_y = ev.value;
                    }
                } else if (ev.type == EV_KEY && ev.code == BTN_TOUCH) {
                    d->touching = ev.value ? 1 : 0;
                } else if (ev.type == EV_SYN && ev.code == SYN_REPORT) {
                    int sx = (int)((long long)(d->raw_x - d->min_x) * (fb_w - 1) / (d->max_x - d->min_x));
                    int sy = (int)((long long)(d->raw_y - d->min_y) * (fb_h - 1) / (d->max_y - d->min_y));
                    if (sx < 0) sx = 0;
                    if (sx >= fb_w) sx = fb_w - 1;
                    if (sy < 0) sy = 0;
                    if (sy >= fb_h) sy = fb_h - 1;

                    if (d->touching) {
                        last_tx = sx; last_ty = sy;
                        int k = find_key_at(sx, sy);
                        if (k != active_key) {
                            int prev = active_key;
                            active_key = k;
                            if (prev >= 0) draw_key(prev, 0);
                            if (active_key >= 0) draw_key(active_key, 1);
                        }
                    } else {
                        if (active_key >= 0) {
                            int k = active_key;
                            active_key = -1;
                            draw_key(k, 0);
                            send_key(ufd, keys[k].def.code);
                        }
                        draw_keyboard();
                    }
                }
            }
        }
    }
    return 0;
}
