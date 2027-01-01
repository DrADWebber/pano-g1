// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
// Random Commodore 64 programs, and what the emulator's CPU, video chip and CIAs do with them. The bus between them
// and the voices of the sound chip are here, one cycle at a time.
//
// Arguments: seed, instructions, output file.
// Seed 0 is a fixed program, for what random ones hardly ever do: the clocks at twelve, and turning voice 3 off.
// File: 2 MB of memory as the hardware has it, but only the parts below; cart16; then records with a leading letter:
//   P at32 len32 bytes        a part of the memory. Before the start, or at that moment
//   S                         the start
//   I pc16 now32 a x y s p lines sound16      after an instruction. lines: IRQ, NMI. sound: a sum of all sound so far
//   F 160x240 bytes           the picture, two pixels in a byte, the left one in the lower half
//   N n32                     the next n instructions have no records
//   K keys8 joy1 joy2 restore what the player holds down from now on
//   E RAM colours             the end
use emu_core::cpu::mos6502::{Bus, Mos6502};
use emu_core::machine::c64::{cart, cia::Cia, vic};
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
        (self.next() >> 5) as u8
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Stage {
    Attack,
    Decay,
    Release,
}
struct Voice {
    acc: u32,
    noise: u32,
    stage: Stage,
    rate: u32,
    slow: u32,
    env: u32,
    gate: bool,
}
// The filter of the 6581: 2 pi f / 985,248 Hz * 2^19 for every 32nd cutoff, and for each resonance the damping, the
// shift of the frequency, and the gain of the band pass, from measurements in the emulator's sid.rs
const CUTOFF: [i64; 65] = [
    2473, 2700, 2943, 3119, 3216, 3317, 3317, 3397, 3510, 3886, 4444, 5427, 6608,
    8348, 9853, 11593, 13736, 16197, 18871, 22075, 25332, 27832, 30701, 33175, 35916, 39089,
    42274, 45070, 47444, 49647, 51071, 51965, 52585, 53848, 56326, 58867, 61118, 63248, 64793,
    65602, 66466, 67321, 68416, 70424, 71337, 72013, 72286, 72286, 72286, 72286, 72286, 72286,
    72286, 72286, 72286, 72286, 72286, 72286, 72286, 72286, 72286, 72286, 72286, 72286, 72286,
];
const DAMPING: [i64; 16] = [
    60621, 53050, 46426, 40627, 35553, 31113, 27229, 23827, 20852, 18248, 15969, 13974, 12229,
    10702, 9365, 8195,
];
const SHIFT: [i64; 16] = [
    65535, 63386, 61308, 59297, 57351, 55470, 53651, 51891, 50189, 48544, 46951, 45410, 43921,
    42481, 41087, 39739,
];
const BAND: [i64; 16] = [
    31515, 29482, 27580, 25800, 24135, 22578, 21121, 19758, 18483, 17291, 16384, 16384, 16384,
    16384, 16384, 16384,
];

