/* Copyright (c) 2026 A D Webber
 * SPDX-License-Identifier: Apache-2.0
 *
 * Plays games from a USB memory stick on the machine that is in the FPGA. The menu shows the files that the machine can use,
 * also inside archives.
 */

#include <errno.h>
#include <pano/input.h>
#include <pano/terminal.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <zephyr/drivers/uart.h>
#include <zephyr/kernel.h>
#include <zephyr/usb/usbh.h>

#include "archive.h"
#include "files.h"
#include "game.h"

#define LINES        24                 /* of the list */
#define WIDTH        78
#define REPEAT_FIRST 400                /* ms */
#define REPEAT_NEXT  60

#define KEY_A         0x04
#define KEY_ENTER     0x28
#define KEY_ESCAPE    0x29
#define KEY_BACKSPACE 0x2A
#define KEY_F1        0x3A
#define KEY_F12       0x45
#define KEY_HOME      0x4A
#define KEY_PAGE_UP   0x4B
#define KEY_END       0x4D
#define KEY_PAGE_DOWN 0x4E
#define KEY_RIGHT     0x4F
#define KEY_LEFT      0x50
#define KEY_DOWN      0x51
#define KEY_UP        0x52
#define KEY_PAD_ENTER 0x58

USBH_CONTROLLER_DEFINE(usb, DEVICE_DT_GET(DT_NODELABEL(usb0)));

static const struct game_machine *machine;
static struct files_list list;
static char path[FILES_PATH] = FILES_ROOT;
static char message[WIDTH + 1];
static size_t selected, top;
static bool played;                     /* since the list was read */

/* For who watches the UART */
static void report(const char *format, ...)
{
	static const struct device *const uart = DEVICE_DT_GET(DT_CHOSEN(zephyr_console));
	char text[160];
	va_list values;

	va_start(values, format);
	vsnprintf(text, sizeof(text), format, values);
	va_end(values);
	for (const char *c = text; *c != '\0'; c++) {
		if (*c == '\n') {
			uart_poll_out(uart, '\r');
		}
		uart_poll_out(uart, *c);
	}
}

static void show(const char *format, ...)
{
	char text[4 * WIDTH];
	va_list values;
	int size;

	va_start(values, format);
	size = vsnprintf(text, sizeof(text), format, values);
	va_end(values);
	(void)pano_terminal_write(text, MIN((size_t)size, sizeof(text) - 1));
}

/* The end of a long path says more than its start. */
static const char *tail(const char *text, size_t width)
{
	size_t size = strlen(text);

	return size > width ? text + size - width : text;
}

static void draw(bool stick)
{
	const char *option = machine->options[game_option];

	/* Bright white on blue at the top. Each line ends with the rest of it cleared. */
	show("\033[?25l\033[H\033[1;37;44m  %-60s%16s  \033[0m\r\n", machine->name, option != NULL ? option : "");
	show("  %s\033[K\r\n\033[K\r\n", stick ? tail(path + strlen(FILES_ROOT), WIDTH - 2) : "");
	for (size_t line = 0; line < LINES; line++) {
		size_t i = top + line;

		if (stick && i < list.count) {
			const struct files_entry *entry = &list.entries[i];

			show("%s %.*s%s \033[0m\033[K\r\n", i == selected ? " \033[7m" : " ", WIDTH - 5, entry->name,
			     entry->kind == FILES_FOLDER ? "/" : "");
		} else if (line == 0) {
			show("  %s\033[K\r\n", stick ? "There are no files for this machine here." : "Plug in a USB memory stick.");
		} else {
			show("\033[K\r\n");
		}
	}
	show("\033[1;33m  %s\033[0m\033[K\r\n", message);
	show("  Enter: start or open   Backspace: folder above%s%s\033[K", machine->options[0] != NULL ? "   F1: model" : "",
	     game_is_there() ? "   Esc: play on" : "");
}

static void set_message(const char *text)
{
	snprintf(message, sizeof(message), "%s", text);
	report("message: %s\n", text);
}

static const char *describe(int error)
{
	return error == -ENOTSUP ? "The archive has a format that we do not know"
	       : error == -EINVAL ? "The archive is damaged"
	       : error == -EFBIG || error == -ENOSPC ? "The file is too large"
						     : "The memory stick cannot be read";
}

