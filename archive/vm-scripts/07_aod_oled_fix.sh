#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

UNILOADER=/root/build/src/uniLoader

echo "=== STEP 1: Patch board-dreamlte.c with Exynos 8895 DSIM0 s6e3ha6 AOD-cycle + Max-Brightness kick ==="
cat > "$UNILOADER/board/samsung/board-dreamlte.c" << 'CEOF'
/* SPDX-License-Identifier: GPL-2.0 */
/*
 * Copyright (c) 2022, Ivaylo Ivanov <ivo.ivanov.ivanov1@gmail.com>
 * Added Exynos 8895 DSIM0 s6e3ha6 AOD (ALPM/HLPM) cycle + max-brightness kick.
 */

#include <board.h>
#include <util.h>
#include <stdint.h>
#include <string.h>
#include <drivers/framework.h>
#include <lib/simplefb.h>
#include <lib/debug.h>
#include <soc/exynos8895.h>
#include <drivers/samsung/exynos-speedy.h>

/* DECON Register MAP */
#define HW_SW_TRIG_CONTROL		0x70

/* MMIO MAP */
#define DECON_F_BASE			0x12860000
#define DSIM0_BASE			0x12870000
#define SPEEDY_BASE			0x15b50000

/* Exynos 8895 DSIM0 Registers */
#define DSIM_INTSRC			0x50
#define DSIM_INTSRC_SFR_PH_FIFO_EMPTY	(1u << 28)
#define DSIM_PKTHDR			0x58
#define DSIM_PAYLOAD			0x5c
#define DSIM_FIFOCTRL			0x68
#define DSIM_FIFOCTRL_EMPTY_PH_SFR	(1u << 10)
#define DSIM_FIFOCTRL_EMPTY_PL_SFR	(1u << 8)
#define DSIM_CMD_CONFIG			0x80
#define DSIM_CMD_CONFIG_PKT_GO_EN	(1u << 16)
#define DSIM_CMD_CONFIG_MULTI_CMD_PKT	(1u << 8)

/* MIPI DSI DCS packet types */
#define MIPI_DSI_DCS_SHORT_WRITE	0x05
#define MIPI_DSI_DCS_SHORT_WRITE_PARAM	0x15
#define MIPI_DSI_DCS_LONG_WRITE		0x39

static int dsim_timeouts = 0;
static uint32_t dsim_saved_fifoctrl = 0;

static void aarch64_mdelay(uint32_t ms)
{
	uint64_t freq, start, now, ticks;

	__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(freq));
	if (!freq)
		freq = 26000000ULL;
	ticks = (freq / 1000ULL) * (uint64_t)ms;
	__asm__ volatile("mrs %0, cntpct_el0" : "=r"(start));
	do {
		__asm__ volatile("mrs %0, cntpct_el0" : "=r"(now));
	} while ((now - start) < ticks);
}

static int dsim0_wait_fifo_empty(void)
{
	uint32_t mask = DSIM_FIFOCTRL_EMPTY_PH_SFR | DSIM_FIFOCTRL_EMPTY_PL_SFR;
	for (int i = 0; i < 200000; i++) {
		if ((readl((void *)(DSIM0_BASE + DSIM_FIFOCTRL)) & mask) == mask)
			return 0;
	}
	dsim_timeouts++;
	return -1;
}

static void dsim0_dcs_write(const uint8_t *cmd, uint32_t len)
{
	if (!cmd || len == 0)
		return;

	dsim0_wait_fifo_empty();
	writel(DSIM_INTSRC_SFR_PH_FIFO_EMPTY, (void *)(DSIM0_BASE + DSIM_INTSRC));

	if (len == 1) {
		uint32_t hdr = MIPI_DSI_DCS_SHORT_WRITE | ((uint32_t)cmd[0] << 8);
		writel(hdr, (void *)(DSIM0_BASE + DSIM_PKTHDR));
	} else if (len == 2) {
		uint32_t hdr = MIPI_DSI_DCS_SHORT_WRITE_PARAM |
			       ((uint32_t)cmd[0] << 8) |
			       ((uint32_t)cmd[1] << 16);
		writel(hdr, (void *)(DSIM0_BASE + DSIM_PKTHDR));
	} else {
		uint32_t pos = 0;
		while (pos < len) {
			uint32_t word = 0;
			for (uint32_t b = 0; b < 4 && (pos + b) < len; b++)
				word |= ((uint32_t)cmd[pos + b]) << (b * 8);
			writel(word, (void *)(DSIM0_BASE + DSIM_PAYLOAD));
			pos += 4;
		}
		uint32_t hdr = MIPI_DSI_DCS_LONG_WRITE |
			       ((len & 0xffu) << 8) |
			       (((len >> 8) & 0xffu) << 16);
		writel(hdr, (void *)(DSIM0_BASE + DSIM_PKTHDR));
	}

	dsim0_wait_fifo_empty();
}

#define DCS_SEND(arr) dsim0_dcs_write((arr), sizeof(arr))