/// The sound chip, every cycle, with the hardware's arithmetic
struct Sid {
    r: [u8; 32],
    v: [Voice; 3],
    sum: u16,
    direct: i64,
    filtered: i64,
    low: i64,
    band: i64,
    dc: i64,
    out: i64,
}
const RATES: [u32; 16] = [9, 32, 63, 95, 149, 220, 267, 313, 392, 977, 1954, 3126, 3907, 11720, 19532, 31251];
impl Sid {
    fn new() -> Self {
        let voice = || Voice { acc: 0, noise: 0x7FFFF8, stage: Stage::Release, rate: 0, slow: 0, env: 0, gate: false };
        Sid { r: [0; 32], v: [voice(), voice(), voice()], sum: 0, direct: 0, filtered: 0, low: 0, band: 0, dc: 0, out: 0 }
    }
    fn wave(&self, i: usize) -> u32 {
        let r = &self.r[7 * i..];
        let (acc, n) = (self.v[i].acc, self.v[i].noise);
        let mut out = if r[4] & 0xF0 == 0 { 0 } else { 0xFFF };
        if r[4] & 0x10 != 0 {
            let fold = acc ^ if r[4] & 4 != 0 { self.v[(i + 2) % 3].acc } else { 0 };
            out &= (if fold & 0x800000 != 0 { !acc } else { acc }) >> 11 & 0xFFF;
        }
        if r[4] & 0x20 != 0 {
            out &= acc >> 12;
        }
        if r[4] & 0x40 != 0 && acc >> 12 < (u32::from(r[3]) << 8 | u32::from(r[2])) & 0xFFF {
            out = 0;
        }
        if r[4] & 0x80 != 0 {
            let mut bits = 0;
            for b in [22, 20, 16, 13, 11, 7, 4, 2] {
                bits = bits << 1 | (n >> b & 1);
            }
            out &= bits << 4;
        }
        out
    }
    /// The filter and the volume, with the voices of the cycle before. A voice at full volume is +-32640.
    fn mix(&mut self) {
        let cutoff = usize::from(self.r[0x15] & 7) | usize::from(self.r[0x16]) << 3;
        let (at, part) = (cutoff >> 5, (cutoff & 31) as i64);
        let resonance = usize::from(self.r[0x17] >> 4);
        let w = CUTOFF[at] + ((CUTOFF[at + 1] - CUTOFF[at]) * part >> 5);
        let w = w * SHIFT[resonance] >> 16;
        let limit = (1 << 18) - 1;
        let high = self.filtered - (self.low >> 8) - ((self.band >> 9) * DAMPING[resonance] >> 13);
        let high = high.clamp(-limit - 1, limit);
        self.band += (high >> 1) * w >> 10;
        self.low += (self.band >> 9) * w >> 10;
        assert!(self.band.abs() < 1 << 26 && self.low.abs() < 1 << 26, "the filter overflows");
        let mode = self.r[0x18];
        let mut f = 0;
        if mode & 0x10 != 0 {
            f += self.low >> 8;
        }
        if mode & 0x20 != 0 {
            f += (self.band >> 9) * BAND[resonance] >> 13;
        }
        if mode & 0x40 != 0 {
            f += high * 23 >> 5;
        }
        // The chip adds a constant before the volume. So programs can play samples with the volume alone.
        let total = (self.direct + (f * 25 >> 5) + 81600).clamp(-(1 << 19), (1 << 19) - 1);
        let x = (total >> 2) * (i64::from(mode & 15) * 221);
        self.out = (x - (self.dc >> 8) >> 12).clamp(-32768, 32767);
        self.dc += (x << 8) - self.dc >> 17;
    }
    fn tick(&mut self) {
        self.mix();
        let mut rise = [false; 3];
        for i in 0..3 {
            let r = &self.r[7 * i..];
            let v = &mut self.v[i];
            if r[4] & 8 == 0 {
                let old = v.acc;
                v.acc = (old + (u32::from(r[1]) << 8 | u32::from(r[0]))) & 0xFFFFFF;
                rise[i] = !old & v.acc & 0x800000 != 0;
                if !old & v.acc & 0x80000 != 0 {
                    v.noise = (v.noise << 1 | (v.noise >> 22 ^ v.noise >> 17) & 1) & 0x7FFFFF;
                }
            }
        }
        for i in 0..3 {
            if self.r[7 * i + 4] & 2 != 0 && rise[(i + 2) % 3] {
                self.v[i].acc = 0;
            }
        }
        for i in 0..3 {
            let (ad, sr) = (self.r[7 * i + 5], self.r[7 * i + 6]);
            let v = &mut self.v[i];
            v.rate = (v.rate + 1) & 0x7FFF;
            let rate = match v.stage {
                Stage::Attack => ad >> 4,
                Stage::Decay => ad & 15,
                Stage::Release => sr & 15,
            };
            if v.rate == RATES[rate as usize] {
                v.rate = 0;
                if v.stage == Stage::Attack {
                    v.slow = 0;
                    v.env = (v.env + 1).min(255);
                    if v.env == 255 {
                        v.stage = Stage::Decay;
                    }
                } else {
                    v.slow += 1;
                    let n = match v.env {
                        94.. => 1,
                        55.. => 2,
                        27.. => 4,
                        15.. => 8,
                        7.. => 16,
                        1.. => 30,
                        0 => 1,
                    };
                    if v.slow >= n {
                        v.slow = 0;
                        let floor = if v.stage == Stage::Release { 0 } else { u32::from(sr >> 4) * 17 };
                        if v.env > floor {
                            v.env -= 1;
                        }
                    }
                }
            }
        }
        (self.direct, self.filtered) = (0, 0);
        for i in 0..3 {
            let w = i64::from(self.wave(i));
            // Combined waveforms are much quieter in the original.
            let w = match self.r[7 * i + 4] >> 4 {
                3 => (w >> 3) - (w >> 5),
                5 => (w >> 1) - (w >> 4),
                6 | 7 => 0,
                _ => w,
            };
            let s = (w - 2048) * i64::from(self.v[i].env) >> 4;
            if self.r[0x17] >> i & 1 != 0 {
                self.filtered += s;
            } else if i != 2 || self.r[0x18] & 0x80 == 0 {
                self.direct += s;
            }
        }
        self.sum = self.sum.wrapping_mul(31).wrapping_add(self.out as u16);
    }
    fn read(&self, reg: u8) -> u8 {
        match reg {
            0x19 | 0x1A => 0xFF,
            0x1B => (self.wave(2) >> 4) as u8,
            0x1C => self.v[2].env as u8,
            _ => 0,
        }
    }
    fn write(&mut self, reg: u8, value: u8) {
        self.r[reg as usize] = value;
        if reg < 21 && reg % 7 == 4 {
            let v = &mut self.v[reg as usize / 7];
            let gate = value & 1 != 0;
            if gate != v.gate {
                v.stage = if gate { Stage::Attack } else { Stage::Release };
                v.gate = gate;
            }
            if value & 8 != 0 {
                v.acc = 0;
                v.noise = 0x7FFFF8;
            }
        }
    }
}

