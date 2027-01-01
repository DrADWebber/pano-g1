/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Waits for a USB memory stick, lists its files with a checksum of each, and leaves a copy of one of them. If
 * the stick is pulled out, it starts again with the next one.
 */

#include <ff.h>
#include <stdio.h>
#include <string.h>
#include <zephyr/fs/fs.h>
#include <zephyr/kernel.h>
#include <zephyr/storage/disk_access.h>
#include <zephyr/sys/crc.h>
#include <zephyr/usb/usbh.h>

#define ROOT "/USB:"

USBH_CONTROLLER_DEFINE(usb, DEVICE_DT_GET(DT_NODELABEL(usb0)));

static uint8_t data[16384];
static FATFS fat;
static struct fs_mount_t mount = {.type = FS_FATFS, .mnt_point = ROOT, .fs_data = &fat};

static int check_file(const char *path)
{
	struct fs_file_t file;
	uint32_t crc = 0;
	size_t size = 0;
	int ret;

	fs_file_t_init(&file);
	ret = fs_open(&file, path, FS_O_READ);
	if (ret != 0) {
		return ret;
	}
	while ((ret = fs_read(&file, data, sizeof(data))) > 0) {
		crc = crc32_ieee_update(crc, data, ret);
		size += ret;
	}
	fs_close(&file);
	printk("file %s %zu %08x\n", path + sizeof(ROOT), size, crc);
	return ret;
}

static int list(char *path, size_t room)
{
	struct fs_dirent entry;
	struct fs_dir_t dir;
	size_t length = strlen(path);
	int ret;

	fs_dir_t_init(&dir);
	ret = fs_opendir(&dir, path);
	while (ret == 0 && (ret = fs_readdir(&dir, &entry)) == 0 && entry.name[0] != '\0') {
		snprintf(path + length, room - length, "/%s", entry.name);
		ret = entry.type == FS_DIR_ENTRY_DIR ? list(path, room) : check_file(path);
		path[length] = '\0';
	}
	fs_closedir(&dir);
	return ret;
}

static int copy(const char *from, const char *to)
{
	struct fs_file_t in, out;
	int ret;

	fs_file_t_init(&in);
	fs_file_t_init(&out);
	ret = fs_open(&in, from, FS_O_READ);
	if (ret != 0) {
		return ret;
	}
	ret = fs_open(&out, to, FS_O_CREATE | FS_O_WRITE | FS_O_TRUNC);
	if (ret == 0) {
		int size;

		while ((size = fs_read(&in, data, sizeof(data))) > 0 && ret == 0) {
			int written = fs_write(&out, data, size);

			ret = written == size ? 0 : written < 0 ? written : -ENOSPC;
		}
		ret = ret != 0 ? ret : MIN(size, 0);
		ret = fs_close(&out) != 0 ? -EIO : ret;
	}
	fs_close(&in);
	return ret;
}

static int use_stick(void)
{
	static char path[300];
	int ret = fs_mount(&mount), unmounted;

	if (ret != 0) {
		return ret;
	}
	strcpy(path, ROOT);
	ret = list(path, sizeof(path));
	if (ret == 0) {
		ret = copy(ROOT "/COPY ME.BIN", ROOT "/a copy of it.bin");
	}
	unmounted = fs_unmount(&mount);
	return ret != 0 ? ret : unmounted;
}

int main(void)
{
	int ret = usbh_init(&usb);

	ret = ret != 0 ? ret : usbh_enable(&usb);
	if (ret != 0) {
		printk("no USB: %d\n", ret);
		return 0;
	}
	do {
		while (disk_access_status("USB") == DISK_STATUS_NOMEDIA) {
			k_msleep(10);
		}
		ret = use_stick();
		if (ret != 0) {
			printk("memory stick failed: %d\n", ret);
			k_msleep(100);
		}
	} while (ret != 0);
	printk("memory stick done\n");
	return 0;
}