/* Exact Galaxy S8 (dreamlte / s6e3ha6) AOD (HLPM/ALPM) enter -> exit + max brightness */
static void s6e3ha6_aod_panel_kick(void)
{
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
	static const uint8_t max_aor[]      = { 0xB1, 0x00, 0x0C };
	static const uint8_t max_elvss[]    = {
		0xB5,
		0x19, 0xDC, 0x0A,
		0x01, 0x01, 0x34, 0x67, 0x9A, 0xCD, 0x01, 0x22,
		0x33, 0x44, 0x00, 0x00, 0x08, 0x88, 0xFF, 0x0F,
		0x01, 0x11, 0x11, 0x10,
		0x0C
	};
	static const uint8_t vgh_vint[]     = { 0xF4, 0xEB, 0x17 };
	static const uint8_t acl_off[]      = { 0x55, 0x00 };
	static const uint8_t disp_on[]      = { 0x29 };

	dsim_saved_fifoctrl = readl((void *)(DSIM0_BASE + DSIM_FIFOCTRL));

	/* Put DSIM0 into immediate single-command mode */
	uint32_t saved_cmd_cfg = readl((void *)(DSIM0_BASE + DSIM_CMD_CONFIG));
	writel(saved_cmd_cfg & ~(DSIM_CMD_CONFIG_PKT_GO_EN | DSIM_CMD_CONFIG_MULTI_CMD_PKT),
	       (void *)(DSIM0_BASE + DSIM_CMD_CONFIG));

	/* 1) Enter AOD / HLPM (60nit) to reset OLED scan & charge pump */
	DCS_SEND(key2_en);
	DCS_SEND(lpm_aor);
	DCS_SEND(gamma_upd);
	DCS_SEND(key2_dis);
	aarch64_mdelay(20);

	DCS_SEND(key2_en);
	DCS_SEND(lpm_on_ltps);
	DCS_SEND(gamma_upd);
	DCS_SEND(lpm_nit_60);
	DCS_SEND(lpm_mode_60);
	DCS_SEND(irc_off);
	DCS_SEND(gamma_upd);
	DCS_SEND(key2_dis);

	/* Let panel settle in AOD mode */
	aarch64_mdelay(350);

	/* 2) Exit AOD / HLPM & drive full-brightness AOR + ELVSS MAX */
	DCS_SEND(key2_en);
	DCS_SEND(lpm_off_n0);
	DCS_SEND(lpm_off_n1);
	DCS_SEND(gamma_upd);
	DCS_SEND(key2_dis);
	aarch64_mdelay(40);

	DCS_SEND(key2_en);
	DCS_SEND(lpm_off_ltps);
	DCS_SEND(gamma_upd);
	DCS_SEND(exit_alpm);
	DCS_SEND(max_aor);
	DCS_SEND(max_elvss);
	DCS_SEND(vgh_vint);
	DCS_SEND(acl_off);
	DCS_SEND(gamma_upd);
	DCS_SEND(key2_dis);
	aarch64_mdelay(20);

	DCS_SEND(key1_en);
	DCS_SEND(disp_on);
	DCS_SEND(key1_dis);

	/* Restore DSIM0 command config */
	writel(saved_cmd_cfg, (void *)(DSIM0_BASE + DSIM_CMD_CONFIG));
}

enum s2mps17_ldos {
	S2MPS17_LDO2,
	S2MPS17_LDO34,
	S2MPS17_LDO35,
	S2MPS17_END
};

struct s2mps17_data {
	uint8_t	ldo_ctrl_value;
	uint32_t ldo_voltage_value;
};

/* Slave addr = 0xCC */
#define S2MPS17_PMIC_REG_L2CTRL		0x3e
#define S2MPS17_PMIC_REG_L34CTRL	0x5f
#define S2MPS17_PMIC_REG_L35CTRL	0x60

#define S2MPS17_LDO_MIN1	700000
#define S2MPS17_LDO_MIN3	1800000
#define S2MPS17_LDO_STEP2	25000
#define S2MPS17_ENABLE_MASK	(3 << 6)

#define S2MPS17_LDO2_VOLTAGE	2800000
#define S2MPS17_LDO34_VOLTAGE	1850000
#define S2MPS17_LDO35_VOLTAGE	3000000

static void s2mps17_setup(void)
{
	int ret;
	struct speedy_transaction s2mps17;

	s2mps17.base = SPEEDY_BASE;
	s2mps17.slave = 1;

	const struct s2mps17_data data[] = {
		{
			S2MPS17_PMIC_REG_L2CTRL,
			S2MPS17_ENABLE_MASK + (S2MPS17_LDO2_VOLTAGE -
					       S2MPS17_LDO_MIN3) / S2MPS17_LDO_STEP2
		}, {
			S2MPS17_PMIC_REG_L34CTRL,
			S2MPS17_ENABLE_MASK + (S2MPS17_LDO34_VOLTAGE -
					       S2MPS17_LDO_MIN1) / S2MPS17_LDO_STEP2
		}, {
			S2MPS17_PMIC_REG_L35CTRL,
			S2MPS17_ENABLE_MASK + (S2MPS17_LDO35_VOLTAGE -
					       S2MPS17_LDO_MIN3) / S2MPS17_LDO_STEP2
		}
	};

	for (int i = 0; i < S2MPS17_END; i++) {
		s2mps17.offset = data[i].ldo_ctrl_value;
		s2mps17.val = data[i].ldo_voltage_value;

		ret = speedy_write(&s2mps17);
		if (ret)
			goto handle_err;
	}

	return;

handle_err:
	printk(KERN_ERR, "s2mps17: err\n");
	return;
}

