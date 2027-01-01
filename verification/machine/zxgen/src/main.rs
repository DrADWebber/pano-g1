// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
// Random programs for the ZX Spectrum, 48K and 128K, and what the emulator's CPU and sound chip do with them. The rest is
// here: the map of the memory, when the CPU waits, and a picture that is drawn as the beam moves. The emulator draws
// its picture at the end, so it can only confirm those that stand still, and it does in a session with a real ROM.
//
// Arguments: seed, instructions, output file. An odd seed is a 128K; see rtl/machine/zx_core.sv.
// File: cart16; then records with a leading letter:
//   P at32 len32 bytes        a part of the memory, before the start
//   S                         the start
//   I pc16 now32 af16 bc16 de16 hl16 ix16 iy16 sp16 irq sound16       after an instruction. sound: a sum of all so far
//   F 320x240 bytes           the picture: 3 bright, 2 green, 1 red, 0 blue
//   N n32                     the next n instructions have no records
//   K keys64 input            what is held down from now on. input: joystick, 5 the tape runs, 6 rewind it
//   E RAM                     the RAM at the end, 128 KB
use emu_core::cpu::z80::{Bus, Z80};
use emu_core::machine::spectrum::{keyboard, ula, Model, ZxSpectrum, MEM_128, MEM_48};
use emu_core::sound::ay::{Ay, AyKind};
use emu_core::{hid, AudioOut, Input, Machine as _, NoAudio};
use std::io::Write;

struct Rng(u32);
impl Rng {
    fn next(&mut self) -> u32 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 17;
        self.0 ^= self.0 << 5;
        self.0 >> 4
    }
    fn below(&mut self, n: u32) -> u32 {
        self.next() % n
    }
    fn byte(&mut self) -> u8 {
        self.next() as u8
    }
    fn of<T: Copy>(&mut self, all: &[T]) -> T {
        all[self.below(all.len() as u32) as usize]
    }
}

const W: usize = 320;

struct Last(i32);
impl AudioOut for Last {
    fn push(&mut self, l: i16, _: i16) {
        self.0 = l.into();
    }
}

/// The tape: blocks as in rtl/machine/zx_tape.sv, turned into the lengths of all pulses. The level is in the lowest bit.
fn pulses(tape: &[u8]) -> Vec<(u32, bool)> {
    let mut out = vec![];
    let (mut at, mut ear) = (0, false);
    while tape.len() >= at + 18 && tape[at + 17] != 0 {
        let word = |i: usize| u32::from(tape[at + i]) | u32::from(tape[at + i + 1]) << 8;
        let (pilot, count, zero, one, silence) = (word(0), word(2), word(8), word(10), word(12));
        let size = word(14) as usize | (tape[at + 16] as usize) << 16;
        let mut lengths = vec![pilot; count as usize];
        lengths.extend([word(4), word(6)]);
        for (i, byte) in tape[at + 18..at + 18 + size].iter().enumerate() {
            let bits = if i + 1 == size { tape[at + 17] } else { 8 };
            for bit in 0..bits {
                lengths.extend([if byte << bit & 0x80 != 0 { one } else { zero }; 2]);
            }
        }
        for n in lengths.into_iter().filter(|&n| n > 0) {
            ear = !ear;
            out.push((n, ear));
        }
        for i in 0..silence {
            ear = i == 0 && !ear;
            out.push((3500, ear));
        }
        at += 18 + size;
    }
    out
}

