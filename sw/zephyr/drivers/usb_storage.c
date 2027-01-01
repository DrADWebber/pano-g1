/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * USB memory sticks: the mass storage class with SCSI commands over bulk endpoints. The first stick is the
 * disk "USB" for Zephyr's file systems.
 */

#include <errno.h>
#include <string.h>
#include <zephyr/drivers/disk.h>
#include <zephyr/init.h>
#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#include <zephyr/net_buf.h>
#include <zephyr/storage/disk_access.h>
#include <zephyr/sys/byteorder.h>
#include <zephyr/usb/usb_ch9.h>
#include <zephyr/usb/usbh.h>

#include "usbh_ch9.h"
#include "usbh_class.h"
#include "usbh_desc.h"
#include "usbh_device.h"

LOG_MODULE_REGISTER(usb_storage, CONFIG_USBH_LOG_LEVEL);

BUILD_ASSERT(!IS_ENABLED(CONFIG_FS_FATFS_MOUNT_MKFS), "this would erase a memory stick that cannot be mounted");

#define CLASS_STORAGE  0x08
#define SUBCLASS_SCSI  0x06
#define PROTOCOL_BULK  0x50
#define REQUEST_RESET  0xFF
#define REQUEST_TYPE   (USB_REQTYPE_TYPE_CLASS << 5 | USB_REQTYPE_RECIPIENT_INTERFACE)

#define COMMAND_SIGNATURE 0x43425355
#define STATUS_SIGNATURE  0x53425355
#define STATUS_PASSED     0
#define STATUS_FAILED     1

#define SCSI_TEST_READY   0x00
#define SCSI_SENSE        0x03
#define SCSI_INQUIRY      0x12
#define SCSI_CAPACITY     0x25
#define SCSI_READ         0x28
#define SCSI_WRITE        0x2A
#define SCSI_FLUSH        0x35

#define SENSE_NOT_READY    2
#define SENSE_ILLEGAL      5
#define SENSE_ATTENTION    6
#define SENSE_PROTECTED    7
#define SENSE_NO_MEDIUM    0x3A

#define TIMEOUT       K_SECONDS(10)     /* some sticks are slow while they tidy up */
#define READY_TRIES   30
#define READY_WAIT_MS 100
#define COMMAND_TRIES 3
#define PART_BYTES    32768             /* of one command */

struct command_block {
	uint32_t signature;
	uint32_t tag;
	uint32_t length;
	uint8_t flags;
	uint8_t unit;
	uint8_t command_length;
	uint8_t command[16];
} __packed;

struct status_block {
	uint32_t signature;
	uint32_t tag;
	uint32_t residue;
	uint8_t status;
} __packed;

struct storage {
	struct k_mutex lock;            /* held during a command */
	struct k_sem done;
	struct usb_device *udev;        /* NULL without a stick */
	uint8_t interface;
	uint8_t ep_in, ep_out;
	bool ready;
	uint32_t tag;
	uint32_t sectors;
	uint32_t sector_size;
};

/* One command, its data and its status, each with a buffer of its own */
NET_BUF_POOL_FIXED_DEFINE(storage_pool, 1, 0, 0, NULL);

static struct storage storage = {
	.lock = Z_MUTEX_INITIALIZER(storage.lock),
	.done = Z_SEM_INITIALIZER(storage.done, 0, 1),
};

static int transfer_done(struct usb_device *const udev, struct uhc_transfer *const xfer)
{
	ARG_UNUSED(udev);
	ARG_UNUSED(xfer);
	k_sem_give(&storage.done);
	return 0;
}

/* Moves data in place. Returns the number of bytes, or an error. */
static int transfer(uint8_t ep, void *data, size_t size)
{
	struct usb_device *udev = storage.udev;
	struct uhc_transfer *xfer;
	struct net_buf *buf;
	int ret;

	xfer = usbh_xfer_alloc(udev, ep, transfer_done, NULL);
	buf = net_buf_alloc_with_data(&storage_pool, data, size, K_NO_WAIT);
	if (xfer == NULL || buf == NULL) {
		ret = -ENOMEM;
		goto out;
	}
	if (USB_EP_DIR_IS_IN(ep)) {
		net_buf_reset(buf);
	}
	ret = usbh_xfer_buf_add(udev, xfer, buf);
	if (ret != 0) {
		goto out;
	}
	k_sem_reset(&storage.done);
	ret = usbh_xfer_enqueue(udev, xfer);
	if (ret != 0) {
		goto out;
	}
	if (k_sem_take(&storage.done, TIMEOUT) != 0) {
		usbh_xfer_dequeue(udev, xfer);
		k_sem_take(&storage.done, K_FOREVER);   /* the controller has let go of the data */
	}
	ret = xfer->err != 0 ? xfer->err : (int)(USB_EP_DIR_IS_IN(ep) ? buf->len : size - buf->len);

out:
	if (buf != NULL) {
		net_buf_unref(buf);
	}
	if (xfer != NULL) {
		(void)uhc_xfer_unref(xfer);
	}
	return ret;
}