/* Reads the list of the folder, and selects the entry with a name if there is one. */
static void open_path(const char *name)
{
	int ret = files_read_list(&list, path, machine->ends);

	selected = 0;
	top = 0;
	message[0] = '\0';
	for (size_t i = 0; name != NULL && i < list.count; i++) {
		if (strcmp(list.entries[i].name, name) == 0) {
			selected = i;
		}
	}
	if (ret != 0) {
		set_message(describe(ret));
	} else if (list.more) {
		set_message("There are more files than the list can show");
	}
	report("list: %s, %zu entries\n", path, list.count);
}

static void go_up(void)
{
	char *last = strrchr(path, '/');
	char name[FILES_NAME];

	if (last == path || last == NULL) {
		return;                         /* only the stick is left */
	}
	snprintf(name, sizeof(name), "%s", last + 1);
	*last = '\0';
	open_path(name);
}

/* Starts at the folder of this machine, if there is one. */
static void open_stick(void)
{
	static const char *const places[] = {FILES_ROOT "/emu", FILES_ROOT};

	for (size_t i = 0; i < ARRAY_SIZE(places); i++) {
		snprintf(path, sizeof(path), "%s/%s", places[i], machine->folder);
		if (files_exists(path)) {
			open_path(NULL);
			return;
		}
	}
	strcpy(path, FILES_ROOT);
	open_path(NULL);
}

static void start(const char *name, const char *inside)
{
	const uint8_t *data;
	size_t size;
	const char *wrong;
	int ret = files_read(path, inside, &data, &size);

	wrong = ret != 0 ? describe(ret) : game_start(name, data, size);
	if (wrong != NULL) {
		set_message(wrong);
		return;
	}
	message[0] = '\0';
	files_release();
	report("start: %s, %zu bytes\n", name, size);
	game_play();
	played = true;
	report("menu\n");
}

static void choose(void)
{
	size_t length = strlen(path);
	/* The list changes below. */
	static struct files_entry entry;
	bool was_archive;

	if (selected >= list.count) {
		return;
	}
	entry = list.entries[selected];
	if (archive_is_name(path)) {
		start(entry.name, entry.name);
		return;
	}
	if (length + 1 + strlen(entry.name) >= sizeof(path)) {
		set_message("The path is too long");
		return;
	}
	path[length] = '/';
	strcpy(path + length + 1, entry.name);
	if (entry.kind == FILES_FILE) {
		start(entry.name, NULL);
		path[length] = '\0';
		return;
	}
	was_archive = entry.kind == FILES_ARCHIVE;
	open_path(NULL);
	if (was_archive && list.count == 1) {
		/* Nearly all archives have one game. */
		entry = list.entries[0];
		start(entry.name, entry.name);
	}
	if (was_archive && list.count <= 1) {
		char text[sizeof(message)];

		/* Nothing to choose from: stay in the folder. */
		if (list.count == 0 && message[0] == '\0') {
			set_message("The archive has no file for this machine");
		}
		strcpy(text, message);
		(void)files_ready();            /* a game may have been played */
		go_up();
		strcpy(message, text);
	}
}

static void move(int distance)
{
	int to = (int)selected + distance;

	selected = (size_t)CLAMP(to, 0, MAX((int)list.count - 1, 0));
	top = selected < top ? selected : selected >= top + LINES ? selected - LINES + 1 : top;
}

/* To the next file that starts with a letter */
static void find_letter(char letter)
{
	for (size_t i = 1; i <= list.count; i++) {
		size_t at = (selected + i) % list.count;

		if ((list.entries[at].name[0] | 0x20) == letter) {
			move((int)at - (int)selected);
			return;
		}
	}
}

enum command {
	NONE,
	UP,
	DOWN,
	PAGE_UP,
	PAGE_DOWN,
	HOME,
	END,
	CHOOSE,
	BACK,
	PLAY_ON,
	OPTION,
	LETTER,                                 /* and the 25 after it */
};

