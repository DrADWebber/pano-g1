/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * USB host controller driver for the ISP1760, which the CPU reaches through rtl/soc/apb_usb.sv, and for the
 * USB2513 hub behind it.
 *
 * The chip has its own memory. Software puts descriptors (PTDs) and data there, and the chip carries out the
 * transfers. There are 32 PTDs for control and bulk transfers (ATL) and 32 for interrupt transfers (INT); a
 * slot here is one PTD with a buffer. A transfer that does not fit into the buffer takes several rounds.
 *
 * The chip's only port leads to a hub inside it, so there is always a high-speed hub as the root device.
 * Slower devices are reached by split transactions through the hub that they are connected to.
 *
 * Not supported: isochronous transfers, and changes of an interface's setting in devices whose endpoints
 * have been used before, because their data toggles are not reset.
 */

#define DT_DRV_COMPAT pano_g1_usb

#include <errno.h>
#include <string.h>
#include <zephyr/device.h>
#include <zephyr/drivers/i2c.h>
#include <zephyr/drivers/usb/uhc.h>
#include <zephyr/irq.h>
#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#include <zephyr/sys/byteorder.h>
#include <zephyr/sys/sys_io.h>
#include <zephyr/usb/usb_ch9.h>

#include "i2c_bitbang.h"
#include "uhc_common.h"

LOG_MODULE_REGISTER(uhc_isp1760, CONFIG_UHC_DRIVER_LOG_LEVEL);

/* Our registers */
#define CTRL 0x0
#define ADDR 0x4
#define DATA 0x8
#define I2C  0xC

#define CTRL_IE    BIT(0)
#define CTRL_READY BIT(8)
#define CTRL_IRQ   BIT(9)
#define I2C_SCL    BIT(0)
#define I2C_SDA    BIT(1)
#define I2C_SDA_IN BIT(9)

/* The chip's registers */
#define USBCMD         0x020
#define CONFIGFLAG     0x060
#define PORTSC1        0x064
#define INT_DONE       0x140
#define INT_SKIP       0x144
#define INT_LAST       0x148
#define ATL_DONE       0x150
#define ATL_SKIP       0x154
#define ATL_LAST       0x158
#define HW_MODE        0x300
#define CHIP_ID        0x304
#define SCRATCH        0x308
#define SW_RESET       0x30C
#define INTERRUPT      0x310
#define INTERRUPT_EN   0x314
#define INT_IRQ_OR     0x31C
#define ATL_IRQ_OR     0x320
#define INT_IRQ_AND    0x328
#define ATL_IRQ_AND    0x32C
#define BUFFER_STATUS  0x334
#define MEMORY         0x33C
#define PORT1_CONTROL  0x374

#define USBCMD_RUN        BIT(0)
#define USBCMD_RESET      BIT(1)
#define PORTSC_CONNECTED  BIT(0)
#define PORTSC_CHANGED    BIT(1)
#define PORTSC_ENABLED    BIT(2)
#define PORTSC_RESET      BIT(8)
#define PORTSC_POWER      BIT(12)
#define HW_MODE_IE        BIT(0)
#define SW_RESET_ALL      BIT(0)
#define INTERRUPT_INT     BIT(7)
#define INTERRUPT_ATL     BIT(8)
#define BUFFER_ATL        BIT(0)
#define BUFFER_INT        BIT(1)
#define PORT1_INIT        0x00800018
#define CHIP_ID_ISP176X   0x1761

/* The chip's memory. Reads come from a bank, each with its own address. */
#define MEMORY_BANK  BIT(16)
#define INT_PTDS     0x0800
#define ATL_PTDS     0x0C00
#define PTD_WORDS    8
#define INT_DATA     0x1000
#define ATL_DATA     0x4000
#define INT_DATA_LEN 0x0400
#define ATL_DATA_LEN 0x2000