/* After an error in the protocol, stick and host start again. */
static void reset_recovery(void)
{
	LOG_WRN("the memory stick is reset");
	(void)usbh_req_setup(storage.udev, REQUEST_TYPE, REQUEST_RESET, 0, storage.interface, 0, NULL);
	(void)usbh_req_clear_sfs_halt(storage.udev, storage.ep_in);
	(void)usbh_req_clear_sfs_halt(storage.udev, storage.ep_out);
}

/* Returns the number of bytes that the stick moved, -EACCES if it refused the command, or another error. */
static int command(const uint8_t *bytes, size_t count, bool in, void *data, uint32_t size)
{
	struct command_block block = {
		.signature = sys_cpu_to_le32(COMMAND_SIGNATURE),
		.tag = sys_cpu_to_le32(++storage.tag),
		.length = sys_cpu_to_le32(size),
		.flags = in ? 0x80 : 0,
		.command_length = count,
	};
	struct status_block status;
	uint32_t residue;
	int ret, moved = 0;

	memcpy(block.command, bytes, count);
	ret = transfer(storage.ep_out, &block, sizeof(block));
	if (ret != sizeof(block)) {
		goto failed;
	}
	if (size != 0) {
		uint8_t ep = in ? storage.ep_in : storage.ep_out;

		moved = transfer(ep, data, size);
		if (moved == -EPIPE) {
			moved = 0;                      /* no more data: the status says why */
			ret = usbh_req_clear_sfs_halt(storage.udev, ep);
		} else {
			ret = moved;
		}
		if (ret < 0) {
			goto failed;
		}
	}
	ret = transfer(storage.ep_in, &status, sizeof(status));
	if (ret == -EPIPE && usbh_req_clear_sfs_halt(storage.udev, storage.ep_in) == 0) {
		ret = transfer(storage.ep_in, &status, sizeof(status));
	}
	if (ret != sizeof(status) || status.signature != sys_cpu_to_le32(STATUS_SIGNATURE) ||
	    status.tag != block.tag || status.status > STATUS_FAILED) {
		goto failed;
	}
	if (status.status == STATUS_FAILED) {
		return -EACCES;
	}
	residue = sys_le32_to_cpu(status.residue);
	return residue > size ? 0 : MIN(moved, (int)(size - residue));

failed:
	if (ret != -ENOMEM) {
		reset_recovery();
	}
	return ret < 0 ? ret : -EIO;
}

/* Why the last command was refused */
static int sense(uint8_t *key, uint8_t *code)
{
	const uint8_t bytes[6] = {SCSI_SENSE, 0, 0, 0, 18};
	uint8_t data[18];
	int ret = command(bytes, sizeof(bytes), true, data, sizeof(data));

	if (ret < 13) {
		return ret < 0 ? ret : -EIO;
	}
	*key = data[2] & 0xF;
	*code = data[12];
	return 0;
}

static int wait_ready(void)
{
	const uint8_t bytes[6] = {SCSI_TEST_READY};

	for (int tries = 0; tries < READY_TRIES; tries++) {
		uint8_t key = 0, code = 0;
		int ret = command(bytes, sizeof(bytes), false, NULL, 0);

		if (ret != -EACCES) {
			return ret;
		}
		ret = sense(&key, &code);
		if (ret != 0) {
			return ret;
		}
		if (code == SENSE_NO_MEDIUM) {
			return -ENOMEDIUM;
		}
		if (key == SENSE_NOT_READY) {
			k_msleep(READY_WAIT_MS);
		} else if (key != SENSE_ATTENTION) {
			return -EIO;
		}
	}
	return -ETIMEDOUT;
}

