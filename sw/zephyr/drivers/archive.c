/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Files inside archives. Anything in them may be wrong: every length is compared with what is there.
 *
 * Written from RFC 1951 (deflate), RFC 1952 (gzip), PKWARE's APPNOTE.TXT (zip) and POSIX's pax (tar).
 */

#include "archive.h"

#include <errno.h>
#include <string.h>

/* Deflate */

#define CODE_MAX     15
#define LITERALS     288
#define DISTANCES    30
#define FAST_BITS    9
#define END_OF_BLOCK 256

/* A Huffman code. Short codes are found at once: the symbol and the code's length, or 0. */
struct code {
	uint16_t fast[1 << FAST_BITS];
	uint16_t count[CODE_MAX + 1];
	uint16_t symbols[LITERALS];
};

struct inflate {
	const uint8_t *data;
	size_t size, at;
	uint32_t bits;
	unsigned int count;             /* bits that are in "bits" */
	unsigned int missing;           /* bits behind the end of the data */
	uint8_t *to;
	size_t to_size, done;
};

static struct code literals, distances;

static void fill(struct inflate *in, unsigned int count)
{
	while (in->count < count) {
		if (in->at < in->size) {
			in->bits |= (uint32_t)in->data[in->at++] << in->count;
		} else {
			in->missing += 8;
		}
		in->count += 8;
	}
}

static uint32_t take(struct inflate *in, unsigned int count)
{
	uint32_t value;

	fill(in, count);
	value = in->bits & ((1U << count) - 1);
	in->bits >>= count;
	in->count -= count;
	return value;
}

/* Whether bits were used that are not there */
static bool overrun(const struct inflate *in)
{
	return in->missing > in->count;
}

/* Makes a code from the lengths of its symbols. An incomplete code is only allowed with a single symbol. */
static bool make_code(struct code *code, const uint8_t *lengths, unsigned int count)
{
	uint16_t next[CODE_MAX + 2], place[CODE_MAX + 2];
	int left = 1;

	memset(code, 0, sizeof(*code));
	for (unsigned int i = 0; i < count; i++) {
		code->count[lengths[i]]++;
	}
	code->count[0] = 0;
	next[1] = 0;
	place[1] = 0;
	for (unsigned int length = 1; length <= CODE_MAX; length++) {
		left = left * 2 - code->count[length];
		if (left < 0) {
			return false;
		}
		next[length + 1] = (uint16_t)((next[length] + code->count[length]) << 1);
		place[length + 1] = (uint16_t)(place[length] + code->count[length]);
	}
	if (left > 0 && (place[CODE_MAX + 1] > 1 || code->count[1] != place[CODE_MAX + 1])) {
		return false;
	}
	for (unsigned int i = 0; i < count; i++) {
		unsigned int length = lengths[i], reversed = 0, bits;

		if (length == 0) {
			continue;
		}
		code->symbols[place[length]++] = (uint16_t)i;
		bits = next[length]++;
		if (length > FAST_BITS) {
			continue;
		}
		/* Codes come with their first bit lowest. */
		for (unsigned int bit = 0; bit < length; bit++) {
			reversed |= (bits >> bit & 1) << (length - 1 - bit);
		}
		for (; reversed < 1U << FAST_BITS; reversed += 1U << length) {
			code->fast[reversed] = (uint16_t)(i << 4 | length);
		}
	}
	return true;
}

/* The next symbol, or -1 */
static int symbol(struct inflate *in, const struct code *code)
{
	int first = 0, index = 0, bits = 0;
	uint16_t fast;

	fill(in, CODE_MAX);
	fast = code->fast[in->bits & ((1U << FAST_BITS) - 1)];
	if (fast != 0) {
		in->bits >>= fast & 15;
		in->count -= fast & 15;
		return fast >> 4;
	}
	for (unsigned int length = 1; length <= CODE_MAX; length++) {
		int count = code->count[length];

		bits |= (int)(in->bits >> (length - 1) & 1);
		if (bits - first < count) {
			in->bits >>= length;
			in->count -= length;
			return code->symbols[index + bits - first];
		}
		index += count;
		first = (first + count) << 1;
		bits <<= 1;
	}
	return -1;
}