/* PTD, by word */
#define PTD0_VALID       BIT(0)
#define PTD0_BYTES(x)    ((uint32_t)(x) << 3)
#define PTD0_PACKET(x)   ((uint32_t)(x) << 18)
#define PTD0_MULT1       BIT(29)
#define PTD0_ENDPOINT(x) ((uint32_t)(x) << 31)
#define PTD1_ENDPOINT(x) ((uint32_t)(x) >> 1)
#define PTD1_DEVICE(x)   ((uint32_t)(x) << 3)
#define PTD1_TOKEN(x)    ((uint32_t)(x) << 10)
#define PTD1_TYPE(x)     ((uint32_t)(x) << 12)
#define PTD1_SPLIT       BIT(14)
#define PTD1_LOW_SPEED   BIT(17)
#define PTD1_PORT(x)     ((uint32_t)(x) << 18)
#define PTD1_HUB(x)      ((uint32_t)(x) << 25)
#define PTD2_FRAME(x)    ((uint32_t)(x) << 3)
#define PTD2_DATA(x)     ((((uint32_t)(x) - 0x400) >> 3) << 8)
#define PTD3_BYTES       0x7FFF
#define PTD3_ERRORS      (3 << 23)
#define PTD3_TOGGLE      BIT(25)
#define PTD3_PING        BIT(26)
#define PTD3_ERROR       BIT(28)
#define PTD3_BABBLE      BIT(29)
#define PTD3_HALT        BIT(30)
#define PTD3_ACTIVE      BIT(31)

#define TOKEN_OUT   0
#define TOKEN_IN    1
#define TOKEN_SETUP 2

/* Start splits go into microframe 0, and complete splits into 2, 3 and 4. */
#define SPLIT_START    0x01
#define SPLIT_COMPLETE 0x1C

#define INT_SLOTS 8
#define ATL_SLOTS 6

/* The chip can lose an interrupt, so the thread also looks by itself. */
#define POLL_MS      10
#define POLL_IDLE_MS 100

/* The hub */
#define HUB_ADDRESS 0x2C
#define HUB_COMMAND 0xFF
#define HUB_ATTACH  0x01

struct slot {
	struct uhc_transfer *xfer;
	uint16_t size;          /* bytes in this round */
	uint8_t token;
	bool ping;
};

struct isp1760_config {
	mem_addr_t regs;
	void (*connect_irq)(void);
	k_thread_stack_t *stack;
	size_t stack_size;
};

struct isp1760_data {
	const struct device *dev;
	struct k_thread thread;
	struct k_sem wake;
	struct i2c_bitbang i2c;
	uint8_t lines;
	bool on;
	bool connected;
	struct slot atl[ATL_SLOTS];
	struct slot interrupt[INT_SLOTS];
	uint32_t toggles[128];          /* by device: OUT endpoints, then IN endpoints */
};

/* Access to the chip. The driver's lock protects ADDR and DATA; the interrupt handler does not use them. */

static uint32_t reg_read(const struct isp1760_config *config, uint32_t reg)
{
	sys_write32(reg, config->regs + ADDR);
	return sys_read32(config->regs + DATA);
}

static void reg_write(const struct isp1760_config *config, uint32_t reg, uint32_t value)
{
	sys_write32(reg, config->regs + ADDR);
	sys_write32(value, config->regs + DATA);
}

static void mem_write(const struct isp1760_config *config, uint32_t addr, const uint8_t *data, size_t len)
{
	sys_write32(addr, config->regs + ADDR);
	for (; len >= 4; len -= 4, data += 4) {
		sys_write32(sys_get_le32(data), config->regs + DATA);
	}
	if (len != 0) {
		uint8_t last[4] = {0};

		memcpy(last, data, len);
		sys_write32(sys_get_le32(last), config->regs + DATA);
	}
}

static void mem_read(const struct isp1760_config *config, uint32_t addr, uint8_t *data, size_t len)
{
	reg_write(config, MEMORY, MEMORY_BANK | addr);
	sys_write32(MEMORY_BANK | addr, config->regs + ADDR);
	for (; len >= 4; len -= 4, data += 4) {
		sys_put_le32(sys_read32(config->regs + DATA), data);
	}
	if (len != 0) {
		uint8_t last[4];

		sys_put_le32(sys_read32(config->regs + DATA), last);
		memcpy(data, last, len);
	}
}

/* Hub */

static void set_line(const struct device *dev, uint8_t line, int state)
{
	const struct isp1760_config *config = dev->config;
	struct isp1760_data *priv = uhc_get_private(dev);

	WRITE_BIT(priv->lines, LOG2(line), state);
	sys_write32(priv->lines, config->regs + I2C);
}

static void set_scl(void *context, int state)
{
	set_line(context, I2C_SCL, state);
}

static void set_sda(void *context, int state)
{
	set_line(context, I2C_SDA, state);
}

static int get_sda(void *context)
{
	const struct device *dev = context;
	const struct isp1760_config *config = dev->config;

	return (sys_read32(config->regs + I2C) & I2C_SDA_IN) != 0;
}