struct Machine {
    now: u32,
    ram: Box<[u8; 0x10000]>,
    basic: Vec<u8>,
    kernal: Vec<u8>,
    chars: Box<[u8; 0x1000]>,
    colour: Box<[u8; 0x400]>,
    ddr: u8,
    port: u8,
    vic: vic::Vic,
    cia1: Cia,
    cia2: Cia,
    sid: Sid,
    cart: cart::Cart,
    keys: [u8; 8],
    joy: [u8; 2],
    restore: bool,
    screen: Vec<u8>,
}
impl Machine {
    fn new() -> Self {
        let mut vic = vic::Vic::new();
        vic.set_frame_skip(false);
        Machine {
            now: 0,
            ram: Box::new([0; 0x10000]),
            basic: vec![0; 0x2000],
            kernal: vec![0; 0x2000],
            chars: Box::new([0; 0x1000]),
            colour: Box::new([0; 0x400]),
            ddr: 0,
            port: 0,
            vic,
            cia1: Cia::new(),
            cia2: Cia::new(),
            sid: Sid::new(),
            cart: cart::Cart::new(),
            keys: [0; 8],
            joy: [0; 2],
            restore: false,
            screen: vec![0; vic::WIDTH * vic::HEIGHT],
        }
    }
    fn tick(&mut self) {
        self.now += 1;
        let bank = u16::from(!self.cia2.pa_out() & 3) << 14;
        let mem = vic::VicMem { ram: &self.ram, chargen: &self.chars, colour: &self.colour, bank };
        self.vic.tick(&mem, &mut self.screen, &mut vic::Direct);
        self.vic.sync(&mem, &mut self.screen, &mut vic::Direct);
        self.cia1.tick();
        self.cia2.tick();
        if self.now % 19705 == 0 {
            self.cia1.tod_pulse();
            self.cia2.tod_pulse();
        }
        self.sid.tick();
    }
    fn pins(&self) -> u8 {
        self.port & self.ddr | !self.ddr & 0x17
    }
    fn io_read(&mut self, a: u16) -> u8 {
        match a {
            0xD000..=0xD3FF => self.vic.read(a as u8),
            0xD400..=0xD7FF => self.sid.read(a as u8 & 0x1F),
            0xD800..=0xDBFF => self.colour[a as usize & 0x3FF] & 15,
            0xDC00..=0xDCFF => {
                let (pa, pb) = (self.cia1.pa_out(), self.cia1.pb_out());
                let (mut a_in, mut b_in) = (!self.joy[1], !self.joy[0]);
                for i in 0..8 {
                    if pa >> i & 1 == 0 {
                        b_in &= !self.keys[i];
                    }
                    if self.keys[i] & !pb != 0 {
                        a_in &= !(1 << i);
                    }
                }
                self.cia1.read(a as u8, a_in, b_in)
            }
            0xDD00..=0xDDFF => self.cia2.read(a as u8, 0xFF, 0xFF),
            _ => self.cart.io_read(a),
        }
    }
}
impl Bus for Machine {
    fn read(&mut self, a: u16) -> u8 {
        self.tick();
        while self.vic.ba_low() {
            self.tick();
        }
        let p = self.pins();
        let mode = self.cart.mode();
        match (a, mode) {
            (0, _) => self.ddr,
            (1, _) => p,
            (0x8000..=0x9FFF, cart::Mode::Ultimax) => self.cart.roml(a),
            (0xD000..=0xDFFF, cart::Mode::Ultimax) => self.io_read(a),
            (0xE000..=0xFFFF, cart::Mode::Ultimax) => self.cart.romh(a),
            (0x1000..=0xFFFF, cart::Mode::Ultimax) => 0xFF,
            (0x8000..=0x9FFF, cart::Mode::Rom8k | cart::Mode::Rom16k) if p & 3 == 3 => self.cart.roml(a),
            (0xA000..=0xBFFF, cart::Mode::Rom16k) if p & 2 != 0 => self.cart.romh(a),
            (0xA000..=0xBFFF, _) if p & 3 == 3 => self.basic[a as usize & 0x1FFF],
            (0xD000..=0xDFFF, _) if p & 7 > 4 => self.io_read(a),
            (0xD000..=0xDFFF, _) if p & 3 != 0 => self.chars[a as usize & 0xFFF],
            (0xE000..=0xFFFF, _) if p & 2 != 0 => self.kernal[a as usize & 0x1FFF],
            _ => self.ram[a as usize],
        }
    }
    fn write(&mut self, a: u16, v: u8) {
        self.tick();
        let p = self.pins();
        let ultimax = self.cart.mode() == cart::Mode::Ultimax;
        match a {
            0 => self.ddr = v,
            1 => self.port = v,
            0xD000..=0xDFFF if ultimax || p & 7 > 4 => {
                match a {
                    0xD000..=0xD3FF => self.vic.write(a as u8, v),
                    0xD400..=0xD7FF => self.sid.write(a as u8 & 0x1F, v),
                    0xD800..=0xDBFF => self.colour[a as usize & 0x3FF] = v,
                    0xDC00..=0xDCFF => self.cia1.write(a as u8, v),
                    0xDD00..=0xDDFF => self.cia2.write(a as u8, v),
                    _ => self.cart.io_write(a, v),
                }
                return;
            }
            0x1000..=0xFFFF if ultimax => return,
            _ => {}
        }
        self.ram[a as usize] = v;
    }
    fn irq(&mut self) -> bool {
        self.vic.irq() || self.cia1.irq()
    }
    fn nmi(&mut self) -> bool {
        self.cia2.irq() || self.restore
    }
}