/* What is held, as one command. The first that is found counts. */
static int command_of(const struct pano_input *input)
{
	static const struct {
		uint8_t key, command;
	} keys[] = {
		{KEY_UP, UP}, {KEY_DOWN, DOWN}, {KEY_PAGE_UP, PAGE_UP}, {KEY_PAGE_DOWN, PAGE_DOWN},
		{KEY_LEFT, PAGE_UP}, {KEY_RIGHT, PAGE_DOWN}, {KEY_HOME, HOME}, {KEY_END, END},
		{KEY_ENTER, CHOOSE}, {KEY_PAD_ENTER, CHOOSE}, {KEY_BACKSPACE, BACK}, {KEY_ESCAPE, PLAY_ON},
		{KEY_F12, PLAY_ON}, {KEY_F1, OPTION},
	};
	static const struct {
		uint16_t button;
		uint8_t command;
	} buttons[] = {
		{PANO_PAD_UP, UP}, {PANO_PAD_DOWN, DOWN}, {PANO_PAD_LEFT, PAGE_UP}, {PANO_PAD_RIGHT, PAGE_DOWN},
		{PANO_PAD_A, CHOOSE}, {PANO_PAD_B, BACK}, {PANO_PAD_START, PLAY_ON}, {PANO_PAD_Y, OPTION},
	};

	for (size_t i = 0; i < ARRAY_SIZE(keys); i++) {
		if (pano_input_key(input, keys[i].key)) {
			return keys[i].command;
		}
	}
	for (size_t i = 0; i < ARRAY_SIZE(buttons); i++) {
		if (((input->pads[0] | input->pads[1]) & buttons[i].button) != 0) {
			return buttons[i].command;
		}
	}
	for (int i = 0; i < 26; i++) {
		if (pano_input_key(input, (uint8_t)(KEY_A + i))) {
			return LETTER + i;
		}
	}
	return NONE;
}

static void do_command(int command, bool stick)
{
	switch (command) {
	case PLAY_ON:
		if (game_is_there()) {
			files_release();
			report("play on\n");
			game_play();
			played = true;
			report("menu\n");
		}
		break;
	case OPTION:
		game_option = machine->options[0] != NULL && !game_option;
		break;
	case CHOOSE:
		if (stick) {
			choose();
		}
		break;
	case BACK:
		if (stick) {
			go_up();
		}
		break;
	default:
		if (command >= LETTER && list.count != 0) {
			find_letter((char)('a' + command - LETTER));
		} else {
			static const int distances[LETTER] = {[UP] = -1, [DOWN] = 1, [PAGE_UP] = -LINES,
							     [PAGE_DOWN] = LINES, [HOME] = -FILES_MAX, [END] = FILES_MAX};

			move(command < LETTER ? distances[command] : 0);
		}
		break;
	}
}

static void menu(void)
{
	struct pano_input input;
	int last = NONE;
	int64_t next = 0;
	bool changed = true, was_there = false;

	while (true) {
		bool stick = files_ready();
		int command;

		if (stick != was_there) {
			was_there = stick;
			changed = true;
			message[0] = '\0';
			if (stick) {
				open_stick();
			}
		}
		if (played && stick) {
			char name[FILES_NAME];

			/* It may be another stick now. */
			snprintf(name, sizeof(name), "%s", selected < list.count ? list.entries[selected].name : "");
			open_path(name);
			if (list.count == 0) {
				open_stick();
			}
		}
		played = false;
		if (changed) {
			draw(stick);
			changed = false;
		}
		(void)pano_input_wait(&input, K_MSEC(20));
		command = command_of(&input);
		if (command != last) {
			next = k_uptime_get() + REPEAT_FIRST;
		} else if (command != NONE && command <= PAGE_DOWN && k_uptime_get() >= next) {
			next = k_uptime_get() + REPEAT_NEXT;
		} else {
			continue;
		}
		last = command;
		if (command != NONE) {
			do_command(command, stick);
			/* A key that ended the game must not do anything here. */
			pano_input_get(&input);
			last = command_of(&input);
			changed = true;
		}
	}
}

int main(void)
{
	int ret = usbh_init(&usb);

	ret = ret != 0 ? ret : usbh_enable(&usb);
	if (ret != 0) {
		printk("no USB: %d\n", ret);
		return 0;
	}
	machine = game_machine();
	if (machine == NULL) {
		printk("There is no emulated machine in this image.\n");
		return 0;
	}
	report("machine: %s\n", machine->name);
	menu();
	return 0;
}