static int stored_block(struct inflate *in)
{
	size_t length;

	/* Whole bytes go back to the data. */
	(void)take(in, in->count % 8);
	if (overrun(in)) {
		return -EINVAL;
	}
	in->at -= (in->count - in->missing) / 8;
	in->bits = 0;
	in->count = 0;
	in->missing = 0;
	if (in->size - in->at < 4) {
		return -EINVAL;
	}
	length = (size_t)in->data[in->at] | (size_t)in->data[in->at + 1] << 8;
	if ((length ^ 0xFFFF) != ((size_t)in->data[in->at + 2] | (size_t)in->data[in->at + 3] << 8)) {
		return -EINVAL;
	}
	in->at += 4;
	if (length > in->size - in->at) {
		return -EINVAL;
	}
	if (length > in->to_size - in->done) {
		return -ENOSPC;
	}
	memcpy(in->to + in->done, in->data + in->at, length);
	in->at += length;
	in->done += length;
	return 0;
}

static bool fixed_codes(void)
{
	uint8_t lengths[LITERALS];

	memset(lengths, 8, 144);
	memset(lengths + 144, 9, 112);
	memset(lengths + 256, 7, 24);
	memset(lengths + 280, 8, 8);
	if (!make_code(&literals, lengths, LITERALS)) {
		return false;
	}
	memset(lengths, 5, 32);         /* the last two do not exist, but complete the code */
	return make_code(&distances, lengths, 32);
}

static bool dynamic_codes(struct inflate *in)
{
	static const uint8_t order[] = {16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15};
	uint8_t lengths[LITERALS + 32] = {0};
	unsigned int literal_count = take(in, 5) + 257, distance_count = take(in, 5) + 1, count = take(in, 4) + 4, done = 0;

	if (literal_count > 286 || distance_count > DISTANCES) {
		return false;
	}
	for (unsigned int i = 0; i < count; i++) {
		lengths[order[i]] = (uint8_t)take(in, 3);
	}
	if (!make_code(&literals, lengths, sizeof(order))) {
		return false;
	}
	memset(lengths, 0, sizeof(lengths));
	while (done < literal_count + distance_count) {
		int code = symbol(in, &literals);
		unsigned int repeat, rest = literal_count + distance_count - done;
		uint8_t length = 0;

		if (code < 0 || overrun(in)) {
			return false;
		}
		if (code < 16) {
			lengths[done++] = (uint8_t)code;
			continue;
		}
		if (code == 16) {
			if (done == 0) {
				return false;
			}
			length = lengths[done - 1];
			repeat = 3 + take(in, 2);
		} else {
			repeat = code == 17 ? 3 + take(in, 3) : 11 + take(in, 7);
		}
		if (repeat > rest) {
			return false;
		}
		memset(lengths + done, length, repeat);
		done += repeat;
	}
	return lengths[END_OF_BLOCK] != 0 && make_code(&literals, lengths, literal_count) &&
	       make_code(&distances, lengths + literal_count, distance_count);
}

static int packed_block(struct inflate *in)
{
	static const uint16_t length_base[] = {3,  4,  5,  6,  7,  8,  9,  10, 11,  13,  15,  17,  19,  23, 27,
					       31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258};
	static const uint8_t length_bits[] = {0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0};
	static const uint16_t distance_base[] = {1,   2,   3,   4,   5,   7,    9,    13,   17,   25,   33,   49,   65,    97,    129,
						 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577};

	while (true) {
		int code = symbol(in, &literals);
		size_t index, length, distance;

		if (code < 0 || overrun(in)) {
			return -EINVAL;
		}
		if (code == END_OF_BLOCK) {
			return 0;
		}
		if (code < END_OF_BLOCK) {
			if (in->done == in->to_size) {
				return -ENOSPC;
			}
			in->to[in->done++] = (uint8_t)code;
			continue;
		}
		index = (size_t)code - END_OF_BLOCK - 1;
		if (index >= sizeof(length_bits)) {
			return -EINVAL;
		}
		length = length_base[index] + take(in, length_bits[index]);
		code = symbol(in, &distances);
		if (code < 0 || code >= DISTANCES) {
			return -EINVAL;
		}
		distance = distance_base[code] + take(in, code < 2 ? 0 : (unsigned int)code / 2 - 1);
		if (distance > in->done || overrun(in)) {
			return -EINVAL;
		}
		if (length > in->to_size - in->done) {
			return -ENOSPC;
		}
		/* The source may reach into what is being written. */
		for (; length > 0; length--, in->done++) {
			in->to[in->done] = in->to[in->done - distance];
		}
	}
}