static const struct i2c_bitbang_io i2c_io = {
	.set_scl = set_scl,
	.set_sda = set_sda,
	.get_sda = get_sda,
};

/* The hub waits for its settings, and connects itself when it is told to. Its defaults are good. */
static int hub_attach(const struct device *dev)
{
	struct isp1760_data *priv = uhc_get_private(dev);
	uint8_t bytes[] = {HUB_COMMAND, 1, HUB_ATTACH};
	struct i2c_msg msg = {.buf = bytes, .len = sizeof(bytes), .flags = I2C_MSG_WRITE | I2C_MSG_STOP};
	int ret = -EIO;

	for (int tries = 0; tries < 5 && ret != 0; tries++) {
		ret = i2c_bitbang_transfer(&priv->i2c, &msg, 1, HUB_ADDRESS);
		if (ret != 0) {
			k_msleep(2);
		}
	}
	return ret;
}

/* Data toggles */

static uint32_t toggle_bit(uint8_t ep)
{
	return BIT(USB_EP_GET_IDX(ep) + (USB_EP_DIR_IS_IN(ep) ? 16 : 0));
}

/* Some requests set the toggles of a device back. */
static void control_done(struct isp1760_data *priv, const struct uhc_transfer *xfer)
{
	const struct usb_setup_packet *setup = (const void *)xfer->setup_pkt;
	uint8_t address = xfer->udev->addr & 0x7F;

	if (setup->bmRequestType == 0 && setup->bRequest == USB_SREQ_SET_CONFIGURATION) {
		priv->toggles[address] = 0;
	} else if (setup->bmRequestType == 0 && setup->bRequest == USB_SREQ_SET_ADDRESS) {
		priv->toggles[sys_le16_to_cpu(setup->wValue) & 0x7F] = 0;
		k_msleep(2);            /* the device may take this long to change its address */
	} else if (setup->bmRequestType == USB_REQTYPE_RECIPIENT_ENDPOINT &&
		   setup->bRequest == USB_SREQ_CLEAR_FEATURE) {
		priv->toggles[address] &= ~toggle_bit(sys_le16_to_cpu(setup->wIndex));
	}
}

/* Slots */

static bool is_interrupt(const struct isp1760_data *priv, const struct slot *slot)
{
	return slot >= priv->interrupt && slot < priv->interrupt + INT_SLOTS;
}

static int slot_number(const struct isp1760_data *priv, const struct slot *slot)
{
	return is_interrupt(priv, slot) ? slot - priv->interrupt : slot - priv->atl;
}

static uint32_t slot_ptd(const struct isp1760_data *priv, const struct slot *slot)
{
	return (is_interrupt(priv, slot) ? INT_PTDS : ATL_PTDS) + slot_number(priv, slot) * PTD_WORDS * 4;
}

static uint32_t slot_buffer(const struct isp1760_data *priv, const struct slot *slot)
{
	return is_interrupt(priv, slot) ? INT_DATA + slot_number(priv, slot) * INT_DATA_LEN
					: ATL_DATA + slot_number(priv, slot) * ATL_DATA_LEN;
}

static void set_skip(const struct device *dev, const struct slot *slot, bool skip)
{
	const struct isp1760_config *config = dev->config;
	const struct isp1760_data *priv = uhc_get_private(dev);
	uint32_t reg = is_interrupt(priv, slot) ? INT_SKIP : ATL_SKIP;
	uint32_t map = reg_read(config, reg);

	WRITE_BIT(map, slot_number(priv, slot), skip);
	reg_write(config, reg, map);
}

/* The hub that makes split transactions for a slower device: the nearest high-speed one */
static uint32_t split_fields(const struct usb_device *udev)
{
	const struct usb_device *below = udev;

	if (udev->speed == USB_SPEED_SPEED_HS) {
		return 0;
	}
	while (below->hub != NULL && below->hub->speed != USB_SPEED_SPEED_HS) {
		below = below->hub;
	}
	if (below->hub == NULL) {
		return 0;
	}
	return PTD1_SPLIT | PTD1_HUB(below->hub->addr) | PTD1_PORT(below->hub_port) |
	       (udev->speed == USB_SPEED_SPEED_LS ? PTD1_LOW_SPEED : 0);
}