static int start_stick(void)
{
	const uint8_t inquiry[6] = {SCSI_INQUIRY, 0, 0, 0, 36}, capacity[10] = {SCSI_CAPACITY};
	uint8_t data[36] = {0}, size[8];
	int ret = command(inquiry, sizeof(inquiry), true, data, sizeof(data));

	if (ret < 0) {
		return ret;
	}
	ret = wait_ready();
	if (ret < 0) {
		return ret;
	}
	ret = command(capacity, sizeof(capacity), true, size, sizeof(size));
	if (ret != sizeof(size)) {
		return ret < 0 ? ret : -EIO;
	}
	if (sys_get_be32(size) == UINT32_MAX) {
		LOG_ERR("the memory stick is too large: 2 TB is the limit");
		return -ENOTSUP;
	}
	storage.sectors = sys_get_be32(size) + 1;
	storage.sector_size = sys_get_be32(size + 4);
	if (storage.sector_size < 512 || storage.sector_size > 4096 || !IS_POWER_OF_TWO(storage.sector_size)) {
		return -ENOTSUP;
	}
	storage.ready = true;
	LOG_INF("%.8s %.16s: %u sectors of %u bytes", (const char *)data + 8, (const char *)data + 16,
		storage.sectors, storage.sector_size);
	return 0;
}

/* Disk */

static int disk_start(struct disk_info *disk)
{
	int ret;

	ARG_UNUSED(disk);
	k_mutex_lock(&storage.lock, K_FOREVER);
	ret = storage.udev == NULL ? -ENOMEDIUM : storage.ready ? 0 : start_stick();
	k_mutex_unlock(&storage.lock);
	return ret;
}

/* This does not wait for a running command. */
static int disk_status(struct disk_info *disk)
{
	ARG_UNUSED(disk);
	return storage.udev == NULL ? DISK_STATUS_NOMEDIA : storage.ready ? DISK_STATUS_OK : DISK_STATUS_UNINIT;
}

static int move_part(bool in, uint8_t *data, uint32_t sector, uint32_t count)
{
	uint8_t bytes[10] = {in ? SCSI_READ : SCSI_WRITE};
	int size = count * storage.sector_size, ret = -EIO;

	sys_put_be32(sector, bytes + 2);
	sys_put_be16(count, bytes + 7);
	for (int tries = 0; tries < COMMAND_TRIES; tries++) {
		uint8_t key = 0, code = 0;

		ret = command(bytes, sizeof(bytes), in, data, size);
		if (ret == size) {
			return 0;
		}
		if (ret == -EACCES) {
			ret = sense(&key, &code);
			if (ret == 0) {
				ret = -EIO;
			}
			if (key == SENSE_PROTECTED) {
				return -EROFS;
			}
			if (key == SENSE_ILLEGAL) {
				return -EINVAL;
			}
			if (key == SENSE_NOT_READY) {
				k_msleep(READY_WAIT_MS);
			}
		} else if (ret >= 0) {
			ret = -EIO;
		}
	}
	return ret;
}

static int move(bool in, uint8_t *data, uint32_t sector, uint32_t count)
{
	int ret = 0;

	k_mutex_lock(&storage.lock, K_FOREVER);
	if (storage.udev == NULL || !storage.ready) {
		ret = -ENOMEDIUM;
	} else if (sector >= storage.sectors || count > storage.sectors - sector) {
		ret = -EINVAL;
	}
	while (count != 0 && ret == 0) {
		uint32_t part = MIN(count, PART_BYTES / storage.sector_size);

		ret = move_part(in, data, sector, part);
		data += part * storage.sector_size;
		sector += part;
		count -= part;
	}
	k_mutex_unlock(&storage.lock);
	return ret;
}

static int disk_read(struct disk_info *disk, uint8_t *data, uint32_t sector, uint32_t count)
{
	ARG_UNUSED(disk);
	return move(true, data, sector, count);
}

static int disk_write(struct disk_info *disk, const uint8_t *data, uint32_t sector, uint32_t count)
{
	ARG_UNUSED(disk);
	return move(false, (uint8_t *)data, sector, count);
}