int archive_inflate(const uint8_t *data, size_t data_size, uint8_t *to, size_t to_size, size_t *used, size_t *size)
{
	struct inflate in = {.data = data, .size = data_size, .to = to, .to_size = to_size};
	bool last;
	int ret;

	do {
		unsigned int type;

		last = take(&in, 1) != 0;
		type = take(&in, 2);
		if (type == 0) {
			ret = stored_block(&in);
		} else if (type == 3 || !(type == 1 ? fixed_codes() : dynamic_codes(&in))) {
			ret = -EINVAL;
		} else {
			ret = packed_block(&in);
		}
	} while (ret == 0 && !last);
	*used = in.at - (in.count - in.missing) / 8;
	*size = in.done;
	return ret;
}

/* Archives */

#define ZIP_LOCAL       0x04034B50
#define ZIP_ENTRY       0x02014B50
#define ZIP_END         0x06054B50
#define ZIP_LOCAL_SIZE  30
#define ZIP_ENTRY_SIZE  46
#define ZIP_END_SIZE    22
#define ZIP_COMMENT_MAX 65535
#define TAR_BLOCK       512

static uint32_t get16(const uint8_t *data)
{
	return (uint32_t)data[0] | (uint32_t)data[1] << 8;
}

static uint32_t get32(const uint8_t *data)
{
	return get16(data) | get16(data + 2) << 16;
}

static uint32_t crc32(const uint8_t *data, size_t size)
{
	static uint32_t table[256];
	uint32_t crc = UINT32_MAX;

	if (table[1] == 0) {
		for (uint32_t i = 0; i < 256; i++) {
			uint32_t value = i;

			for (int bit = 0; bit < 8; bit++) {
				value = value >> 1 ^ ((value & 1) != 0 ? 0xEDB88320 : 0);
			}
			table[i] = value;
		}
	}
	for (size_t i = 0; i < size; i++) {
		crc = table[(crc ^ data[i]) & 0xFF] ^ crc >> 8;
	}
	return ~crc;
}

static void set_name(char *name, const uint8_t *from, size_t size)
{
	size = size < ARCHIVE_NAME_MAX ? size : ARCHIVE_NAME_MAX - 1;
	memcpy(name, from, size);
	name[size] = '\0';
}

static int open_zip(struct archive *archive)
{
	const uint8_t *data = archive->data;
	size_t end, start, size;

	/* The end has a comment of any length behind it. */
	if (archive->size < ZIP_END_SIZE) {
		return -EINVAL;
	}
	end = archive->size - ZIP_END_SIZE;
	while (get32(data + end) != ZIP_END || get16(data + end + 20) > archive->size - end - ZIP_END_SIZE) {
		if (end == 0 || archive->size - ZIP_END_SIZE - end >= ZIP_COMMENT_MAX) {
			return -EINVAL;
		}
		end--;
	}
	archive->left = get16(data + end + 10);
	size = get32(data + end + 12);
	start = get32(data + end + 16);
	if (archive->left == 0xFFFF || size == UINT32_MAX || start == UINT32_MAX || get16(data + end + 4) != 0 ||
	    get16(data + end + 6) != 0) {
		return -ENOTSUP;
	}
	if (start > end || size > end - start) {
		return -EINVAL;
	}
	archive->kind = ARCHIVE_ZIP;
	archive->at = start;
	return 0;
}

static int next_in_zip(struct archive *archive, struct archive_file *file)
{
	while (archive->left > 0) {
		const uint8_t *entry = archive->data + archive->at, *local;
		size_t rest = archive->size - archive->at, name, whole, offset, before;
		uint32_t flags, method;

		if (rest < ZIP_ENTRY_SIZE || get32(entry) != ZIP_ENTRY) {
			return -EINVAL;
		}
		name = get16(entry + 28);
		whole = ZIP_ENTRY_SIZE + name + get16(entry + 30) + get16(entry + 32);
		if (whole > rest) {
			return -EINVAL;
		}
		archive->at += whole;
		archive->left--;
		if (name == 0 || entry[ZIP_ENTRY_SIZE + name - 1] == '/') {
			continue;
		}
		set_name(file->name, entry + ZIP_ENTRY_SIZE, name);
		flags = get16(entry + 8);
		method = get16(entry + 10);
		file->deflated = method == 8;
		file->checked = true;
		file->crc = get32(entry + 16);
		file->packed = get32(entry + 20);
		file->size = get32(entry + 24);
		offset = get32(entry + 42);
		file->data = NULL;
		file->error = -EINVAL;
		if ((flags & 1) != 0 || (method != 0 && method != 8) || file->packed == UINT32_MAX ||
		    file->size == UINT32_MAX || offset == UINT32_MAX) {
			file->error = -ENOTSUP;
			return 1;
		}
		if (offset > archive->size || archive->size - offset < ZIP_LOCAL_SIZE) {
			return 1;
		}
		local = archive->data + offset;
		before = ZIP_LOCAL_SIZE + get16(local + 26) + get16(local + 28);
		rest = archive->size - offset;
		if (get32(local) != ZIP_LOCAL || before > rest || file->packed > rest - before) {
			return 1;
		}
		file->data = local + before;
		file->error = 0;
		return 1;
	}
	return 0;
}