/* When an interrupt endpoint is asked: the microframes, and the frames as half of the time in ms */
static void interrupt_period(const struct uhc_transfer *xfer, uint8_t *microframes, uint8_t *frames)
{
	uint32_t period;        /* in microframes */

	if (xfer->udev->speed == USB_SPEED_SPEED_HS) {
		period = BIT(CLAMP(xfer->interval, 1, 9) - 1);
	} else {
		period = 8 * CLAMP(xfer->interval, 1, 32);
	}
	*microframes = period == 1 ? 0xFF : period == 2 ? 0x55 : period == 4 ? 0x11 : 0x01;
	*frames = period < 16 ? 0 : BIT(LOG2(period / 16));
}

static size_t bytes_left(const struct uhc_transfer *xfer)
{
	const struct usb_setup_packet *setup = (const void *)xfer->setup_pkt;
	size_t room;

	if (!USB_EP_DIR_IS_IN(xfer->ep)) {
		return xfer->buf->len;
	}
	room = net_buf_tailroom(xfer->buf);
	if (USB_EP_GET_IDX(xfer->ep) == 0) {
		room = MIN(room, sys_le16_to_cpu(setup->wLength) - MIN(xfer->buf->len, sys_le16_to_cpu(setup->wLength)));
	}
	return room;
}

/* Puts one round of a transfer into the chip. The word with the valid bit is written last. */
static void slot_start(const struct device *dev, struct slot *slot)
{
	const struct isp1760_config *config = dev->config;
	const struct isp1760_data *priv = uhc_get_private(dev);
	struct uhc_transfer *xfer = slot->xfer;
	const struct usb_device *udev = xfer->udev;
	uint32_t ptd = slot_ptd(priv, slot), buffer = slot_buffer(priv, slot);
	uint32_t split = split_fields(udev), words[PTD_WORDS] = {0};
	uint8_t ep = USB_EP_GET_IDX(xfer->ep);
	uint16_t packet = xfer->mps & 0x7FF;
	bool interrupt = is_interrupt(priv, slot), in = USB_EP_DIR_IS_IN(xfer->ep), toggle;
	const uint8_t *data = NULL;
	size_t room = ROUND_DOWN(interrupt ? INT_DATA_LEN : ATL_DATA_LEN, MAX(packet, 1));

	slot->size = 0;
	if (ep == 0 && xfer->stage == UHC_CONTROL_STAGE_SETUP) {
		slot->token = TOKEN_SETUP;
		slot->size = sizeof(struct usb_setup_packet);
		data = xfer->setup_pkt;
		toggle = false;
	} else if (ep == 0 && xfer->stage == UHC_CONTROL_STAGE_STATUS) {
		slot->token = in ? TOKEN_OUT : TOKEN_IN;
		toggle = true;
	} else {
		slot->token = in ? TOKEN_IN : TOKEN_OUT;
		if (xfer->buf != NULL) {
			slot->size = MIN(bytes_left(xfer), room);
			data = xfer->buf->data;
		}
		toggle = (priv->toggles[udev->addr & 0x7F] & toggle_bit(xfer->ep)) != 0;
	}
	if (slot->token != TOKEN_IN && slot->size != 0) {
		mem_write(config, buffer, data, slot->size);
	}

	words[0] = PTD0_VALID | PTD0_BYTES(slot->size) | PTD0_PACKET(packet) | PTD0_ENDPOINT(ep & 1) |
		   (split == 0 ? PTD0_MULT1 : 0);
	words[1] = PTD1_ENDPOINT(ep) | PTD1_DEVICE(udev->addr) | PTD1_TOKEN(slot->token) |
		   PTD1_TYPE(xfer->type) | split;
	words[2] = PTD2_DATA(buffer);
	words[3] = PTD3_ACTIVE | PTD3_ERRORS | (toggle ? PTD3_TOGGLE : 0) | (slot->ping ? PTD3_PING : 0);
	if (interrupt) {
		uint8_t microframes, frames;

		interrupt_period(xfer, &microframes, &frames);
		words[2] |= PTD2_FRAME(frames);
		words[4] = split != 0 ? SPLIT_START : microframes;
		words[5] = split != 0 && in ? SPLIT_COMPLETE : 0;
	}
	mem_write(config, ptd + 4, (const uint8_t *)&words[1], sizeof(words) - 4);
	mem_write(config, ptd, (const uint8_t *)&words[0], 4);
	set_skip(dev, slot, false);
}

static void slot_finish(const struct device *dev, struct slot *slot, int err)
{
	struct uhc_transfer *xfer = slot->xfer;

	set_skip(dev, slot, true);
	slot->xfer = NULL;
	slot->ping = false;
	uhc_xfer_return(dev, xfer, err);
}