struct Machine {
    big: bool,
    now: u32,
    t: u32,         // in the frame
    frame: u32,
    mem: Vec<u8>,   // as the hardware has it, 2 MB
    page: u8,
    boot: bool,
    border: u8,
    speaker: u8,
    keys: [u8; 8],
    input: u8,
    bus: u8,
    ay: Ay,
    ay_t: u32,
    level: Last,
    sum: u16,
    tape: Vec<(u32, bool)>,
    pulse: usize,
    pulse_t: u32,
    ear: bool,
    bits: u8,
    screen: Vec<u8>,
    picture: Option<Vec<u8>>,
}
impl Machine {
    fn new(big: bool, boot: bool, mem: Vec<u8>) -> Self {
        let tape = pulses(&mem[0x140000..]);
        Machine {
            big, now: 0, t: 0, frame: 0, mem, page: if big { 0 } else { 0x30 }, boot, border: 7, speaker: 0,
            keys: [0; 8], input: 0, bus: 0xFF, ay: Ay::new(AyKind::Ay8912, 8 * emu_core::AUDIO_RATE, emu_core::AUDIO_RATE),
            ay_t: 0, level: Last(0), sum: 0, tape, pulse: 0, pulse_t: 0, ear: false, bits: 0,
            screen: vec![0; W * 240], picture: None,
        }
    }
    fn setting(&self) -> u16 {
        self.big as u16 | (self.boot as u16) << 1
    }
    fn timing(&self) -> ula::Timing {
        if self.big { ula::T128 } else { ula::T48 }
    }
    fn at(&self, a: u16) -> usize {
        let bank = match a >> 14 {
            0 if self.boot && a < 0x100 => return 0x108000 + a as usize,
            0 => return 0x100000 + (self.page as usize >> 4 & 1) * 0x4000 + a as usize,
            1 => 5,
            2 => 2,
            _ => self.page as usize & 7,
        };
        0x20000 + bank * 0x4000 + (a as usize & 0x3FFF)
    }
    /// One T-state
    fn pass(&mut self) {
        let k = self.timing();
        self.bus = 0xFF;
        // The border, two pixels. The picture's first ones are at first_paper_t.
        let from = k.first_paper_t as i32 - 24 * k.line_t as i32 - 16;
        let (row, beam) = ((self.t as i32 - from).div_euclid(k.line_t as i32), (self.t as i32 - from).rem_euclid(k.line_t as i32));
        let paper = (24..216).contains(&row) && (16..144).contains(&beam);
        if (0..240).contains(&row) && beam < 160 && !paper {
            self.screen[row as usize * W + beam as usize * 2..][..2].fill(self.border);
        }
        // The bytes of the picture, 3 T-states after the first one in which the CPU has to wait
        if let Some(d) = self.t.checked_sub(k.contention_start + 3) {
            let (y, x) = ((d / k.line_t) as usize, (d % k.line_t) as usize);
            if y < 192 && x < 128 && x % 8 < 4 {
                let col = x / 8 * 2 + x % 8 / 2;
                let base = 0x20000 + if self.page & 8 != 0 { 7 } else { 5 } * 0x4000;
                if x & 1 == 0 {
                    self.bus = self.mem[base + ((y & 0xC0) << 5 | (y & 7) << 8 | (y & 0x38) << 2 | col)];
                    self.bits = self.bus;
                } else {
                    self.bus = self.mem[base + 6144 + y / 8 * 32 + col];
                    let (c, bright) = (self.bus, self.bus >> 3 & 8);
                    let flash = c & 0x80 != 0 && self.frame & 16 != 0;
                    for i in 0..8 {
                        let ink = (self.bits >> (7 - i) & 1 != 0) != flash;
                        self.screen[(24 + y) * W + 32 + col * 8 + i] = bright | if ink { c & 7 } else { c >> 3 & 7 };
                    }
                }
            }
        }
        // The tape
        if self.input & 0x20 != 0 && self.pulse < self.tape.len() {
            self.pulse_t += 1;
            if self.pulse_t == self.tape[self.pulse].0 {
                self.pulse += 1;
                self.pulse_t = 0;
                self.ear = self.tape.get(self.pulse).map_or(self.ear, |p| p.1);
            }
        }
        self.now += 1;
        self.t += 1;
        if self.t == k.frame_t {
            self.t = 0;
            self.frame += 1;
            self.picture = Some(self.screen.clone());
        }
        self.ay_t += 1;
        if self.ay_t == 16 {
            self.ay_t = 0;
            self.ay.run(1, &mut self.level);
            let speaker = [0, 1500, 14884, 16384][self.speaker as usize];
            self.sum = self.sum.wrapping_mul(31).wrapping_add(((self.level.0 + speaker) >> 1) as u16);
        }
    }
    fn go(&mut self, t: u32) {
        for _ in 0..t {
            self.pass()
        }
    }
    fn wait(&mut self) {
        self.go(if self.big { ula::delay_128(self.t) } else { ula::delay(self.t) })
    }
    fn shared(&self, a: u16) -> bool {
        a >> 14 == 1 || a >> 14 == 3 && self.page & 1 != 0
    }
    fn access(&mut self, a: u16, t: u32) {
        if self.shared(a) {
            self.wait()
        }
        self.go(t)
    }
    fn port(&mut self, a: u16) {
        match (self.shared(a), a & 1 == 0) {
            (false, false) => self.go(4),
            (true, false) => {
                for _ in 0..4 {
                    self.wait();
                    self.go(1)
                }
            }
            (shared, true) => {
                if shared {
                    self.wait()
                }
                self.go(1);
                self.wait();
                self.go(3)
            }
        }
    }
    fn set_input(&mut self, keys: [u8; 8], input: u8) {
        if input & 0x40 != 0 {
            (self.pulse, self.pulse_t, self.ear) = (0, 0, false);
        }
        // The first edge comes with the start.
        if input & 0x20 != 0 && self.pulse == 0 && self.pulse_t == 0 {
            self.ear = self.tape.first().is_some_and(|p| p.1);
        }
        (self.keys, self.input) = (keys, input);
    }
}
impl Bus for Machine {
    fn fetch(&mut self, a: u16, _: u16) -> u8 {
        self.access(a, 4);
        let v = self.mem[self.at(a)];
        self.boot &= a < 0x100;
        v
    }
    fn read(&mut self, a: u16) -> u8 {
        self.access(a, 3);
        self.mem[self.at(a)]
    }
    fn write(&mut self, a: u16, v: u8) {
        self.access(a, 3);
        if a >= 0x4000 {
            let at = self.at(a);
            self.mem[at] = v;
        }
    }
    fn input(&mut self, a: u16) -> u8 {
        self.port(a);
        if a & 1 == 0 {
            let playing = self.input & 0x20 != 0 && self.pulse < self.tape.len();
            let ear = if playing { self.ear } else { self.speaker & 2 != 0 };
            let keys = (0..8).filter(|r| a >> (8 + r) & 1 == 0).fold(0, |k, r| k | self.keys[r]);
            0xA0 | (ear as u8) << 6 | !keys & 31
        } else if self.big && a & 0xC002 == 0xC000 {
            self.ay.read()
        } else if a & 0x20 == 0 {
            self.input & 31
        } else {
            self.bus
        }
    }
    fn output(&mut self, a: u16, v: u8) {
        self.port(a);
        if a & 1 == 0 {
            self.border = v & 7;
            self.speaker = v >> 3 & 3;
        }
        if self.big && a & 2 == 0 {
            match a >> 14 {
                0 | 1 if self.page & 0x20 == 0 => self.page = v,
                0 | 1 => {}
                2 => self.ay.write(v),
                _ => self.ay.select(v),
            }
        }
    }
    fn internal(&mut self, a: u16, t: u8) {
        for _ in 0..t {
            self.access(a, 1)
        }
    }
    fn int(&mut self) -> bool {
        self.t < self.timing().int_t
    }
}

