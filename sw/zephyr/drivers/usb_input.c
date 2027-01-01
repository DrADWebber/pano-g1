/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * USB keyboards, through the simple reports that every keyboard can send for a PC's BIOS, and gamepads: those that describe
 * their reports (HID), and those with the protocol of the Xbox 360.
 */

#include <errno.h>
#include <pano/input.h>
#include <string.h>
#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#include <zephyr/net_buf.h>
#include <zephyr/sys/byteorder.h>
#include <zephyr/usb/usb_ch9.h>
#include <zephyr/usb/usbh.h>

#include "hid_pad.h"
#include "usbh_ch9.h"
#include "usbh_class.h"
#include "usbh_desc.h"
#include "usbh_device.h"

LOG_MODULE_REGISTER(usb_input, CONFIG_USBH_LOG_LEVEL);

#define CLASS_HID         0x03
#define CLASS_VENDOR      0xFF
#define DESC_HID          0x21
#define DESC_HID_REPORT   0x22
#define REQUEST_IDLE      0x0A
#define REQUEST_PROTOCOL  0x0B
#define REQUEST_TYPE      (USB_REQTYPE_TYPE_CLASS << 5 | USB_REQTYPE_RECIPIENT_INTERFACE)
#define DESCRIPTOR_MAX    1024
#define KEYBOARD_REPORT   8
#define FIRST_KEY         4             /* lower usages are for errors */
#define FIRST_MODIFIER    0xE0
#define RETRY             K_MSEC(20)

enum kind {
	KEYBOARD,
	PAD_HID,
	PAD_XBOX,
};

struct device_input {
	struct k_mutex lock;
	struct k_sem stopped;
	struct k_work_delayable retry;
	struct usb_device *udev;
	struct uhc_transfer *xfer;
	struct net_buf *buf;
	enum kind kind;
	int player;                     /* of a pad, or -1 */
	uint8_t ep;
	bool active;
	bool queued;
	bool halted;
	struct hid_pad pad;
	uint32_t keys[8];
	uint16_t held;
};

static struct device_input inputs[CONFIG_USBH_INPUT_PANO_COUNT];

/* What all devices hold together */
static K_MUTEX_DEFINE(state_lock);
static K_SEM_DEFINE(changed, 0, 1);
static struct pano_input state;

static void publish(void)
{
	struct pano_input now = {0};

	k_mutex_lock(&state_lock, K_FOREVER);
	for (size_t i = 0; i < ARRAY_SIZE(inputs); i++) {
		for (size_t word = 0; word < ARRAY_SIZE(now.keys); word++) {
			now.keys[word] |= inputs[i].keys[word];
		}
		if (inputs[i].udev != NULL && inputs[i].kind != KEYBOARD && inputs[i].player >= 0) {
			now.pads[inputs[i].player] = inputs[i].held;
		}
	}
	if (memcmp(&now, &state, sizeof(now)) != 0) {
		state = now;
		k_sem_give(&changed);
	}
	k_mutex_unlock(&state_lock);
}

void pano_input_get(struct pano_input *input)
{
	k_mutex_lock(&state_lock, K_FOREVER);
	*input = state;
	k_mutex_unlock(&state_lock);
}

int pano_input_wait(struct pano_input *input, k_timeout_t timeout)
{
	int ret = k_sem_take(&changed, timeout) == 0 ? 0 : -EAGAIN;

	pano_input_get(input);
	return ret;
}

static void keyboard_report(struct device_input *input, const uint8_t *data, size_t size)
{
	uint32_t keys[8] = {0};

	if (size < KEYBOARD_REPORT || data[2] == 1) {
		return;                         /* 1: more keys are held than the keyboard can tell */
	}
	keys[FIRST_MODIFIER / 32] = data[0];
	for (int i = 2; i < KEYBOARD_REPORT; i++) {
		if (data[i] >= FIRST_KEY) {
			keys[data[i] / 32] |= BIT(data[i] % 32);
		}
	}
	memcpy(input->keys, keys, sizeof(keys));
}

static int ask(struct device_input *input)
{
	int ret;

	net_buf_reset(input->buf);
	input->xfer->err = 0;
	ret = usbh_xfer_enqueue(input->udev, input->xfer);
	input->queued = ret == 0;
	return ret;
}