struct Recorder {
    f: std::io::BufWriter<std::fs::File>,
    skipped: u32,
    frame: u32,
    frames: u32,
    pictures: std::collections::HashSet<Vec<u8>>,
    every: u32,
}
impl Recorder {
    fn part(&mut self, at: u32, bytes: &[u8]) {
        self.flush();
        self.f.write_all(b"P").unwrap();
        self.f.write_all(&at.to_le_bytes()).unwrap();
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
    fn start(&mut self, m: &mut Machine, cart: u16, images: &[(u32, Vec<u8>)]) -> Mos6502 {
        self.f.write_all(&cart.to_le_bytes()).unwrap();
        self.part(0, &m.ram[..]);
        self.part(0x1A000, &m.basic);
        self.part(0x1D000, &m.chars[..]);
        self.part(0x1E000, &m.kernal);
        self.part(0x2D800, &m.colour[..]);
        self.part(0x2DF00, &[0; 256]);
        for (at, bytes) in images {
            self.part(*at, bytes);
        }
        self.keys(m);
        self.f.write_all(b"S").unwrap();
        let mut cpu = Mos6502::new();
        cpu.reset(m);
        self.frame = m.vic.frame;
        cpu
    }
    fn keys(&mut self, m: &Machine) {
        self.flush();
        self.f.write_all(b"K").unwrap();
        self.f.write_all(&m.keys).unwrap();
        self.f.write_all(&[m.joy[0], m.joy[1], m.restore as u8]).unwrap();
    }
    /// One instruction and its record. False if the CPU has stopped for good.
    fn step(&mut self, m: &mut Machine, cpu: &mut Mos6502) -> bool {
        cpu.step(m);
        if cpu.jammed {
            return false;
        }
        let new = m.vic.frame != self.frame;
        self.frame = m.vic.frame;
        if !new && self.skipped + 1 < self.every {
            self.skipped += 1;
            return true;
        }
        self.flush();
        if new {
            self.frames += 1;
            let picture: Vec<u8> = m.screen.chunks(2).map(|p| p[0] | p[1] << 4).collect();
            self.f.write_all(b"F").unwrap();
            self.f.write_all(&picture).unwrap();
            self.pictures.insert(picture);
        }
        self.f.write_all(b"I").unwrap();
        self.f.write_all(&cpu.pc.to_le_bytes()).unwrap();
        self.f.write_all(&m.now.to_le_bytes()).unwrap();
        self.f.write_all(&[cpu.a, cpu.x, cpu.y, cpu.s, cpu.p, m.irq() as u8 | (m.nmi() as u8) << 1]).unwrap();
        self.f.write_all(&m.sid.sum.to_le_bytes()).unwrap();
        true
    }
    fn end(&mut self, m: &Machine) {
        self.flush();
        self.f.write_all(b"E").unwrap();
        self.f.write_all(&m.ram[..]).unwrap();
        let colours: Vec<u8> = m.colour.iter().map(|c| c & 15).collect();
        self.f.write_all(&colours).unwrap();
    }
}
fn recorder(name: &str, every: u32) -> Recorder {
    let f = std::io::BufWriter::new(std::fs::File::create(name).unwrap());
    Recorder { f, skipped: 0, frame: 0, frames: 0, pictures: Default::default(), every }
}

/// A .crt file
fn crt(kind: u16, exrom: bool, game: bool, chips: &[(u16, u16, Vec<u8>)]) -> &'static [u8] {
    let mut f = b"C64 CARTRIDGE   \0\0\0\x40\x01\0".to_vec();
    f.extend(kind.to_be_bytes());
    f.extend([!exrom as u8, !game as u8]);
    f.resize(0x40, 0);
    for (bank, load, data) in chips {
        f.extend(b"CHIP");
        f.extend((data.len() as u32 + 16).to_be_bytes());
        f.extend([0, 0]);
        f.extend(bank.to_be_bytes());
        f.extend(load.to_be_bytes());
        f.extend((data.len() as u16).to_be_bytes());
        f.extend(data);
    }
    Box::leak(f.into_boxed_slice())
}
/// What the hardware needs for a cartridge: its setting, and the parts of its memory
fn describe(file: &[u8]) -> (u16, Vec<(u32, Vec<u8>)>) {
    let c = emu_core::format::crt::Crt::parse(file).unwrap();
    let kind = match c.hardware {
        0 => 1,
        5 => 2,
        7 => 3,
        19 => 4,
        32 => 5,
        _ => panic!("unknown cartridge"),
    };
    let banks = c.chips().map(|c| u32::from(c.bank) + 1).max().unwrap().next_power_of_two();
    let mut parts: Vec<(u32, Vec<u8>)> = vec![(0x100000, vec![0xFF; 0x100000])];
    for chip in c.chips() {
        let at = u32::from(chip.bank) << 13;
        if kind == 2 && chip.load == 0x8000 {
            parts.push((0x180000 + at, chip.data[..0x2000].to_vec()));   // seen at both places
        }
        let mut data = chip.data.to_vec();
        if data.len() == 0x1000 {
            data.extend(chip.data);
        }
        if data.len() == 0x4000 {
            parts.push((0x180000 + at, data.split_off(0x2000)));
        }
        parts.push((if chip.load == 0x8000 { 0x100000 } else { 0x180000 } + at, data));
    }
    (kind | (c.exrom as u16) << 3 | (c.game as u16) << 4 | ((banks - 1) as u16) << 8, parts)
}