struct Recorder {
    f: std::io::BufWriter<std::fs::File>,
    skipped: u32,
    frames: u32,
    pictures: std::collections::HashSet<Vec<u8>>,
    every: u32,
    irqs: u32,
}
impl Recorder {
    fn part(&mut self, at: usize, bytes: &[u8]) {
        self.f.write_all(b"P").unwrap();
        self.f.write_all(&(at as u32).to_le_bytes()).unwrap();
        self.f.write_all(&(bytes.len() as u32).to_le_bytes()).unwrap();
        self.f.write_all(bytes).unwrap();
    }
    fn flush(&mut self) {
        if self.skipped > 0 {
            self.f.write_all(b"N").unwrap();
            self.f.write_all(&self.skipped.to_le_bytes()).unwrap();
            self.skipped = 0;
        }
    }
    fn start(&mut self, m: &Machine, tape: usize) {
        self.f.write_all(&m.setting().to_le_bytes()).unwrap();
        self.part(0x20000, &m.mem[0x20000..0x40000]);
        self.part(0x100000, &m.mem[0x100000..0x108100]);
        self.part(0x140000, &m.mem[0x140000..0x140000 + tape]);
        self.keys(m);
        self.f.write_all(b"S").unwrap();
    }
    fn keys(&mut self, m: &Machine) {
        self.flush();
        self.f.write_all(b"K").unwrap();
        self.f.write_all(&m.keys).unwrap();
        self.f.write_all(&[m.input]).unwrap();
    }
    /// One instruction and its record
    fn step(&mut self, m: &mut Machine, cpu: &mut Z80) {
        cpu.step(m);
        self.irqs += (cpu.pc == 0x38) as u32;
        let picture = m.picture.take();
        if picture.is_none() && self.skipped + 1 < self.every {
            self.skipped += 1;
            return;
        }
        self.flush();
        if let Some(p) = picture {
            self.frames += 1;
            self.f.write_all(b"F").unwrap();
            self.f.write_all(&p).unwrap();
            self.pictures.insert(p);
        }
        self.f.write_all(b"I").unwrap();
        self.f.write_all(&cpu.pc.to_le_bytes()).unwrap();
        self.f.write_all(&m.now.to_le_bytes()).unwrap();
        self.f.write_all(&[cpu.f, cpu.a, cpu.c, cpu.b, cpu.e, cpu.d, cpu.l, cpu.h]).unwrap();
        for v in [cpu.ix, cpu.iy, cpu.sp] {
            self.f.write_all(&v.to_le_bytes()).unwrap();
        }
        self.f.write_all(&[m.int() as u8]).unwrap();
        self.f.write_all(&m.sum.to_le_bytes()).unwrap();
    }
    fn end(&mut self, m: &Machine) {
        self.flush();
        self.f.write_all(b"E").unwrap();
        self.f.write_all(&m.mem[0x20000..0x40000]).unwrap();
    }
}
fn recorder(name: &str, every: u32) -> Recorder {
    let f = std::io::BufWriter::new(std::fs::File::create(name).unwrap());
    Recorder { f, skipped: 0, frames: 0, pictures: Default::default(), every, irqs: 0 }
}