static int flush(void)
{
	const uint8_t bytes[10] = {SCSI_FLUSH};
	uint8_t key, code;
	int ret;

	k_mutex_lock(&storage.lock, K_FOREVER);
	if (storage.udev == NULL || !storage.ready) {
		ret = -ENOMEDIUM;
	} else {
		ret = command(bytes, sizeof(bytes), false, NULL, 0);
		if (ret == -EACCES) {
			ret = sense(&key, &code);
			if (ret == 0 && key != SENSE_ILLEGAL) {         /* many sticks have no such command */
				ret = -EIO;
			}
		}
	}
	k_mutex_unlock(&storage.lock);
	return ret;
}

static int disk_ioctl(struct disk_info *disk, uint8_t cmd, void *data)
{
	switch (cmd) {
	case DISK_IOCTL_CTRL_INIT:
		return disk_start(disk);
	case DISK_IOCTL_CTRL_DEINIT:
		return 0;
	case DISK_IOCTL_CTRL_SYNC:
		return flush();
	case DISK_IOCTL_GET_SECTOR_COUNT:
		*(uint32_t *)data = storage.sectors;
		return 0;
	case DISK_IOCTL_GET_SECTOR_SIZE:
		*(uint32_t *)data = storage.sector_size;
		return 0;
	case DISK_IOCTL_GET_ERASE_BLOCK_SZ:
		*(uint32_t *)data = 1;
		return 0;
	default:
		return -ENOTSUP;
	}
}

static const struct disk_operations disk_operations = {
	.init = disk_start,
	.status = disk_status,
	.read = disk_read,
	.write = disk_write,
	.ioctl = disk_ioctl,
};

static struct disk_info disk = {
	.name = "USB",
	.ops = &disk_operations,
};

/* USB class */

static int storage_init(struct usbh_class_data *const c_data)
{
	ARG_UNUSED(c_data);
	return 0;
}

static int storage_completion(struct usbh_class_data *const c_data, struct uhc_transfer *const xfer)
{
	ARG_UNUSED(c_data);
	ARG_UNUSED(xfer);
	return 0;
}

/* The stick's commands wait until somebody uses the disk. */
static int storage_probe(struct usbh_class_data *const c_data, struct usb_device *const udev, const uint8_t iface)
{
	uint8_t number = iface == USBH_CLASS_IFNUM_DEVICE ? 0 : iface, ep_in = 0, ep_out = 0;
	const struct usb_desc_header *desc = usbh_desc_get_iface(udev, number);

	ARG_UNUSED(c_data);
	while (desc != NULL && (desc = usbh_desc_get_next(desc)) != NULL &&
	       desc->bDescriptorType != USB_DESC_INTERFACE) {
		const struct usb_ep_descriptor *ep = (const void *)desc;

		if (!usbh_desc_is_valid_endpoint(desc) ||
		    (ep->bmAttributes & USB_EP_TRANSFER_TYPE_MASK) != USB_EP_TYPE_BULK) {
			continue;
		}
		if (USB_EP_DIR_IS_IN(ep->bEndpointAddress)) {
			ep_in = ep->bEndpointAddress;
		} else {
			ep_out = ep->bEndpointAddress;
		}
	}
	if (ep_in == 0 || ep_out == 0) {
		return -ENOTSUP;
	}
	k_mutex_lock(&storage.lock, K_FOREVER);
	storage.interface = number;
	storage.ep_in = ep_in;
	storage.ep_out = ep_out;
	storage.ready = false;
	storage.udev = udev;
	k_mutex_unlock(&storage.lock);
	return 0;
}

static int storage_removed(struct usbh_class_data *const c_data)
{
	ARG_UNUSED(c_data);
	/* A command that is running fails soon, because the stick does not answer. */
	k_mutex_lock(&storage.lock, K_FOREVER);
	storage.ready = false;
	storage.udev = NULL;
	k_mutex_unlock(&storage.lock);
	return 0;
}

static struct usbh_class_api storage_api = {
	.init = storage_init,
	.completion_cb = storage_completion,
	.probe = storage_probe,
	.removed = storage_removed,
};

static const struct usbh_class_filter storage_filters[] = {
	{
		.class = CLASS_STORAGE,
		.sub = SUBCLASS_SCSI,
		.proto = PROTOCOL_BULK,
		.flags = USBH_CLASS_MATCH_CODE_TRIPLE,
	},
	{0},
};

USBH_DEFINE_CLASS(pano_storage, &storage_api, NULL, storage_filters);

static int register_disk(void)
{
	return disk_access_register(&disk);
}

SYS_INIT(register_disk, POST_KERNEL, CONFIG_KERNEL_INIT_PRIORITY_DEVICE);