struct Code {
    at: usize,
    ram: Box<[u8; 0x10000]>,
    res: u16,
}
impl Code {
    fn put(&mut self, b: &[u8]) {
        self.ram[self.at..self.at + b.len()].copy_from_slice(b);
        self.at += b.len();
    }
    fn sta(&mut self, a: u16, v: u8) {
        self.put(&[0xA9, v, 0x8D, a as u8, (a >> 8) as u8]);
    }
    fn get(&mut self, a: u16) {
        self.put(&[0xAD, a as u8, (a >> 8) as u8, 0x8D, self.res as u8, (self.res >> 8) as u8]);
        self.res = 0x0600 | (self.res + 1) & 0x1FF;
    }
}
fn video(c: &mut Code, r: &mut Rng) {
    match r.below(16) {
        0..=2 => {
            let k = r.below(8) as u16;
            let v = r.byte();
            c.sta(0xD000 + 2 * k, v);
            let v = r.byte();
            c.sta(0xD001 + 2 * k, v);
        }
        3 => {
            let v = r.byte() & r.byte();
            c.sta(0xD010, v)
        }
        4 | 5 => {
            // Mostly a screen that is on
            let v = r.byte() & if r.below(3) > 0 { 0x3F } else { 0xFF } | if r.below(6) > 0 { 0x10 } else { 0 };
            c.sta(0xD011, v)
        }
        6 => {
            let v = r.byte();
            c.sta(0xD012, v)
        }
        7 => {
            let v = r.byte() | r.byte();
            c.sta(0xD015, v)
        }
        8 => {
            let v = r.byte();
            c.sta(0xD016, v)
        }
        9 => {
            let v = r.byte();
            c.sta(0xD018, v)
        }
        10 => {
            let v = r.byte();
            c.sta(0xD019, v);
            c.get(0xD019)
        }
        11 => {
            let v = r.byte();
            c.sta(0xD01A, v)
        }
        12 | 13 => {
            let v = r.byte();
            c.sta(0xD01B + r.below(3) as u16, v)
        }
        _ => {
            let v = r.byte();
            c.sta(0xD020 + r.below(15) as u16, v);
            c.get(0xD01E + r.below(2) as u16);
        }
    }
    if r.below(3) == 0 {
        // The height of a sprite must not change in cycle 15: then the emulator counts further than the chip can.
        if r.below(2) == 0 {
            c.put(&[0x78, 0xAD, 0x12, 0xD0, 0xCD, 0x12, 0xD0, 0xF0, 0xFB, 0xA2, 6, 0xCA, 0xD0, 0xFD]);
            let v = r.byte();
            c.sta(0xD017, v);
            c.put(&[0x58])
        }
        let k = r.below(0x40) as u16;
        c.get(0xD000 + k)
    }
}
fn timers(c: &mut Code, r: &mut Rng) {
    let base = if r.below(2) == 0 { 0xDC00 } else { 0xDD00 };
    match r.below(8) {
        0 => {
            for k in [4, 5, 6, 7] {
                let v = if k & 1 != 0 && r.below(3) > 0 { r.byte() & 3 } else { r.byte() };
                c.sta(base + k, v)
            }
        }
        1 | 2 => {
            let v = r.byte() | r.below(2) as u8;
            c.sta(base + 14 + r.below(2) as u16, v)
        }
        3 => {
            let v = r.byte() | if r.below(2) == 0 { 0x80 } else { 0 };
            c.sta(base + 13, v)
        }
        4 => {
            // The clock, near a carry
            let v = [0x11, 0x12, 0x91, 0x92, 0x09, 0x23][r.below(6) as usize];
            c.sta(base + 11, v);
            c.sta(base + 10, 0x59);
            c.sta(base + 9, 0x59);
            c.sta(base + 8, r.byte() | 8);
        }
        5 => {
            for k in [11, 10, 9, 8] {
                c.get(base + k)
            }
        }
        6 => {
            let v = r.byte();
            c.sta(base + [0, 1, 2, 3, 12][r.below(5) as usize], v)
        }
        _ => {
            for _ in 0..3 {
                let k = r.below(16) as u16;
                c.get(base + k)
            }
        }
    }
}
fn sound(c: &mut Code, r: &mut Rng) {
    let v = 0xD400 + 7 * r.below(3) as u16;
    for k in 0..7 {
        if r.below(2) == 0 {
            let mut b = r.byte();
            if k == 5 || k == 6 {
                b &= if r.below(2) == 0 { 0x33 } else { 0x77 }
            }
            if k == 4 && r.below(6) > 0 {
                b &= !8
            }
            c.sta(v + k, b)
        }
    }
    c.get(0xD41B);
    c.get(0xD41C);
    let k = r.below(32) as u16;
    c.get(0xD400 + k);
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    if a[1] == "game" {
        return game(&a);
    }
    if a[1] == "sound" {
        return sound_like_the_emulator(&a[2]);
    }
    let seed: u32 = a[1].parse().unwrap();
    let count: usize = a[2].parse().unwrap();
    let mut r = Rng(seed.wrapping_mul(2654435761) | 1);
    for _ in 0..9 {
        r.next();
    }
    let mut m = Machine::new();
    for b in m.basic.iter_mut().chain(m.kernal.iter_mut()).chain(m.chars.iter_mut()) {
        *b = r.byte()
    }
    for b in m.colour.iter_mut() {
        *b = r.byte() & 15
    }
    // The program stays below 0x1000, where a cartridge cannot hide it.
    let mut c = Code { at: 0x800, ram: Box::new([0; 0x10000]), res: 0x600 };
    for i in 0x1000..0x10000 {
        c.ram[i] = r.byte()
    }
    // Sprites with holes, so that not everything collides
    for i in 0x2000..0x3000 {
        c.ram[i] &= r.byte()
    }
    // Interrupts: note where the picture is, acknowledge, count
    let handler = [
        0x48u8, 0xAD, 0x12, 0xD0, 0x85, 0x10, 0xAD, 0x19, 0xD0, 0x8D, 0x19, 0xD0, 0xAD, 0x0D, 0xDC, 0x85, 0x11, 0xAD, 0x0D,
        0xDD, 0x85, 0x12, 0xE6, 0x13, 0x68, 0x40,
    ];
    c.ram[0x400..0x400 + handler.len()].copy_from_slice(&handler);
    let vectors = [0x00u8, 0x04, 0x00, 0x08, 0x00, 0x04];
    c.ram[0xFFFA..].copy_from_slice(&vectors);
    m.kernal[0x1FFA..].copy_from_slice(&vectors);

    let chip = |r: &mut Rng| {
        let mut d: Vec<u8> = (0..0x2000).map(|_| r.byte()).collect();
        d[0x1FFA..].copy_from_slice(&vectors);
        d
    };
    let (mut setting, mut images) = (0, vec![]);
    let kind = seed % 7;
    if kind > 0 {
        let hardware = [0u16, 0, 0, 5, 7, 19, 32][kind as usize];
        let mut chips = vec![];
        for bank in 0..if hardware == 0 { 1 } else { 4 } {
            chips.push((bank, 0x8000, chip(&mut r)));
            if hardware == 0 || hardware == 32 {
                chips.push((bank, 0xA000, chip(&mut r)))
            }
        }
        let file = crt(hardware, kind != 2, kind != 5 && kind != 4, &chips);
        m.cart.load(file).ok().unwrap();
        (setting, images) = describe(file);
    }

    c.put(&[0x78, 0xD8, 0xA2, 0xFF, 0x9A]);
    c.sta(0, 0x2F);
    c.sta(1, 0x37);
    c.sta(0xD011, 0x1B);
    c.sta(0xD016, 0x08);
    c.sta(0xD018, 0x14);
    c.sta(0xDD02, 0x03);
    c.sta(0xDD00, 0x03);
    // One voice through the filter, so that every program has sound
    for (register, v) in [(0x01, 0x20), (0x05, 0x00), (0x06, 0xF0), (0x16, 0x60), (0x17, 0xF1), (0x18, 0x1F), (0x04, 0x21)] {
        c.sta(0xD400 + register, v);
    }
    if seed == 0 {
        // Both clocks are just before twelve, one in the morning and one in the evening.
        for (base, hour) in [(0xDC00, 0x11), (0xDD00, 0x91)] {
            for (register, v) in [(14, 0x80), (11, hour), (10, 0x59), (9, 0x59), (8, 0x09)] {
                c.sta(base + register, v)
            }
        }
        for (register, v) in [(0x0F, 0x30), (0x13, 0x00), (0x14, 0xF0), (0x12, 0x21)] {
            c.sta(0xD400 + register, v)
        }
    }
    let top = c.at;
    if seed == 0 {
        // Voice 3 off and on
        for mode in [0x9F, 0x1F] {
            c.sta(0xD418, mode);
            for base in [0xDC00, 0xDD00] {
                for k in [11, 10, 9, 8] {
                    c.get(base + k)
                }
            }
            c.put(&[0xA2, 0x60, 0xCA, 0xD0, 0xFD]);
        }
    }
    while seed != 0 && c.at < 0xF80 {
        match r.below(20) {
            0..=8 => video(&mut c, &mut r),
            9..=12 => timers(&mut c, &mut r),
            13 => sound(&mut c, &mut r),
            14 => {
                let v = r.byte();
                c.sta(0xDD00, v);
            }
            15 => {
                // Another map of the memory, a few accesses with it, and back
                let v = r.byte();
                c.put(&[0x78]);
                c.sta(1, v);
                if r.below(4) == 0 {
                    let v = r.byte();
                    c.sta(0, v)
                }
                for _ in 0..4 {
                    let x = [0x8000, 0xA000, 0xC000, 0xD000, 0xE000, 0xD800, 0x0000][r.below(7) as usize] | r.byte() as u16;
                    if r.below(3) == 0 && x != 0 && x != 1 {
                        let v = r.byte();
                        c.sta(x, v)
                    }
                    c.get(x)
                }
                c.sta(0, 0x2F);
                c.sta(1, 0x37);
            }
            16 => {
                // Into the memory that the video chip shows
                for _ in 0..4 {
                    let v = r.byte();
                    let x = 0x1000 + r.below(0x3000) as u16;
                    c.sta(x, v);
                    let x = 0xD800 + r.below(0x400) as u16;
                    c.sta(x, v);
                }
            }
            17 => {
                let v = r.byte();
                let x = [0xDE00, 0xDE00, 0xDE02, 0xDF10, 0xDE05][r.below(5) as usize];
                c.sta(x, v);
                c.get(x);
                c.get(0x8000 | r.byte() as u16);
                c.get(0xA000 | r.byte() as u16);
            }
            18 => {
                let x = r.byte();
                c.put(&[0xA2, x, 0xCA, 0xD0, 0xFD]);
            }
            _ => c.put(&[if r.below(4) > 0 { 0x58 } else { 0x78 }]),
        }
    }
    // Long pauses, so that the pictures show more than one state per line
    c.put(&[0x4C, top as u8, (top >> 8) as u8]);
    m.ram = c.ram;
    for k in m.keys.iter_mut() {
        *k = r.byte() & r.byte() & r.byte()
    }
    m.joy = [r.byte() & 31 & r.byte(), r.byte() & 31 & r.byte()];
    // EVERY=1 records each instruction, to find the first one that goes wrong.
    let every = std::env::var("EVERY").map_or(6, |n| n.parse().unwrap());
    let mut rec = recorder(&a[3], every);
    let mut cpu = rec.start(&mut m, setting, &images);
    for i in 0..count {
        if i % 5000 == 4999 {
            m.keys[r.below(8) as usize] = r.byte();
            m.restore = r.below(2) == 0;
            rec.keys(&m);
        }
        if !rec.step(&mut m, &mut cpu) {
            break;
        }
    }
    rec.end(&m);
    println!("seed {seed}: {} frames, {} different, {} cycles, pc {:04x}", rec.frames, rec.pictures.len(), m.now, cpu.pc);
}