int dreamlte_init(void)
{
	/* Run AOD (HLPM) enter -> exit + max-brightness kick while DECON is still idle */
	s6e3ha6_aod_panel_kick();

	/* Allow framebuffer to refresh continuously */
	*(volatile uint32_t *)(DECON_F_BASE + HW_SW_TRIG_CONTROL) = 0x1281;
	return 0;
}

static struct video_info dreamlte_fb = {
	.format = FB_FORMAT_ARGB8888,
	.width = 1440,
	.height = 2960,
	.stride = 4,
	.address = (void *)0xcc000000
};

static const struct device dreamlte_devices[] = {
	{ "simplefb", &dreamlte_fb, "fb" },
};

int dreamlte_late_init(void)
{
	printk(KERN_INFO, "dsim0: AOD+maxBL kick done (fifoctrl=0x%x timeouts=%d)\n",
	       dsim_saved_fifoctrl, dsim_timeouts);
	s2mps17_setup();
	return 0;
}

struct board_data board_ops = {
	.name = "samsung-dreamlte",
	.ops = {
		.early_init = dreamlte_init,
		.late_init = dreamlte_late_init,
	},
	.devices = dreamlte_devices,
	.num_devices = ARRAY_SIZE(dreamlte_devices),
	.quirks = 0
};
CEOF

echo "=== STEP 2: Rebuild uniLoader (incremental, ~5s!) ==="
cd "$UNILOADER"
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8
ls -lh "$UNILOADER/uniLoader"

echo "=== STEP 3: Pack boot.img & s8-debian-pass1-aodfix.tar ==="
python3 - << 'PYEOF'
import hashlib, struct, gzip

uniloader_path = "/root/build/src/uniLoader/uniLoader"
stock_dt_path  = "/root/build/src/stock_dt.img"
out_boot_img   = "/root/build/boot.img"

kernel = open(uniloader_path, "rb").read()
dt     = open(stock_dt_path, "rb").read()

empty_cpio = b"070701" + b"0" * 104 + b"TRAILER!!!\x00"
empty_cpio += b"\x00" * ((4 - (len(empty_cpio) % 4)) % 4)
ramdisk = gzip.compress(empty_cpio, mtime=0)

pagesize       = 2048
base           = 0x10000000
kernel_addr    = base + 0x00008000
ramdisk_addr   = base + 0x01000000
second_addr    = base + 0x00f00000
tags_addr      = base + 0x00000100
cmdline        = b""
board_name     = b"SRPPH16A001KU"

sha = hashlib.sha1()
sha.update(kernel)
sha.update(struct.pack("<I", len(kernel)))
sha.update(ramdisk)
sha.update(struct.pack("<I", len(ramdisk)))
sha.update(b"")
sha.update(struct.pack("<I", 0))
sha.update(dt)
sha.update(struct.pack("<I", len(dt)))
boot_id = sha.digest() + b"\x00" * 12

hdr = struct.pack(
    "<8sIIIIIIIIII16s512s32s1024s",
    b"ANDROID!",
    len(kernel), kernel_addr,
    len(ramdisk), ramdisk_addr,
    0, second_addr, tags_addr, pagesize, len(dt), 0,
    board_name.ljust(16, b"\x00")[:16],
    cmdline.ljust(512, b"\x00")[:512],
    boot_id,
    b"\x00" * 1024
)

def pad(data, ps=pagesize):
    rem = len(data) % ps
    return data if rem == 0 else data + b"\x00" * (ps - rem)

boot_img = pad(hdr) + pad(kernel) + pad(ramdisk) + pad(dt) + b"SEANDROIDENFORCE"
with open(out_boot_img, "wb") as f:
    f.write(boot_img)

print(f"Packed {out_boot_img}: {len(boot_img)} bytes ({len(boot_img)/1048576:.2f} MiB)")
if len(boot_img) > 40960000:
    raise SystemExit("ERROR: exceeds 40MB BOOT limit!")
PYEOF

cd /root/build
tar --format=ustar -cf /root/build/s8-debian-pass1-aodfix.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass1-aodfix.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass1-aodfix.tar > /mnt/out/build_info_aodfix.txt
cat /mnt/out/build_info_aodfix.txt
sync
umount /mnt/out
echo "=== AODFIX_COMPLETE ==="