struct Code {
    c: Vec<u8>,
    res: u8,
}
impl Code {
    fn put(&mut self, b: &[u8]) {
        self.c.extend(b)
    }
    /// A to the next place in a page that is not shared
    fn keep(&mut self) {
        self.put(&[0x32, self.res, 0xBF]);
        self.res = self.res.wrapping_add(1);
    }
    fn out(&mut self, port: u16, v: u8) {
        self.put(&[0x01, port as u8, (port >> 8) as u8, 0x3E, v, 0xED, 0x79]);
    }
    fn input(&mut self, port: u16) {
        self.put(&[0x01, port as u8, (port >> 8) as u8, 0xED, 0x78]);
        self.keep();
    }
}

fn program(r: &mut Rng, big: bool, mut lock: bool, size: usize) -> Code {
    let mut c = Code { c: vec![], res: 0 };
    while c.c.len() < size {
        // No more changes of the pages from here on
        if lock && c.c.len() > 0x300 {
            c.out(0x7FFD, 0x31);
            lock = false;
        }
        // Mostly the picture or the odd banks, where the CPU has to wait
        let a = r.of(&[0x4000, 0x4000, 0x5000, 0xC000]) | r.next() as u16 & 0x0FFF;
        let (lo, hi) = (a as u8, (a >> 8) as u8);
        match r.below(24) {
            0..=2 => c.out(r.of(&[0xFE, 0x40FE, 0xC0FE, 0xBE]), r.byte()),
            3 | 4 => c.put(&[0x3E, r.byte(), 0xD3, 0xFE]),
            5 | 6 => c.put(&[0x3E, r.byte(), 0x32, lo, hi, 0x3A, lo, hi]),
            7 | 8 => {
                // Something that takes its time at such an address
                let ops: [&[u8]; 8] = [
                    &[0x34], &[0xCB, 0x06], &[0xED, 0x67], &[0xE3], &[0xDD, 0x34, 5], &[0xDD, 0xCB, 9, 0xC6], &[0xDD, 0x36, 1, 0x55], &[0xCB, 0x7E],
                ];
                let op = ops[r.below(8) as usize];
                c.put(&[0x21, lo, hi, 0xDD, 0x21, lo, hi]);
                c.put(op);
                if op == [0xE3] {
                    c.put(&[0xE3]) // the stack as it was
                }
            }
            9 => {
                // A small block, to or from there
                let b = r.next() as u16 & 0x1FF | 0xBC00;
                let (from, to) = if r.below(2) == 0 { (a, b) } else { (b, a & 0xDFFF) };
                c.put(&[0x21, from as u8, (from >> 8) as u8, 0x11, to as u8, (to >> 8) as u8, 0x01, 1 + r.byte() % 60, 0]);
                c.put(&[0xED, r.of(&[0xB0, 0xB0, 0xB8])]);
            }
            10 | 11 => c.input(r.of(&[0xFE, 0x7FFE, 0xBFFE, 0xFEFE, 0x00FE, 0x40FE, 0xA5FE])),
            12 | 13 => c.input(r.of(&[0xFF, 0x40FF, 0xC0FF, 0x1F, 0x401F, 0xFFFD, 0xFF, 0xFF])),
            14 | 15 if big => {
                // The page register, but almost never its lock
                let v = r.byte() & if r.below(1000) == 0 { 0xFF } else { 0xDF };
                c.out(r.of(&[0x7FFD, 0x7FFD, 0x3FFD, 0x7FFC]), v)
            }
            16..=18 if big => {
                c.out(0xFFFD, r.byte() & 0x1F);
                c.out(r.of(&[0xBFFD, 0x80FD]), r.byte());
                if r.below(3) == 0 {
                    c.input(0xFFFD)
                }
            }
            19 => c.put(&[0x06, r.byte() & 63, 0x10, 0xFE]),
            20 => c.put(&[0xED, 0x57, 0xED, 0x5F, 0x23, 0x09, 0xED, 0x42]),
            21 => c.put(&[if r.below(6) > 0 { 0xFB } else { 0xF3 }]),
            22 if r.below(12) == 0 => c.put(&[0xFB, 0x76]),
            _ => c.put(&[0xC5, 0xE5, 0xE1, 0xC1, 0x3C, 0x00]),
        }
    }
    c
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    if a[1] == "game" {
        return game(&a);
    }
    let seed: u32 = a[1].parse().unwrap();
    let count: usize = a[2].parse().unwrap();
    let mut r = Rng(seed.wrapping_mul(2654435761) | 1);
    for _ in 0..9 {
        r.next();
    }
    let big = seed & 1 != 0;
    let boot = seed & 2 != 0;

    let mut mem = vec![0; 1 << 21];
    // The RAM: bytes that compress well, and a program in two places
    let base: Vec<u8> = (0..0x400).map(|_| r.byte()).collect();
    for (i, v) in mem[0x20000..0x40000].iter_mut().enumerate() {
        *v = base[(i + i / 0x400 * 13) % 0x400];
    }
    let places = [0x6000u16, 0x8000];
    for (i, &at) in places.iter().enumerate() {
        let mut c = program(&mut r, big, seed % 8 == 5, 0x1A00);
        let next = places[1 - i];
        c.put(&[0xC3, next as u8, (next >> 8) as u8]);
        let to = 0x20000 + [5, 2][i] * 0x4000 + (at as usize & 0x3FFF);
        mem[to..to + c.c.len()].copy_from_slice(&c.c);
    }
    // Both ROMs: a start, and an interrupt that counts and makes a noise
    for rom in [0x100000, 0x104000] {
        for i in 0..0x4000 {
            mem[rom + i] = base[(i * 5 + rom / 0x4000) % 0x400];
        }
        mem[rom + 0x38..rom + 0x49].copy_from_slice(&[
            0xF5, 0x3A, 0x00, 0xBE, 0x3C, 0x32, 0x00, 0xBE, 0xE6, 0x17, 0xD3, 0xFE, 0xF1, 0xFB, 0xC9, 0, 0,
        ]);
    }
    let start = [0xF3, 0x31, 0x00, 0xBC, 0xED, 0x56, 0x3E, 0x3F, 0xED, 0x47, 0xFB, 0xC3, 0x00, 0x80];
    if boot {
        mem[0x108000..0x10800E].copy_from_slice(&start);
        mem[0x108038..0x10803B].copy_from_slice(&[0xFB, 0xC9, 0]);
    } else {
        mem[0x100000..0x10000E].copy_from_slice(&start);
        mem[0x104000..0x10400E].copy_from_slice(&start);
    }
    // A tape with short blocks
    let mut tape = vec![];
    for i in 0..60 {
        let size = r.below(5) as usize;
        let word = |r: &mut Rng, n: u32| if r.below(6) == 0 { 0 } else { 1 + r.below(n) as u16 };
        for n in [word(&mut r, 900), r.below(9) as u16, word(&mut r, 300), word(&mut r, 300), 1 + r.below(200) as u16, 1 + r.below(400) as u16] {
            tape.extend(n.to_le_bytes());
        }
        tape.extend([r.of(&[0, 0, 1, 2]), 0, size as u8, 0, 0, if i == 59 { 0 } else { 1 + r.byte() % 8 }]);
        for _ in 0..size {
            tape.push(r.byte());
        }
    }
    mem[0x140000..0x140000 + tape.len()].copy_from_slice(&tape);

    let mut m = Machine::new(big, boot, mem);
    m.set_input([0; 8], 0x20);
    // EVERY=1 records each instruction, to find the first one that goes wrong.
    let every = std::env::var("EVERY").map_or(6, |n| n.parse().unwrap());
    let mut rec = recorder(&a[3], every);
    let mut cpu = Z80::new();
    rec.start(&m, tape.len());
    let mut control = 0x20;
    for i in 0..count {
        if i % 1500 == 1499 {
            // Pause the tape, or rewind it, or let it run
            control = match (control, r.below(4)) {
                (0x20, 0) => 0,
                (0x20, _) => 0x20,
                (0, 0) => 0x40,
                _ => 0x20,
            };
            let keys = std::array::from_fn(|_| r.byte() & r.byte() & r.byte() & 31);
            m.set_input(keys, r.byte() & 31 | control);
            rec.keys(&m);
        }
        rec.step(&mut m, &mut cpu);
    }
    rec.end(&m);
    println!(
        "seed {seed}: {}, {} frames, {} different, {} T, {} interrupts, pulse {} of {}, pc {:04x}",
        if big { "128K" } else { "48K" }, rec.frames, rec.pictures.len(), m.now, rec.irqs, m.pulse, m.tape.len(), cpu.pc
    );
}