static int report_done(struct usb_device *const udev, struct uhc_transfer *const xfer)
{
	struct device_input *input = xfer->priv;

	ARG_UNUSED(udev);
	k_mutex_lock(&input->lock, K_FOREVER);
	input->queued = false;
	if (!input->active) {
		k_sem_give(&input->stopped);
	} else if (xfer->err != 0) {
		/* This thread must not wait for USB, so the repair happens elsewhere. */
		input->halted = xfer->err == -EPIPE;
		k_work_schedule(&input->retry, RETRY);
	} else {
		const uint8_t *data = input->buf->data;
		size_t size = input->buf->len;

		if (input->kind == KEYBOARD) {
			keyboard_report(input, data, size);
		} else if (input->kind == PAD_HID) {
			(void)hid_pad_report(&input->pad, data, size, &input->held);
		} else {
			(void)xbox_pad_report(data, size, &input->held);
		}
		publish();
		if (ask(input) != 0) {
			k_work_schedule(&input->retry, RETRY);
		}
	}
	k_mutex_unlock(&input->lock);
	return 0;
}

static void retry(struct k_work *work)
{
	struct device_input *input = CONTAINER_OF(k_work_delayable_from_work(work), struct device_input, retry);

	if (input->active && input->halted) {
		(void)usbh_req_clear_sfs_halt(input->udev, input->ep);
		input->halted = false;
	}
	k_mutex_lock(&input->lock, K_FOREVER);
	if (input->active && !input->queued && ask(input) != 0) {
		k_work_schedule(&input->retry, RETRY);
	}
	k_mutex_unlock(&input->lock);
}

/* Reads and understands the description of a pad's reports. */
static int read_reports(struct device_input *input, struct usb_device *udev, uint8_t iface, uint16_t size)
{
	struct net_buf *buf;
	int ret;

	if (size == 0 || size > DESCRIPTOR_MAX) {
		return -ENOTSUP;
	}
	buf = usbh_xfer_buf_alloc(udev, size);
	if (buf == NULL) {
		return -ENOMEM;
	}
	ret = usbh_req_setup(udev, USB_REQTYPE_DIR_TO_HOST << 7 | USB_REQTYPE_RECIPIENT_INTERFACE, USB_SREQ_GET_DESCRIPTOR,
			     DESC_HID_REPORT << 8, iface, size, buf);
	if (ret == 0 && !hid_pad_parse(&input->pad, buf->data, buf->len)) {
		ret = -ENOTSUP;                 /* a mouse, or the volume keys of a keyboard */
	}
	usbh_xfer_buf_free(udev, buf);
	return ret;
}

static int free_player(void)
{
	for (int player = 0; player < PANO_PADS; player++) {
		bool taken = false;

		for (size_t i = 0; i < ARRAY_SIZE(inputs); i++) {
			taken = taken || (inputs[i].udev != NULL && inputs[i].kind != KEYBOARD && inputs[i].player == player);
		}
		if (!taken) {
			return player;
		}
	}
	return -1;
}

static int input_init(struct usbh_class_data *const c_data)
{
	struct device_input *input = c_data->priv;

	k_mutex_init(&input->lock);
	k_sem_init(&input->stopped, 0, 1);
	k_work_init_delayable(&input->retry, retry);
	return 0;
}

static int input_completion(struct usbh_class_data *const c_data, struct uhc_transfer *const xfer)
{
	ARG_UNUSED(c_data);
	ARG_UNUSED(xfer);
	return 0;
}