/* Takes the result of a round, and starts the next one if there is one. */
static void slot_done(const struct device *dev, struct slot *slot)
{
	const struct isp1760_config *config = dev->config;
	struct isp1760_data *priv = uhc_get_private(dev);
	struct uhc_transfer *xfer = slot->xfer;
	bool control = USB_EP_GET_IDX(xfer->ep) == 0, in = USB_EP_DIR_IS_IN(xfer->ep), more = false;
	uint32_t *toggles = &priv->toggles[xfer->udev->addr & 0x7F];
	uint32_t words[4];
	size_t moved;

	mem_read(config, slot_ptd(priv, slot), (uint8_t *)words, sizeof(words));
	if ((words[0] & PTD0_VALID) != 0) {
		return;
	}
	moved = MIN(words[3] & PTD3_BYTES, slot->size);
	slot->ping = slot->token == TOKEN_OUT && (words[3] & PTD3_PING) != 0;
	if (!control || xfer->stage == UHC_CONTROL_STAGE_DATA) {
		WRITE_BIT(*toggles, LOG2(toggle_bit(xfer->ep)), (words[3] & PTD3_TOGGLE) != 0);
	}

	/* A halt without errors is the device's own. The error bit alone can be from a try that was repeated. */
	if ((words[3] & (PTD3_HALT | PTD3_BABBLE)) != 0 ||
	    ((words[3] & PTD3_ERROR) != 0 && (words[3] & PTD3_ERRORS) == 0)) {
		bool stall = (words[3] & PTD3_BABBLE) == 0 && (words[3] & PTD3_ERRORS) != 0;

		LOG_DBG("endpoint 0x%02x of device %u: 0x%08x", xfer->ep, xfer->udev->addr, words[3]);
		slot_finish(dev, slot, stall ? -EPIPE : -EIO);
		return;
	}
	if ((words[3] & PTD3_ACTIVE) != 0 && moved == 0) {
		slot_start(dev, slot);          /* the device had nothing to say */
		return;
	}

	if (control && xfer->stage == UHC_CONTROL_STAGE_SETUP) {
		*toggles |= toggle_bit(xfer->ep);       /* the data starts with 1 */
		xfer->stage = xfer->buf != NULL ? UHC_CONTROL_STAGE_DATA : UHC_CONTROL_STAGE_STATUS;
		more = xfer->buf != NULL || !xfer->no_status;
	} else if (!control || xfer->stage == UHC_CONTROL_STAGE_DATA) {
		if (in) {
			mem_read(config, slot_buffer(priv, slot), net_buf_add(xfer->buf, moved), moved);
			more = moved == slot->size && bytes_left(xfer) != 0;
		} else if (xfer->buf != NULL) {
			net_buf_pull(xfer->buf, moved);
			more = bytes_left(xfer) != 0;
		}
		if (control && !more) {
			xfer->stage = UHC_CONTROL_STAGE_STATUS;
			more = !xfer->no_status;
		}
	}
	if (more) {
		slot_start(dev, slot);
		return;
	}
	if (control) {
		control_done(priv, xfer);
	}
	slot_finish(dev, slot, 0);
}

/* Transfers for one endpoint have to stay in order, so only one of them is in the chip. */
static bool endpoint_busy(const struct slot *slots, size_t count, const struct uhc_transfer *xfer)
{
	for (size_t i = 0; i < count; i++) {
		const struct uhc_transfer *other = slots[i].xfer;

		if (other != NULL && other->udev == xfer->udev &&
		    (other->ep == xfer->ep || (USB_EP_GET_IDX(other->ep) == 0 && USB_EP_GET_IDX(xfer->ep) == 0))) {
			return true;
		}
	}
	return false;
}

static void start_waiting(const struct device *dev)
{
	struct isp1760_data *priv = uhc_get_private(dev);
	struct uhc_data *data = dev->data;
	struct uhc_transfer *xfer;

	SYS_DLIST_FOR_EACH_CONTAINER(&data->ctrl_xfers, xfer, node) {
		bool interrupt = xfer->type == USB_EP_TYPE_INTERRUPT;
		struct slot *slots = interrupt ? priv->interrupt : priv->atl;
		size_t count = interrupt ? INT_SLOTS : ATL_SLOTS;

		if (endpoint_busy(slots, count, xfer)) {
			continue;
		}
		for (size_t i = 0; i < count; i++) {
			if (slots[i].xfer == NULL) {
				slots[i].xfer = xfer;
				slot_start(dev, &slots[i]);
				break;
			}
		}
	}
}