/// The blocks of a .tap or .tzx file, as the hardware wants them
fn convert(file: &[u8]) -> Vec<u8> {
    let mut out: Vec<u8> = vec![];
    let word = |at: usize| u16::from_le_bytes([file[at], file[at + 1]]);
    let mut block = |head: [u16; 7], bits: u8, data: &[u8]| {
        for n in head {
            out.extend(n.to_le_bytes());
        }
        out.extend(&(data.len() as u32).to_le_bytes()[..3]);
        out.push(bits);
        out.extend(data);
    };
    let pilots = |flag: u8| if flag < 128 { 8063 } else { 3223 };
    if !file.starts_with(b"ZXTape!") {
        let mut at = 0;
        while at + 2 < file.len() {
            let n = word(at) as usize;
            let data = &file[at + 2..at + 2 + n];
            block([2168, pilots(data[0]), 667, 735, 855, 1710, 1000], 8, data);
            at += 2 + n;
        }
    } else {
        let mut at = 10;
        while at < file.len() {
            let (id, b) = (file[at], at + 1);
            let long = |i: usize| word(b + i) as usize | (file[b + i + 2] as usize) << 16;
            at = b + match id {
                0x10 => {
                    let n = word(b + 2) as usize;
                    let data = &file[b + 4..b + 4 + n];
                    block([2168, pilots(data[0]), 667, 735, 855, 1710, word(b)], 8, data);
                    4 + n
                }
                0x11 => {
                    let n = long(15);
                    let head = [word(b), word(b + 10), word(b + 2), word(b + 4), word(b + 6), word(b + 8), word(b + 13)];
                    block(head, file[b + 12], &file[b + 18..b + 18 + n]);
                    18 + n
                }
                0x12 => {
                    block([word(b), word(b + 2), 0, 0, 0, 0, 0], 8, &[]);
                    4
                }
                0x13 => {
                    let n = file[b] as usize;
                    for i in (0..n).step_by(2) {
                        let second = if i + 1 < n { word(b + 3 + 2 * i) } else { 0 };
                        block([0, 0, word(b + 1 + 2 * i), second, 0, 0, 0], 8, &[]);
                    }
                    1 + 2 * n
                }
                0x14 => {
                    let n = long(7);
                    block([0, 0, 0, 0, word(b), word(b + 2), word(b + 5)], file[b + 4], &file[b + 10..b + 10 + n]);
                    10 + n
                }
                0x20 => {
                    block([0, 0, 0, 0, 0, 0, word(b)], 8, &[]);
                    2
                }
                0x21 | 0x30 => 1 + file[b] as usize,
                0x22 => 0,
                0x32 => 2 + word(b) as usize,
                0x33 => 1 + 3 * file[b] as usize,
                _ => panic!("a block of kind {id:02x}"),
            };
        }
    }
    out.extend([0; 18]);
    out
}