static int input_probe(struct usbh_class_data *const c_data, struct usb_device *const udev, const uint8_t iface)
{
	struct device_input *input = c_data->priv;
	uint8_t number = iface == USBH_CLASS_IFNUM_DEVICE ? 0 : iface;
	const struct usb_desc_header *desc = usbh_desc_get_iface(udev, number);
	const struct usb_if_descriptor *interface = (const void *)desc;
	uint16_t report_size = 0, packet = 0;
	int ret = 0;

	if (desc == NULL) {
		return -ENOTSUP;
	}
	input->ep = 0;
	while ((desc = usbh_desc_get_next(desc)) != NULL && desc->bDescriptorType != USB_DESC_INTERFACE) {
		const struct usb_ep_descriptor *ep = (const void *)desc;

		if (desc->bDescriptorType == DESC_HID && desc->bLength >= 9 && ((const uint8_t *)desc)[6] == DESC_HID_REPORT) {
			report_size = sys_get_le16((const uint8_t *)desc + 7);
		} else if (input->ep == 0 && usbh_desc_is_valid_endpoint(desc) && USB_EP_DIR_IS_IN(ep->bEndpointAddress) &&
			   (ep->bmAttributes & USB_EP_TRANSFER_TYPE_MASK) == USB_EP_TYPE_INTERRUPT) {
			input->ep = ep->bEndpointAddress;
			packet = ep->wMaxPacketSize & 0x7FF;
		}
	}
	if (input->ep == 0 || packet == 0) {
		return -ENOTSUP;
	}

	if (interface->bInterfaceClass == CLASS_VENDOR) {
		input->kind = PAD_XBOX;
	} else if (interface->bInterfaceSubClass == 1) {
		input->kind = KEYBOARD;
		ret = usbh_req_setup(udev, REQUEST_TYPE, REQUEST_PROTOCOL, 0, number, 0, NULL);
	} else {
		input->kind = PAD_HID;
		ret = read_reports(input, udev, number, report_size);
	}
	if (ret != 0) {
		return ret;
	}
	if (input->kind != PAD_XBOX) {
		/* Only report changes. Devices may refuse this. */
		(void)usbh_req_setup(udev, REQUEST_TYPE, REQUEST_IDLE, 0, number, 0, NULL);
	}

	input->xfer = usbh_xfer_alloc(udev, input->ep, report_done, input);
	input->buf = usbh_xfer_buf_alloc(udev, packet);
	if (input->xfer == NULL || input->buf == NULL) {
		ret = -ENOMEM;
		goto failed;
	}
	(void)usbh_xfer_buf_add(udev, input->xfer, input->buf);
	memset(input->keys, 0, sizeof(input->keys));
	input->held = 0;
	input->halted = false;
	input->player = input->kind == KEYBOARD ? -1 : free_player();
	k_sem_reset(&input->stopped);

	k_mutex_lock(&input->lock, K_FOREVER);
	input->udev = udev;
	input->active = true;
	ret = ask(input);
	if (ret != 0) {
		input->active = false;
		input->udev = NULL;
	}
	k_mutex_unlock(&input->lock);
	if (ret == 0) {
		if (input->kind == KEYBOARD) {
			LOG_INF("keyboard");
		} else {
			LOG_INF("gamepad for player %d", input->player + 1);
		}
		return 0;
	}

failed:
	if (input->buf != NULL) {
		usbh_xfer_buf_free(udev, input->buf);
	}
	if (input->xfer != NULL) {
		(void)uhc_xfer_unref(input->xfer);
	}
	return ret;
}

static int input_removed(struct usbh_class_data *const c_data)
{
	struct device_input *input = c_data->priv;
	struct k_work_sync sync;
	bool queued;

	k_mutex_lock(&input->lock, K_FOREVER);
	input->active = false;
	k_mutex_unlock(&input->lock);
	(void)k_work_cancel_delayable_sync(&input->retry, &sync);

	k_mutex_lock(&input->lock, K_FOREVER);
	queued = input->queued;
	k_mutex_unlock(&input->lock);
	if (queued) {
		(void)usbh_xfer_dequeue(input->udev, input->xfer);
		k_sem_take(&input->stopped, K_FOREVER);
	}
	usbh_xfer_buf_free(input->udev, input->buf);
	(void)uhc_xfer_unref(input->xfer);

	/* Nothing stays held. */
	memset(input->keys, 0, sizeof(input->keys));
	input->held = 0;
	input->udev = NULL;
	publish();
	return 0;
}

static struct usbh_class_api input_api = {
	.init = input_init,
	.completion_cb = input_completion,
	.probe = input_probe,
	.removed = input_removed,
};

static const struct usbh_class_filter input_filters[] = {
	{.class = CLASS_HID, .sub = 1, .proto = 1, .flags = USBH_CLASS_MATCH_CODE_TRIPLE},
	{.class = CLASS_HID, .sub = 0, .proto = 0, .flags = USBH_CLASS_MATCH_CODE_TRIPLE},
	{.class = CLASS_VENDOR, .sub = 0x5D, .proto = 1, .flags = USBH_CLASS_MATCH_CODE_TRIPLE},
	{0},
};

#define INPUT_INSTANCE(n, _) USBH_DEFINE_CLASS(pano_input_##n, &input_api, &inputs[n], input_filters)

LISTIFY(CONFIG_USBH_INPUT_PANO_COUNT, INPUT_INSTANCE, (;), _);