static void check_slots(const struct device *dev, struct slot *slots, size_t count)
{
	for (size_t i = 0; i < count; i++) {
		if (slots[i].xfer != NULL) {
			slot_done(dev, &slots[i]);
		}
	}
}

/* Interrupt endpoints wait for a long time, so they do not count. */
static bool is_busy(const struct isp1760_data *priv)
{
	bool busy = priv->on && !priv->connected;

	for (int i = 0; i < ATL_SLOTS; i++) {
		busy = busy || priv->atl[i].xfer != NULL;
	}
	return busy;
}

static void isp1760_thread(void *arg1, void *arg2, void *arg3)
{
	const struct device *dev = arg1;
	const struct isp1760_config *config = dev->config;
	struct isp1760_data *priv = uhc_get_private(dev);

	ARG_UNUSED(arg2);
	ARG_UNUSED(arg3);
	while (true) {
		k_sem_take(&priv->wake, K_MSEC(is_busy(priv) ? POLL_MS : POLL_IDLE_MS));
		uhc_lock_internal(dev, K_FOREVER);
		if (priv->on) {
			/* Reading the done maps clears them. The descriptors themselves say what is done. */
			reg_write(config, INTERRUPT, reg_read(config, INTERRUPT));
			(void)reg_read(config, INT_DONE);
			(void)reg_read(config, ATL_DONE);
			check_slots(dev, priv->interrupt, INT_SLOTS);
			check_slots(dev, priv->atl, ATL_SLOTS);
			start_waiting(dev);
			if (!priv->connected && (reg_read(config, PORTSC1) & PORTSC_CONNECTED) != 0) {
				priv->connected = true;
				uhc_submit_event(dev, UHC_EVT_DEV_CONNECTED_HS, 0);
			}
			sys_write32(CTRL_IE, config->regs + CTRL);
		}
		uhc_unlock_internal(dev);
	}
}

/* The thread does the work, and allows the next interrupt afterwards. */
static void isp1760_isr(const struct device *dev)
{
	const struct isp1760_config *config = dev->config;
	struct isp1760_data *priv = uhc_get_private(dev);
	uint32_t ctrl = sys_read32(config->regs + CTRL);

	if ((ctrl & CTRL_IE) != 0 && (ctrl & CTRL_IRQ) != 0) {
		sys_write32(0, config->regs + CTRL);
		k_sem_give(&priv->wake);
	}
}

/* Functions for Zephyr */

static int isp1760_lock(const struct device *dev)
{
	return uhc_lock_internal(dev, K_FOREVER);
}

static int isp1760_unlock(const struct device *dev)
{
	return uhc_unlock_internal(dev);
}

static int wait_clear(const struct isp1760_config *config, uint32_t reg, uint32_t bits, int ms)
{
	for (; (reg_read(config, reg) & bits) != 0; ms--) {
		if (ms == 0) {
			return -ETIMEDOUT;
		}
		k_msleep(1);
	}
	return 0;
}

static int chip_reset(const struct isp1760_config *config)
{
	uint32_t id;
	int ret;

	/* The chip expects a bus of 32 bits until this is written. */
	reg_write(config, HW_MODE, 0);
	reg_write(config, SCRATCH, 0x5AA5C33C);
	id = reg_read(config, CHIP_ID);
	if ((id & 0xFFFF) != CHIP_ID_ISP176X || reg_read(config, SCRATCH) != 0x5AA5C33C) {
		LOG_ERR("no ISP1760: it answers 0x%08x", id);
		return -ENODEV;
	}
	reg_write(config, SW_RESET, SW_RESET_ALL);
	k_msleep(50);
	reg_write(config, HW_MODE, 0);          /* the reset has set the bus back to 32 bits */
	reg_write(config, SW_RESET, 0);
	reg_write(config, USBCMD, reg_read(config, USBCMD) | USBCMD_RESET);
	ret = wait_clear(config, USBCMD, USBCMD_RESET, 250);
	if (ret != 0) {
		LOG_ERR("the chip stays in reset");
	}
	return ret;
}

static int isp1760_init(const struct device *dev)
{
	const struct isp1760_config *config = dev->config;

	/* About 2 ms after power on */
	for (int ms = 0; (sys_read32(config->regs + CTRL) & CTRL_READY) == 0; ms++) {
		if (ms == 100) {
			return -ENODEV;
		}
		k_msleep(1);
	}
	return chip_reset(config);
}