/* A number in a tar header: octal, or binary with its first bit set */
static bool tar_number(const uint8_t *field, size_t size, uint32_t *value)
{
	uint64_t number = 0;
	size_t i = 0;

	if ((field[0] & 0x80) != 0) {
		number = field[0] & 0x7F;
		for (i = 1; i < size; i++) {
			number = number << 8 | field[i];
			if (number > UINT32_MAX) {
				return false;
			}
		}
		*value = (uint32_t)number;
		return true;
	}
	while (i < size && field[i] == ' ') {
		i++;
	}
	for (; i < size && field[i] >= '0' && field[i] <= '7'; i++) {
		number = number << 3 | (uint64_t)(field[i] - '0');
		if (number > UINT32_MAX) {
			return false;
		}
	}
	*value = (uint32_t)number;
	return i == size || field[i] == '\0' || field[i] == ' ';
}

static bool tar_header(const uint8_t *block)
{
	uint32_t sum = 0, expected;

	for (size_t i = 0; i < TAR_BLOCK; i++) {
		sum += i >= 148 && i < 156 ? ' ' : block[i];
	}
	return tar_number(block + 148, 8, &expected) && sum == expected && block[0] != '\0';
}

/* The path in a pax header: lines of "length key=value" */
static void pax_path(const uint8_t *data, size_t size, char *name)
{
	size_t at = 0;

	while (at < size) {
		size_t length = 0, i = at;

		for (; i < size && data[i] >= '0' && data[i] <= '9' && length < size; i++) {
			length = length * 10 + (size_t)(data[i] - '0');
		}
		if (i == size || data[i] != ' ' || length > size - at || at + length <= i + 1) {
			return;
		}
		i++;
		if (at + length - i > 6 && memcmp(data + i, "path=", 5) == 0) {
			set_name(name, data + i + 5, at + length - i - 6);
		}
		at += length;
	}
}

static size_t text_length(const uint8_t *text, size_t size)
{
	const uint8_t *end = (const uint8_t *)memchr(text, '\0', size);

	return end != NULL ? (size_t)(end - text) : size;
}

static int next_in_tar(struct archive *archive, struct archive_file *file)
{
	char long_name[ARCHIVE_NAME_MAX] = "";

	while (archive->size - archive->at >= TAR_BLOCK) {
		const uint8_t *header = archive->data + archive->at, *data = header + TAR_BLOCK;
		size_t rest = archive->size - archive->at - TAR_BLOCK, whole;
		uint32_t size;
		uint8_t type = header[156];

		if (header[0] == '\0' && text_length(header, TAR_BLOCK) == 0) {
			return 0;               /* the end is a block of zeros */
		}
		if (!tar_header(header) || !tar_number(header + 124, 12, &size) || size > rest) {
			return -EINVAL;
		}
		whole = ((size_t)size + TAR_BLOCK - 1) / TAR_BLOCK * TAR_BLOCK;
		archive->at += TAR_BLOCK + (whole < rest ? whole : rest);
		if (type == 'L') {
			set_name(long_name, data, text_length(data, size));
		} else if (type == 'x') {
			pax_path(data, size, long_name);
		} else if (type == '0' || type == '\0' || type == '7') {
			size_t name = text_length(header, 100);

			if (long_name[0] != '\0') {
				memcpy(file->name, long_name, sizeof(file->name));
			} else {
				size_t folder = 0;

				if (memcmp(header + 257, "ustar\0", 6) == 0) {
					folder = text_length(header + 345, 155);
				}
				set_name(file->name, header + 345, folder);
				if (folder != 0) {
					file->name[folder++] = '/';
				}
				name = name < ARCHIVE_NAME_MAX - 1 - folder ? name : ARCHIVE_NAME_MAX - 1 - folder;
				memcpy(file->name + folder, header, name);
				file->name[folder + name] = '\0';
			}
			long_name[0] = '\0';
			name = strlen(file->name);
			if (name == 0 || file->name[name - 1] == '/') {
				continue;               /* old archives have folders like this */
			}
			file->data = data;
			file->size = size;
			file->packed = size;
			file->deflated = false;
			file->checked = false;
			file->error = 0;
			return 1;
		} else if (type != 'g') {
			long_name[0] = '\0';
		}
	}
	return archive->at == archive->size ? 0 : -EINVAL;
}