/// The real ROMs and a program, with random use of the joystick. Only to look at: neither belongs to us.
fn game(a: &[String]) {
    let dir = std::path::Path::new(&a[2]);
    let mut m = Machine::new();
    m.basic = std::fs::read(dir.join("basic.rom")).unwrap();
    m.kernal = std::fs::read(dir.join("kernal.rom")).unwrap();
    m.chars.copy_from_slice(&std::fs::read(dir.join("chargen.rom")).unwrap());
    let file: &'static [u8] = Box::leak(std::fs::read(&a[3]).unwrap().into_boxed_slice());
    let is_cart = file.starts_with(b"C64 CARTRIDGE");
    let (mut setting, mut images) = (0, vec![]);
    if is_cart {
        m.cart.load(file).ok().unwrap();
        (setting, images) = describe(file);
    }
    let end = (a[4].parse::<f64>().unwrap() * 985248.0) as u32;
    let mut rec = recorder(&a[5], 1000);
    let mut cpu = rec.start(&mut m, setting, &images);
    let mut r = Rng(0x1234567);
    let (mut loaded, mut next) = (is_cart, 6_000_000);
    while m.now < end {
        if !loaded && m.now > 3_000_000 {
            loaded = true;
            let at = usize::from(file[0]) | usize::from(file[1]) << 8;
            m.ram[at..at + file.len() - 2].copy_from_slice(&file[2..]);
            rec.part(at as u32, &file[2..]);
            let to = (at + file.len() - 2) as u16;
            for p in [0x2D, 0x2F, 0x31, 0xAE] {
                m.ram[p..p + 2].copy_from_slice(&to.to_le_bytes());
                rec.part(p as u32, &to.to_le_bytes());
            }
            m.ram[0x277..0x27B].copy_from_slice(b"RUN\r");
            m.ram[0xC6] = 4;
            rec.part(0x277, b"RUN\r");
            rec.part(0xC6, &[4]);
        }
        if m.now > next {
            next += 300_000;
            m.joy[1] = [0x10, 0, 0x10, 1, 2, 4, 8, 0x14, 0x18, 0x11][r.below(10) as usize];
            m.joy[0] = if r.below(3) == 0 { 0x10 } else { 0 };
            m.keys = [0; 8];
            if r.below(3) == 0 {
                m.keys[7] = 0x10; // space
            }
            rec.keys(&m);
        }
        if !rec.step(&mut m, &mut cpu) {
            break;
        }
    }
    rec.end(&m);
    println!("{}: {} frames, {} different, pc {:04x}", a[3], rec.frames, rec.pictures.len(), cpu.pc);
    if let Some(name) = a.get(6) {
        let mut out = format!("P6\n{} {}\n255\n", vic::WIDTH, vic::HEIGHT).into_bytes();
        for &p in &m.screen {
            let c = vic::COLOURS[p as usize];
            out.extend([(c >> 16) as u8, (c >> 8) as u8, c as u8]);
        }
        std::fs::write(name, out).unwrap();
    }
}

