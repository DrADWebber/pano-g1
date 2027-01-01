/* Copyright (c) 2026 A D Webber */
/* SPDX-License-Identifier: Apache-2.0 */

#include "files.h"

#include <ctype.h>
#include <errno.h>
#include <ff.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <zephyr/fs/fs.h>
#include <zephyr/kernel.h>
#include <zephyr/storage/disk_access.h>

#include "archive.h"

/* A file as it is on the stick, and what is unpacked from it. They need not be cleared when the program starts. */
static __noinit uint8_t packed[FILES_LARGE];
static __noinit uint8_t unpacked[FILES_LARGE];

static FATFS fat;
static struct fs_mount_t mount = {.type = FS_FATFS, .mnt_point = FILES_ROOT, .fs_data = &fat};
static bool mounted;

bool files_ready(void)
{
	if (disk_access_status("USB") != DISK_STATUS_OK && disk_access_status("USB") != DISK_STATUS_UNINIT) {
		files_release();
		return false;
	}
	if (!mounted) {
		mounted = fs_mount(&mount) == 0;
	}
	return mounted;
}

void files_release(void)
{
	if (mounted) {
		(void)fs_unmount(&mount);
		mounted = false;
	}
}

bool files_has_end(const char *name, const char *ends)
{
	const char *end = strrchr(name, '.');
	size_t length = end != NULL ? strlen(end) : 0;

	if (length < 2) {
		return false;
	}
	for (; *ends != '\0'; ends++) {
		if (*ends == '.' && strncasecmp(ends, end, length) == 0 && ends[length] == '.') {
			return true;
		}
	}
	return false;
}

static void add(struct files_list *list, const char *name, int kind)
{
	struct files_entry *entry = &list->entries[list->count];

	if (list->count == FILES_MAX) {
		list->more = true;
		return;
	}
	strncpy(entry->name, name, sizeof(entry->name) - 1);
	entry->name[sizeof(entry->name) - 1] = '\0';
	entry->kind = kind;
	list->count++;
}

static int compare(const void *a, const void *b)
{
	const struct files_entry *one = a, *other = b;

	/* Archives are among the files. */
	if ((one->kind == FILES_FOLDER) != (other->kind == FILES_FOLDER)) {
		return one->kind == FILES_FOLDER ? -1 : 1;
	}
	return strcasecmp(one->name, other->name);
}

static int read_whole(const char *path, uint8_t *to, size_t room, size_t *size)
{
	struct fs_file_t file;
	ssize_t part;
	uint8_t more;
	int ret;

	fs_file_t_init(&file);
	ret = fs_open(&file, path, FS_O_READ);
	if (ret != 0) {
		return ret;
	}
	*size = 0;
	do {
		part = fs_read(&file, to + *size, MIN(room - *size, 65536));
		*size += part > 0 ? (size_t)part : 0;
	} while (part > 0 && *size < room);
	if (part > 0 && fs_read(&file, &more, 1) > 0) {
		part = -EFBIG;
	}
	(void)fs_close(&file);
	return part < 0 ? (int)part : 0;
}

/* The name of a .gz is that of its contents. */
static void name_in_gz(char *name, const char *path)
{
	const char *last = strrchr(path, '/');

	strncpy(name, last != NULL ? last + 1 : path, FILES_NAME - 1);
	name[FILES_NAME - 1] = '\0';
	last = strrchr(name, '.');
	if (last != NULL) {
		name[last - name] = '\0';
	}
}

static int open_archive(struct archive *archive, const char *path)
{
	size_t size;
	int ret = read_whole(path, packed, sizeof(packed), &size);

	return ret != 0 ? ret : archive_open(archive, packed, size, unpacked, sizeof(unpacked));
}

static int next_in_archive(struct archive *archive, struct archive_file *file, const char *path)
{
	int ret = archive_next(archive, file);

	if (ret == 1 && file->name[0] == '\0') {
		name_in_gz(file->name, path);
	}
	return ret;
}

static int list_archive(struct files_list *list, const char *path, const char *ends)
{
	static struct archive_file file;
	struct archive archive;
	int ret = open_archive(&archive, path);

	if (ret != 0) {
		return ret;
	}
	while ((ret = next_in_archive(&archive, &file, path)) == 1) {
		if (files_has_end(file.name, ends)) {
			add(list, file.name, FILES_FILE);
		}
	}
	/* What was found before the damage may still be good. */
	return list->count != 0 ? 0 : ret;
}

static int list_folder(struct files_list *list, const char *path, const char *ends)
{
	static struct fs_dirent entry;
	struct fs_dir_t dir;
	int ret;

	fs_dir_t_init(&dir);
	ret = fs_opendir(&dir, path);
	if (ret != 0) {
		return ret;
	}
	while ((ret = fs_readdir(&dir, &entry)) == 0 && entry.name[0] != '\0') {
		if (entry.name[0] == '.') {
			continue;               /* what other systems hide */
		}
		if (entry.type == FS_DIR_ENTRY_DIR) {
			add(list, entry.name, FILES_FOLDER);
		} else if (archive_is_name(entry.name)) {
			add(list, entry.name, FILES_ARCHIVE);
		} else if (files_has_end(entry.name, ends)) {
			add(list, entry.name, FILES_FILE);
		}
	}
	(void)fs_closedir(&dir);
	return ret;
}

int files_read_list(struct files_list *list, const char *path, const char *ends)
{
	int ret;

	list->count = 0;
	list->more = false;
	ret = archive_is_name(path) ? list_archive(list, path, ends) : list_folder(list, path, ends);
	qsort(list->entries, list->count, sizeof(list->entries[0]), compare);
	return ret;
}

int files_read(const char *path, const char *inside, const uint8_t **data, size_t *size)
{
	static struct archive_file file;
	struct archive archive;
	int ret;

	if (inside == NULL) {
		*data = packed;
		return read_whole(path, packed, sizeof(packed), size);
	}
	ret = open_archive(&archive, path);
	if (ret != 0) {
		return ret;
	}
	while ((ret = next_in_archive(&archive, &file, path)) == 1) {
		if (strcmp(file.name, inside) != 0) {
			continue;
		}
		*size = file.size;
		if (!file.checked) {
			*data = file.data;      /* unpacked and checked with its archive */
			return 0;
		}
		*data = unpacked;
		return archive_extract(&file, unpacked, sizeof(unpacked));
	}
	return ret != 0 ? ret : -ENOENT;
}

int files_read_exactly(const char *path, uint8_t *to, size_t size)
{
	size_t done;
	int ret = read_whole(path, to, size, &done);

	return ret != 0 ? ret : done == size ? 0 : -EINVAL;
}

bool files_exists(const char *path)
{
	static struct fs_dirent entry;

	return fs_stat(path, &entry) == 0;
}
