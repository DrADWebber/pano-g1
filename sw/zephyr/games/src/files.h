/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Files on the USB memory stick, also inside archives. Nothing is ever written to the stick.
 */

#ifndef FILES_H_
#define FILES_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define FILES_ROOT  "/USB:"
#define FILES_NAME  256
#define FILES_PATH  512
#define FILES_MAX   1024
#define FILES_LARGE (8 * 1024 * 1024)

struct files_entry {
	char name[FILES_NAME];
	enum {
		FILES_FOLDER,
		FILES_ARCHIVE,
		FILES_FILE,
	} kind;
};

struct files_list {
	struct files_entry entries[FILES_MAX];
	size_t count;
	bool more;                      /* than there is room for */
};

/* Whether there is a memory stick. Call it before the others, which it prepares. */
bool files_ready(void);

/* Lets go of the stick, so that it can be pulled out. */
void files_release(void);

/* Fills the list, in order, with the folders, the archives, and the files whose names end like one of "ends". That is a
 * list like ".nes.nsf.". "path" is a folder or an archive. Returns 0 or an error.
 */
int files_read_list(struct files_list *list, const char *path, const char *ends);

/* Whether a name ends like one of "ends" */
bool files_has_end(const char *name, const char *ends);

/* Reads a file into the shared memory, where it stays until the next call. "inside" is its name in the archive "path", or
 * NULL. Returns 0 or an error.
 */
int files_read(const char *path, const char *inside, const uint8_t **data, size_t *size);

/* Reads a file of exactly this size. */
int files_read_exactly(const char *path, uint8_t *to, size_t size);

/* Whether a folder or file exists */
bool files_exists(const char *path);

#endif /* FILES_H_ */