static int isp1760_enable(const struct device *dev)
{
	const struct isp1760_config *config = dev->config;
	struct isp1760_data *priv = uhc_get_private(dev);
	static const uint8_t empty[PTD_WORDS * 4];

	reg_write(config, INT_SKIP, UINT32_MAX);
	reg_write(config, ATL_SKIP, UINT32_MAX);
	reg_write(config, INT_LAST, BIT(INT_SLOTS - 1));
	reg_write(config, ATL_LAST, BIT(ATL_SLOTS - 1));
	for (int i = 0; i < 32; i++) {
		mem_write(config, INT_PTDS + i * sizeof(empty), empty, sizeof(empty));
		mem_write(config, ATL_PTDS + i * sizeof(empty), empty, sizeof(empty));
	}
	reg_write(config, PORT1_CONTROL, PORT1_INIT);

	reg_write(config, INT_IRQ_AND, 0);
	reg_write(config, ATL_IRQ_AND, 0);
	reg_write(config, INT_IRQ_OR, UINT32_MAX);
	reg_write(config, ATL_IRQ_OR, UINT32_MAX);
	reg_write(config, INTERRUPT, reg_read(config, INTERRUPT));
	reg_write(config, INTERRUPT_EN, INTERRUPT_INT | INTERRUPT_ATL);
	reg_write(config, HW_MODE, HW_MODE_IE);

	reg_write(config, USBCMD, reg_read(config, USBCMD) | USBCMD_RUN);
	reg_write(config, CONFIGFLAG, 1);
	reg_write(config, BUFFER_STATUS, BUFFER_ATL | BUFFER_INT);
	k_msleep(5);
	reg_write(config, PORTSC1, reg_read(config, PORTSC1) | PORTSC_POWER);
	k_msleep(20);

	if (hub_attach(dev) != 0) {
		LOG_ERR("the USB hub does not answer");
	}
	memset(priv->toggles, 0, sizeof(priv->toggles));
	priv->connected = false;
	priv->on = true;
	k_sem_give(&priv->wake);
	return 0;
}

static int isp1760_disable(const struct device *dev)
{
	const struct isp1760_config *config = dev->config;
	struct isp1760_data *priv = uhc_get_private(dev);

	priv->on = false;
	sys_write32(0, config->regs + CTRL);
	reg_write(config, HW_MODE, 0);
	reg_write(config, USBCMD, reg_read(config, USBCMD) & ~USBCMD_RUN);
	return 0;
}

static int isp1760_shutdown(const struct device *dev)
{
	ARG_UNUSED(dev);
	return 0;
}

static int isp1760_bus_reset(const struct device *dev)
{
	const struct isp1760_config *config = dev->config;
	uint32_t port = reg_read(config, PORTSC1) & ~(PORTSC_ENABLED | PORTSC_CHANGED);

	reg_write(config, PORTSC1, port | PORTSC_RESET);
	k_msleep(50);
	reg_write(config, PORTSC1, port & ~PORTSC_RESET);
	if (wait_clear(config, PORTSC1, PORTSC_RESET, 10) != 0) {
		return -ETIMEDOUT;
	}
	k_msleep(10);
	return (reg_read(config, PORTSC1) & PORTSC_ENABLED) != 0 ? 0 : -EIO;
}

static int isp1760_sof_enable(const struct device *dev)
{
	ARG_UNUSED(dev);
	return 0;               /* always on */
}

static int isp1760_no_suspend(const struct device *dev)
{
	ARG_UNUSED(dev);
	return -ENOTSUP;
}

static int isp1760_enqueue(const struct device *dev, struct uhc_transfer *const xfer)
{
	struct isp1760_data *priv = uhc_get_private(dev);

	if (xfer->type == USB_EP_TYPE_ISO) {
		return -ENOTSUP;
	}
	xfer->stage = UHC_CONTROL_STAGE_SETUP;
	uhc_xfer_append(dev, xfer);
	start_waiting(dev);
	k_sem_give(&priv->wake);        /* it may sleep for longer than it should now */
	return 0;
}

static struct slot *find_slot(struct isp1760_data *priv, const struct uhc_transfer *xfer)
{
	for (int i = 0; i < ATL_SLOTS; i++) {
		if (priv->atl[i].xfer == xfer) {
			return &priv->atl[i];
		}
	}
	for (int i = 0; i < INT_SLOTS; i++) {
		if (priv->interrupt[i].xfer == xfer) {
			return &priv->interrupt[i];
		}
	}
	return NULL;
}