/// Plays the same notes on the emulator's sound chip and on ours, and compares how loud they are, for each octave.
/// Argument: a folder for the two recordings of each case (raw, 16 bits, 48 kHz)
fn sound_like_the_emulator(folder: &str) {
    use emu_core::machine::c64::sid;
    let mut cases: Vec<(String, Vec<(u8, u8)>)> = vec![];
    for (wave, ctrl) in [("triangle", 0x11u8), ("saw", 0x21), ("pulse", 0x41), ("noise", 0x81), ("tri+pulse", 0x51)] {
        let base = vec![(5u8, 0x00u8), (6, 0xF0), (2, 0x00), (3, 0x06), (0, 0x00), (1, 0x20), (4, ctrl)];
        cases.push((wave.into(), [&base[..], &[(0x18, 0x0F)]].concat()));
        for (name, mode, cutoff, res) in [
            ("low", 0x1Fu8, 0x40u8, 0u8), ("low", 0x1F, 0x70, 0xF0), ("band", 0x2F, 0x60, 0x80), ("high", 0x4F, 0x60, 0),
            ("low", 0x1F, 0x20, 0x40), ("low+high", 0x5F, 0x50, 0xF0), ("low", 0x1F, 0xF0, 0),
        ] {
            let filter = [(0x16u8, cutoff), (0x17, res | 1), (0x18, mode)];
            cases.push((format!("{wave} {name} {cutoff:02x} {res:02x}"), [&base[..], &filter].concat()));
        }
    }
    let (mut worst, mut sum, mut n) = (0f64, 0f64, 0);
    for (k, (name, writes)) in cases.iter().enumerate() {
        let mut theirs = sid::Sid::new(sid::Model::Mos6581, 985248.0);
        let mut ours = Sid::new();
        // The chip starts at its volume, so that no step is left in the recording.
        for s in 0..985248 / 2 {
            if s == 0 {
                theirs.write(0x18, 15);
                ours.write(0x18, 15);
            }
            ours.tick();
        }
        let mut quiet = vec![0f32; 24000];
        theirs.render_mono(&mut quiet, sid::PLAY_GAIN);
        for &(r, v) in writes {
            theirs.write(r, v);
            ours.write(r, v);
        }
        let len = 48000;
        let mut a = vec![0f32; len];
        theirs.render_mono(&mut a, sid::PLAY_GAIN);
        let a: Vec<f64> = a.iter().map(|&x| f64::from(x) * 32767.0).collect();
        let mut b = vec![];
        let (mut now, mut acc, mut count) = (0u64, 0i64, 0);
        while b.len() < len {
            ours.tick();
            now += 1;
            acc += ours.out;
            count += 1;
            if now * 48000 / 985248 > b.len() as u64 {
                b.push(acc as f64 / count as f64);
                (acc, count) = (0, 0);
            }
        }
        for (which, x) in [("theirs", &a), ("ours", &b)] {
            let raw: Vec<u8> = x.iter().flat_map(|&v| (v as i16).to_le_bytes()).collect();
            std::fs::write(format!("{folder}/{k:02}-{which}.raw"), raw).unwrap();
        }
        let (pa, pb) = (octaves(&a[8000..40768]), octaves(&b[8000..40768]));
        let loudest = pa.iter().cloned().fold(0f64, f64::max);
        let mut line = String::new();
        for (x, y) in pa.iter().zip(&pb) {
            if *x < loudest / 300.0 {
                line += "     .";
                continue;
            }
            let db = 10.0 * (y / x).log10();
            line += &format!("{db:6.1}");
            worst = worst.max(db.abs());
            sum += db.abs();
            n += 1;
        }
        println!("{k:2} {name:24}{line}");
    }
    println!("octaves from 60 Hz: {:.2} dB apart on average, {worst:.1} at most", sum / f64::from(n));
}
/// The power in each octave from 60 Hz
fn octaves(x: &[f64]) -> Vec<f64> {
    let n = x.len();
    let mut re: Vec<f64> = (0..n).map(|i| x[i] * (0.5 - 0.5 * (std::f64::consts::TAU * i as f64 / n as f64).cos())).collect();
    let mut im = vec![0.0; n];
    let mut j = 0;
    for i in 1..n {
        let mut bit = n >> 1;
        while j & bit != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j |= bit;
        if i < j {
            re.swap(i, j);
        }
    }
    let mut size = 2;
    while size <= n {
        for start in (0..n).step_by(size) {
            for k in 0..size / 2 {
                let (s, c) = (-std::f64::consts::TAU * k as f64 / size as f64).sin_cos();
                let (p, q) = (start + k, start + k + size / 2);
                let (tr, ti) = (re[q] * c - im[q] * s, re[q] * s + im[q] * c);
                (re[q], im[q]) = (re[p] - tr, im[p] - ti);
                (re[p], im[p]) = (re[p] + tr, im[p] + ti);
            }
        }
        size *= 2;
    }
    let mut out = vec![0.0; 8];
    for i in 1..n / 2 {
        let hz = i as f64 * 48000.0 / n as f64;
        let o = (hz / 60.0).log2();
        if (0.0..8.0).contains(&o) {
            out[o as usize] += re[i] * re[i] + im[i] * im[i];
        }
    }
    out
}
