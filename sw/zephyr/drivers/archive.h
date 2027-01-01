/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Files inside archives: .zip, .tar.gz, and .gz. Archives are read as a whole, because there is enough SDRAM. This file
 * knows nothing of Zephyr, so that it can be tested on its own.
 *
 * Not supported: other methods than stored and deflate, encrypted archives, ZIP64, and archives in several parts.
 */

#ifndef ARCHIVE_H_
#define ARCHIVE_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define ARCHIVE_NAME_MAX 256

enum archive_kind {
	ARCHIVE_ZIP,
	ARCHIVE_TAR,
	ARCHIVE_SINGLE,
};

struct archive {
	const uint8_t *data;
	size_t size;
	size_t at;                      /* of the next file's entry */
	uint32_t left;                  /* files in a .zip */
	enum archive_kind kind;
};

struct archive_file {
	char name[ARCHIVE_NAME_MAX];    /* with its folders. Longer names are cut. Empty for a .gz. */
	const uint8_t *data;            /* in the archive */
	size_t packed, size;
	uint32_t crc;
	bool deflated, checked;
	int error;                      /* why the file cannot be read, or 0 */
};

/* Opens an archive that is in memory. "space" is for the contents of a .gz or .tar.gz, and must stay as it is while the
 * archive is in use. A .zip does not need it.
 *
 * Returns 0, -EINVAL for a damaged file or none of these kinds, -ENOTSUP, or -ENOSPC.
 */
int archive_open(struct archive *archive, const uint8_t *data, size_t size, uint8_t *space, size_t space_size);

/* The next file. Folders and links are left out. Returns 1, 0 at the end, or -EINVAL. */
int archive_next(struct archive *archive, struct archive_file *file);

/* Unpacks a file and checks it. Returns 0, -EINVAL if it is damaged, -ENOTSUP, or -ENOSPC. */
int archive_extract(const struct archive_file *file, uint8_t *to, size_t to_size);

/* Whether a file's name ends like an archive's */
bool archive_is_name(const char *name);

/* Unpacks deflated data (RFC 1951). "used" and "size" get the lengths of the packed and the unpacked data.
 * Returns 0, -EINVAL, or -ENOSPC. Not for two threads at a time.
 */
int archive_inflate(const uint8_t *data, size_t data_size, uint8_t *to, size_t to_size, size_t *used, size_t *size);

#endif /* ARCHIVE_H_ */