static int isp1760_dequeue(const struct device *dev, struct uhc_transfer *const xfer)
{
	struct isp1760_data *priv = uhc_get_private(dev);
	struct uhc_data *data = dev->data;
	struct slot *slot = find_slot(priv, xfer);
	struct uhc_transfer *other;
	uint32_t word;

	if (slot != NULL) {
		const struct isp1760_config *config = dev->config;

		/* The chip may be working on it. */
		set_skip(dev, slot, true);
		k_msleep(2);
		mem_read(config, slot_ptd(priv, slot) + 12, (uint8_t *)&word, sizeof(word));
		if (USB_EP_GET_IDX(xfer->ep) != 0) {
			WRITE_BIT(priv->toggles[xfer->udev->addr & 0x7F], LOG2(toggle_bit(xfer->ep)),
				  (word & PTD3_TOGGLE) != 0);
		}
		word = 0;
		mem_write(config, slot_ptd(priv, slot), (const uint8_t *)&word, sizeof(word));
		slot_finish(dev, slot, -ECONNRESET);
		start_waiting(dev);
		return 0;
	}
	SYS_DLIST_FOR_EACH_CONTAINER(&data->ctrl_xfers, other, node) {
		if (other == xfer) {
			uhc_xfer_return(dev, xfer, -ECONNRESET);
			return 0;
		}
	}
	return 0;               /* it finished in the meantime */
}

static DEVICE_API(uhc, isp1760_api) = {
	.lock = isp1760_lock,
	.unlock = isp1760_unlock,
	.init = isp1760_init,
	.enable = isp1760_enable,
	.disable = isp1760_disable,
	.shutdown = isp1760_shutdown,
	.bus_reset = isp1760_bus_reset,
	.sof_enable = isp1760_sof_enable,
	.bus_suspend = isp1760_no_suspend,
	.bus_resume = isp1760_no_suspend,
	.ep_enqueue = isp1760_enqueue,
	.ep_dequeue = isp1760_dequeue,
};

static int isp1760_preinit(const struct device *dev)
{
	const struct isp1760_config *config = dev->config;
	struct isp1760_data *priv = uhc_get_private(dev);
	struct uhc_data *data = dev->data;

	k_mutex_init(&data->mutex);
	k_sem_init(&priv->wake, 0, 1);
	priv->dev = dev;
	priv->lines = I2C_SCL | I2C_SDA;
	i2c_bitbang_init(&priv->i2c, &i2c_io, (void *)dev);
	data->caps.hs = 1;
	k_thread_create(&priv->thread, config->stack, config->stack_size, isp1760_thread, (void *)dev, NULL, NULL,
			K_PRIO_COOP(CONFIG_UHC_ISP1760_PRIORITY), 0, K_NO_WAIT);
	k_thread_name_set(&priv->thread, "usb");
	config->connect_irq();
	return 0;
}

#define ISP1760_DEVICE(n)                                                                                      \
	K_KERNEL_STACK_DEFINE(isp1760_stack_##n, CONFIG_UHC_ISP1760_STACK_SIZE);                               \
	static void isp1760_connect_irq_##n(void)                                                              \
	{                                                                                                      \
		IRQ_CONNECT(DT_INST_IRQN(n), 0, isp1760_isr, DEVICE_DT_INST_GET(n), 0);                        \
		irq_enable(DT_INST_IRQN(n));                                                                   \
	}                                                                                                      \
	static const struct isp1760_config isp1760_config_##n = {                                              \
		.regs = DT_INST_REG_ADDR(n),                                                                   \
		.connect_irq = isp1760_connect_irq_##n,                                                        \
		.stack = isp1760_stack_##n,                                                                    \
		.stack_size = K_KERNEL_STACK_SIZEOF(isp1760_stack_##n),                                        \
	};                                                                                                     \
	static struct isp1760_data isp1760_priv_##n;                                                           \
	static struct uhc_data isp1760_data_##n = {.priv = &isp1760_priv_##n};                                 \
	DEVICE_DT_INST_DEFINE(n, isp1760_preinit, NULL, &isp1760_data_##n, &isp1760_config_##n, POST_KERNEL,   \
			      CONFIG_KERNEL_INIT_PRIORITY_DEVICE, &isp1760_api);

DT_INST_FOREACH_STATUS_OKAY(ISP1760_DEVICE)