static int open_gzip(struct archive *archive, uint8_t *space, size_t space_size)
{
	const uint8_t *data = archive->data;
	size_t size = archive->size, at = 10, used, unpacked;
	uint8_t flags;
	int ret;

	if (size < 18 || data[2] != 8) {
		return size < 18 ? -EINVAL : -ENOTSUP;
	}
	flags = data[3];
	if ((flags & 0xE0) != 0) {
		return -ENOTSUP;
	}
	if ((flags & 4) != 0) {
		at += 2 + get16(data + at);
	}
	/* A name and a comment */
	for (int bit = 3; bit <= 4; bit++) {
		if ((flags >> bit & 1) != 0 && at < size) {
			at += text_length(data + at, size - at) + 1;
		}
	}
	at += (flags & 2) != 0 ? 2 : 0;
	if (at > size) {
		return -EINVAL;
	}
	ret = archive_inflate(data + at, size - at, space, space_size, &used, &unpacked);
	if (ret != 0) {
		return ret;
	}
	at += used;
	if (size - at < 8 || get32(data + at) != crc32(space, unpacked) || get32(data + at + 4) != (uint32_t)unpacked) {
		return -EINVAL;
	}
	archive->data = space;
	archive->size = unpacked;
	archive->at = 0;
	archive->kind = unpacked >= TAR_BLOCK && tar_header(space) ? ARCHIVE_TAR : ARCHIVE_SINGLE;
	return 0;
}

int archive_open(struct archive *archive, const uint8_t *data, size_t size, uint8_t *space, size_t space_size)
{
	memset(archive, 0, sizeof(*archive));
	archive->data = data;
	archive->size = size;
	if (size >= 2 && data[0] == 0x1F && data[1] == 0x8B) {
		return open_gzip(archive, space, space_size);
	}
	return open_zip(archive);
}

int archive_next(struct archive *archive, struct archive_file *file)
{
	if (archive->kind == ARCHIVE_ZIP) {
		return next_in_zip(archive, file);
	}
	if (archive->kind == ARCHIVE_TAR) {
		return next_in_tar(archive, file);
	}
	if (archive->at != 0 || archive->size == 0) {
		return 0;
	}
	archive->at = archive->size;
	memset(file, 0, sizeof(*file));
	file->data = archive->data;
	file->size = archive->size;
	file->packed = archive->size;
	return 1;
}

int archive_extract(const struct archive_file *file, uint8_t *to, size_t to_size)
{
	if (file->error != 0) {
		return file->error;
	}
	if (file->size > to_size) {
		return -ENOSPC;
	}
	if (file->deflated) {
		size_t used, size;
		int ret = archive_inflate(file->data, file->packed, to, file->size, &used, &size);
		if (ret != 0 || size != file->size) {
			return -EINVAL;         /* also if there is more than the archive says */
		}
	} else if (file->packed != file->size) {
		return -EINVAL;
	} else {
		memcpy(to, file->data, file->size);
	}
	return file->checked && crc32(to, file->size) != file->crc ? -EINVAL : 0;
}

bool archive_is_name(const char *name)
{
	static const char *const ends[] = {".zip", ".tgz", ".gz"};
	size_t length = strlen(name);

	for (size_t i = 0; i < sizeof(ends) / sizeof(ends[0]); i++) {
		size_t end = strlen(ends[i]), same = 0;

		if (length <= end) {
			continue;
		}
		while (same < end && (name[length - end + same] | (ends[i][same] == '.' ? 0 : 0x20)) == ends[i][same]) {
			same++;
		}
		if (same == end) {
			return true;
		}
	}
	return false;
}
