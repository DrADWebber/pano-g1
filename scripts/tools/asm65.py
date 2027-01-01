#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""A small assembler for the 65SC02: enough for our boot ROMs.

A line has "label:", an instruction, "name = value", ".org address" or ".byte values", and a comment after ";".
Values are numbers ($ for hex), names, and sums or differences of these; < and > take the low and high byte.
"""

import argparse
import pathlib
import re
import sys

IMPLIED = {
    "brk": 0x00, "php": 0x08, "clc": 0x18, "ina": 0x1A, "plp": 0x28, "sec": 0x38, "dea": 0x3A, "rti": 0x40, "pha": 0x48,
    "cli": 0x58, "phy": 0x5A, "rts": 0x60, "pla": 0x68, "sei": 0x78, "ply": 0x7A, "dey": 0x88, "txa": 0x8A, "tya": 0x98,
    "txs": 0x9A, "tay": 0xA8, "tax": 0xAA, "clv": 0xB8, "tsx": 0xBA, "iny": 0xC8, "dex": 0xCA, "cld": 0xD8, "phx": 0xDA,
    "inx": 0xE8, "nop": 0xEA, "sed": 0xF8, "plx": 0xFA,
}
BRANCHES = {"bpl": 0x10, "bmi": 0x30, "bvc": 0x50, "bvs": 0x70, "bra": 0x80, "bcc": 0x90, "bcs": 0xB0, "bne": 0xD0,
            "beq": 0xF0}
# Opcodes by the form of the operand: immediate, zero page, zp,x, (zp),y, absolute, abs,x, abs,y, accumulator
FORMS = ("#", "z", "zx", "iy", "a", "ax", "ay", "acc")
OTHERS = {
    "ora": (0x09, 0x05, 0x15, 0x11, 0x0D, 0x1D, 0x19), "and": (0x29, 0x25, 0x35, 0x31, 0x2D, 0x3D, 0x39),
    "eor": (0x49, 0x45, 0x55, 0x51, 0x4D, 0x5D, 0x59), "adc": (0x69, 0x65, 0x75, 0x71, 0x6D, 0x7D, 0x79),
    "sta": (None, 0x85, 0x95, 0x91, 0x8D, 0x9D, 0x99), "lda": (0xA9, 0xA5, 0xB5, 0xB1, 0xAD, 0xBD, 0xB9),
    "cmp": (0xC9, 0xC5, 0xD5, 0xD1, 0xCD, 0xDD, 0xD9), "sbc": (0xE9, 0xE5, 0xF5, 0xF1, 0xED, 0xFD, 0xF9),
    "asl": (None, 0x06, 0x16, None, 0x0E, 0x1E, None, 0x0A), "rol": (None, 0x26, 0x36, None, 0x2E, 0x3E, None, 0x2A),
    "lsr": (None, 0x46, 0x56, None, 0x4E, 0x5E, None, 0x4A), "ror": (None, 0x66, 0x76, None, 0x6E, 0x7E, None, 0x6A),
    "inc": (None, 0xE6, 0xF6, None, 0xEE, 0xFE), "dec": (None, 0xC6, 0xD6, None, 0xCE, 0xDE),
    "stz": (None, 0x64, 0x74, None, 0x9C, 0x9E), "stx": (None, 0x86, None, None, 0x8E),
    "sty": (None, 0x84, 0x94, None, 0x8C), "ldx": (0xA2, 0xA6, None, None, 0xAE, None, 0xBE),
    "ldy": (0xA0, 0xA4, 0xB4, None, 0xAC, 0xBC), "cpx": (0xE0, 0xE4, None, None, 0xEC),
    "bit": (0x89, 0x24, 0x34, None, 0x2C, 0x3C),
    "cpy": (0xC0, 0xC4, None, None, 0xCC), "jmp": (None, None, None, None, 0x4C),
    "jsr": (None, None, None, None, 0x20),
}


class Assembler:
    def __init__(self):
        self.names = {}
        self.output = {}
        self.at = 0
        self.last = False

    def value(self, text):
        text = text.strip()
        if text[:1] in "<>" and text:
            number = self.value(text[1:])
            return number & 0xFF if text[0] == "<" else number >> 8
        total = 0
        for sign, term in re.findall(r"([+-]?)\s*(\$?\w+)", text):
            if term[0] == "$":
                number = int(term[1:], 16)
            elif term.isdigit():
                number = int(term)
            elif term in self.names:
                number = self.names[term]
            elif self.last:
                raise ValueError(f"unknown name {term}")
            else:
                number = 0xFFFF
            total += -number if sign == "-" else number
        return total

    def put(self, *data):
        for byte in data:
            if self.last and not 0 <= byte < 256:
                raise ValueError(f"{byte} does not fit in a byte")
            if self.last and self.at in self.output:
                raise ValueError(f"${self.at:04X} is used twice")
            self.output[self.at] = byte & 0xFF
            self.at += 1

    def instruction(self, name, operand):
        if name in IMPLIED and not operand:
            self.put(IMPLIED[name])
        elif name in BRANCHES:
            offset = self.value(operand) - self.at - 2
            if self.last and not -128 <= offset < 128:
                raise ValueError("the branch is too far")
            self.put(BRANCHES[name], offset & 0xFF)
        else:
            codes = dict(zip(FORMS, OTHERS[name], strict=False))
            indexed = re.fullmatch(r"(.*),\s*([xy])", operand)
            if operand[:1] == "#":
                form, number = "#", self.value(operand[1:])
            elif operand in ("", "a"):
                form, number = "acc", 0
            elif name == "jmp" and operand[:1] == "(":
                number = self.value(operand[1:].rstrip(")"))
                self.put(0x6C, number & 0xFF, number >> 8)
                return
            elif into := re.fullmatch(r"\((.*)\),\s*y", operand):
                form, number = "iy", self.value(into[1])
            else:
                number = self.value(indexed[1] if indexed else operand)
                index = indexed[2] if indexed else ""
                form = "z" + index if number < 256 and codes.get("z" + index) is not None else "a" + index
            if codes.get(form) is None:
                raise ValueError(f"{name} has no such form")
            self.put(codes[form], *{"acc": ()}.get(form, (number,) if form[0] != "a" else (number & 0xFF, number >> 8)))

    def line(self, text):
        text = text.split(";")[0].strip()
        if label := re.match(r"(\w+):", text):
            self.names[label[1]] = self.at
            text = text[label.end():].strip()
        if constant := re.fullmatch(r"(\w+)\s*=\s*(.+)", text):
            self.names[constant[1]] = self.value(constant[2])
        elif text:
            name, _, operand = text.partition(" ")
            if name == ".org":
                self.at = self.value(operand)
            elif name == ".byte":
                self.put(*(self.value(v) for v in operand.split(",")))
            else:
                self.instruction(name.lower(), operand.strip())

    def run(self, source):
        # Names are known from the second pass on. Those in the zero page must come before their use.
        for self.last in (False, False, True):
            self.output, self.at = {}, 0
            for number, text in enumerate(source.splitlines(), 1):
                try:
                    self.line(text)
                except (ValueError, KeyError) as error:
                    raise SystemExit(f"line {number}: {error}: {text.strip()}") from error
        return self.output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=pathlib.Path)
    parser.add_argument("binary", type=pathlib.Path, help="*.inc is text for a C array")
    parser.add_argument("--base", type=lambda v: int(v, 0), required=True)
    parser.add_argument("--size", type=lambda v: int(v, 0), default=0, help="up to the last byte, if missing")
    args = parser.parse_args()
    output = Assembler().run(args.source.read_text())
    if min(output) < args.base or (args.size and max(output) >= args.base + args.size):
        sys.exit("the program does not fit")
    data = bytes(output.get(args.base + i, 0x60) for i in range(args.size or max(output) - args.base + 1))
    if args.binary.suffix == ".inc":
        args.binary.write_text("".join(f"0x{byte:02x},\n" for byte in data))
    else:
        args.binary.write_bytes(data)
    print(f"{args.binary}: {len(output)} of {len(data)} bytes used")


if __name__ == "__main__":
    main()