/// A session with a real ROM: LOAD and a tape, or random keys. They do not belong to us, so this is only to look at.
/// Without a tape, the whole emulator runs next to it, and must have the same registers after every frame.
fn game(a: &[String]) {
    let rom = std::fs::read(&a[2]).unwrap();
    let big = rom.len() == 0x8000;
    let frames: u32 = a[3].parse::<u32>().unwrap() * 50;
    let mut mem = vec![0; 1 << 21];
    let place = if big { 0x100000 } else { 0x104000 };
    mem[place..place + rom.len()].copy_from_slice(&rom);
    let tape = a.get(5).map_or(vec![0; 18], |name| convert(&std::fs::read(name).unwrap()));
    mem[0x140000..0x140000 + tape.len()].copy_from_slice(&tape);
    let mut m = Machine::new(big, false, mem);
    let mut rec = recorder(&a[4], 200);
    let mut cpu = Z80::new();
    rec.start(&m, tape.len());

    let mut small = Box::new(ZxSpectrum::<MEM_48>::with_model(Model::Zx48));
    let mut large = Box::new(ZxSpectrum::<MEM_128>::with_model(Model::Zx128));
    if big {
        large.load_roms_128(rom.leak()).unwrap();
    } else {
        small.load_rom(&rom).unwrap();
    }
    let (mut screen, mut same, mut compared) = (vec![0; W * 240], 0, 0);

    let mut r = Rng(4242);
    let letters: Vec<u8> = (hid::A..=hid::Z).collect();
    // LOAD "" on a 48K, and Enter in the menu of a 128K
    let quote: &[u8] = &[hid::LEFT_CTRL, hid::P];
    let load: Vec<&[u8]> = if big { vec![&[hid::ENTER]] } else { vec![&[hid::J], quote, quote, &[hid::ENTER]] };
    while rec.frames < frames {
        let frame = rec.frames;
        rec.step(&mut m, &mut cpu);
        if rec.frames == frame {
            continue;
        }
        let n = rec.frames as usize;
        if a.len() <= 5 {
            let other = if big {
                large.run_frame(&mut screen, &mut NoAudio);
                &large.cpu
            } else {
                small.run_frame(&mut screen, &mut NoAudio);
                &small.cpu
            };
            let regs = |c: &Z80| [c.pc, c.sp, c.ix, c.iy, c.hl(), c.de(), c.bc(), u16::from_le_bytes([c.f, c.a]), u16::from_le_bytes([c.r, c.i])];
            assert_eq!(regs(other), regs(&cpu), "the emulator went another way before frame {n}");
            compared += 1;
            // Ours was drawn in the frame, and the emulator's after it.
            same += (screen == m.screen) as u32;
        }
        let mut input = Input::default();
        let ready = 120;
        if n >= ready && n % 8 < 4 {
            let k = (n - ready) / 8;
            if a.len() > 5 {
                for &u in load.get(k).copied().unwrap_or(&[]) {
                    input.keys.set(u, true)
                }
            } else {
                // One of the same few keys, so that something happens
                let keys = [r.of(&letters), hid::ENTER, hid::SPACE, hid::DIGIT_1, hid::P, hid::K];
                if n % 8 == 0 {
                    input.keys.set(r.of(&keys), true);
                    if r.below(3) == 0 {
                        input.keys.set(hid::LEFT_CTRL, true)
                    }
                }
            }
        }
        // Keys change every fourth frame.
        if n % 4 == 0 || a.len() > 5 {
            small.set_input(&input);
            large.set_input(&input);
            let rows = keyboard::matrix(&input.keys).map(|k| !k & 31);
            let play = if a.len() > 5 && n > ready + 8 * load.len() + 50 { 0x20 } else { 0 };
            if rows != m.keys || play != m.input {
                m.set_input(rows, play);
                rec.keys(&m);
            }
        }
    }
    rec.end(&m);
    if let Ok(name) = std::env::var("PICTURE") {
        let mut f = std::fs::File::create(name).unwrap();
        write!(f, "P6\n320 240\n255\n").unwrap();
        for &p in &m.screen {
            let on = if p & 8 != 0 { 0xFF } else { 0xD7 };
            f.write_all(&[2, 4, 1].map(|b| if p & b != 0 { on } else { 0 })).unwrap();
        }
    }
    println!(
        "{}: {} frames, {} different, pulse {} of {}, pc {:04x}; the emulator had {same} of {compared} pictures the same",
        a[2], rec.frames, rec.pictures.len(), m.pulse, m.tape.len(), cpu.pc
    );
}
