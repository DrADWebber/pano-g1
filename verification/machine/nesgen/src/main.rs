// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
// Random NES programs, and what the emulator's CPU, picture unit, sound unit and cartridges do with them. The bus
// between them is here, one cycle at a time.
//
// Arguments: seed, instructions, output file. The cartridge's board is number seed % 14; see rtl/machine/nes_cart.sv.
// File: 2 MB of memory as the hardware has it, but only the parts below; cart16; then records with a leading letter:
//   P at32 len32 bytes        a part of the memory, before the start
//   S                         the start
//   I pc16 now32 a x y s p lines sound16      after an instruction. lines: IRQ, NMI. sound: a sum of all sound so far
//   F 256x240 bytes           the picture: a colour, and 64 more if it is darker
//   N n32                     the next n instructions have no records
//   K pad1 pad2               what the players hold down from now on
//   E RAM tables patterns cartridge     the RAMs at the end: 2, 4, 8 and 8 KB
use emu_core::cpu::mos6502::{Bus, Mos6502, flag};
use emu_core::format::ines::{Ines, Mirroring};
use emu_core::machine::nes::{apu::Apu, cart::Cart, ppu, ppu::Ppu, uses_decimal};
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

struct Machine {
    now: u32,
    ram: [u8; 0x800],
    ppu: Ppu,
    apu: Apu,
    cart: Box<Cart>,
    pads: [u8; 2],
    shift: [u8; 2],
    strobe: bool,
    bus: u8,
    page: Option<u8>,
    level: u32,
    sum: u16,
    screen: Vec<u8>,
    picture: Vec<u8>,
}
impl Machine {
    fn new() -> Self {
        let mut ppu = Ppu::new(false);
        ppu.set_frame_skip(false);
        Machine {
            now: 0,
            ram: [0; 0x800],
            ppu,
            apu: Apu::new(false),
            cart: Box::new(Cart::new()),
            pads: [0; 2],
            shift: [0; 2],
            strobe: false,
            bus: 0,
            page: None,
            level: 0,
            sum: 0,
            screen: vec![0; ppu::WIDTH * ppu::HEIGHT],
            picture: vec![],
        }
    }
    /// One cycle of everything but the CPU
    fn tick(&mut self) {
        self.now += 1;
        let frame = self.ppu.frame;
        // One pixel at a time: run() can show a hit of sprite 0 up to 7 pixels late, when it is on the first of 8.
        for _ in 0..3 {
            self.ppu.tick(&mut self.cart, &mut self.screen);
        }
        if self.ppu.frame != frame {
            self.picture = self.screen.chunks(ppu::WIDTH).flat_map(|r| r[ppu::LEFT..ppu::LEFT + 256].to_vec()).collect();
        }
        self.level = self.apu.tick();
        self.sum = self.sum.wrapping_mul(31).wrapping_add(self.level as u16);
    }
    fn pad(&mut self, i: usize) -> u8 {
        if self.strobe {
            return self.pads[i] & 1;
        }
        let bit = self.shift[i] & 1;
        self.shift[i] = self.shift[i] >> 1 | 0x80;
        bit
    }
    fn get(&mut self, a: u16) -> u8 {
        let v = match a {
            0..=0x1FFF => self.ram[a as usize & 0x7FF],
            0x2000..=0x3FFF => self.ppu.read(a, &mut self.cart),
            0x4015 => self.apu.read_status() | self.bus & 0x20,
            0x4016 => self.bus & 0xE0 | self.pad(0),
            0x4017 => self.bus & 0xE0 | self.pad(1),
            0x4000..=0x5FFF => self.bus,
            _ => self.cart.cpu_read(a).unwrap_or(self.bus),
        };
        self.bus = v;
        v
    }
}
impl Bus for Machine {
    fn read(&mut self, a: u16) -> u8 {
        if let Some(page) = self.page.take() {
            self.tick();
            if self.now & 1 != 0 {
                self.tick();
            }
            for i in 0..=255 {
                self.tick();
                let v = self.get(u16::from_le_bytes([i, page]));
                self.tick();
                self.ppu.dma_write(v);
            }
        }
        if self.apu.dmc_wants_byte() {
            for _ in 0..4 {
                self.tick();
            }
            let v = self.cart.cpu_read(self.apu.dmc.addr).unwrap_or(self.bus);
            self.apu.dmc_fill(v);
        }
        self.tick();
        self.get(a)
    }
    fn write(&mut self, a: u16, v: u8) {
        self.tick();
        self.bus = v;
        match a {
            0..=0x1FFF => self.ram[a as usize & 0x7FF] = v,
            0x2000..=0x3FFF => self.ppu.write(a, v, &mut self.cart),
            0x4014 => self.page = Some(v),
            0x4016 => {
                self.strobe = v & 1 != 0;
                if self.strobe {
                    self.shift = self.pads;
                }
            }
            0x4000..=0x4017 => self.apu.write(a, v),
            0x4018..=0x5FFF => {}
            _ => self.cart.cpu_write(a, v, self.now.into()),
        }
    }
    fn irq(&mut self) -> bool {
        self.apu.irq() || self.cart.irq_line(self.now.into())
    }
    fn nmi(&mut self) -> bool {
        self.ppu.nmi()
    }
}

struct Recorder {
    f: std::io::BufWriter<std::fs::File>,
    skipped: u32,
    frame: u32,
    frames: u32,
    pictures: std::collections::HashSet<Vec<u8>>,
    every: u32,
    irqs: u32,
}
impl Recorder {
    fn part(&mut self, at: u32, bytes: &[u8]) {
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
    fn start(&mut self, m: &mut Machine, image: &Ines) -> Mos6502 {
        self.f.write_all(&setting(image).to_le_bytes()).unwrap();
        self.part(0x800, &m.ram);
        self.part(0x2000, &m.cart.ciram);
        self.part(0x4000, &m.cart.chr_ram);
        self.part(0x6000, &m.cart.prg_ram);
        self.part(0x100000, image.prg);
        self.part(0x180000, image.chr);
        self.keys(m);
        self.f.write_all(b"S").unwrap();
        let mut cpu = Mos6502::new();
        cpu.reset(m);
        cpu.s = 0xFD;       // as the real one after its first reset
        self.frame = m.ppu.frame;
        cpu
    }
    fn keys(&mut self, m: &Machine) {
        self.flush();
        self.f.write_all(b"K").unwrap();
        self.f.write_all(&m.pads).unwrap();
    }
    /// One instruction and its record. False if the CPU has stopped for good.
    fn step(&mut self, m: &mut Machine, cpu: &mut Mos6502) -> bool {
        // The NES has no decimal arithmetic.
        let op = match cpu.pc {
            0..=0x1FFF => m.ram[cpu.pc as usize & 0x7FF],
            0x2000..=0x5FFF => 0,
            a => m.cart.cpu_read(a).unwrap_or(0),
        };
        let binary = cpu.p & flag::D != 0 && !cpu.interrupt_pending() && uses_decimal(op);
        if binary {
            cpu.p &= !flag::D;
        }
        cpu.step(m);
        if binary {
            cpu.p |= flag::D;
        }
        if cpu.jammed {
            return false;
        }
        let new = m.ppu.frame != self.frame;
        self.frame = m.ppu.frame;
        self.irqs += m.irq() as u32;
        if !new && self.skipped + 1 < self.every {
            self.skipped += 1;
            return true;
        }
        self.flush();
        if new {
            self.frames += 1;
            self.f.write_all(b"F").unwrap();
            self.f.write_all(&m.picture).unwrap();
            self.pictures.insert(m.picture.clone());
        }
        self.f.write_all(b"I").unwrap();
        self.f.write_all(&cpu.pc.to_le_bytes()).unwrap();
        self.f.write_all(&m.now.to_le_bytes()).unwrap();
        self.f.write_all(&[cpu.a, cpu.x, cpu.y, cpu.s, cpu.p, m.irq() as u8 | (m.nmi() as u8) << 1]).unwrap();
        self.f.write_all(&m.sum.to_le_bytes()).unwrap();
        true
    }
    fn end(&mut self, m: &Machine) {
        self.flush();
        self.f.write_all(b"E").unwrap();
        self.f.write_all(&m.ram).unwrap();
        self.f.write_all(&m.cart.ciram).unwrap();
        self.f.write_all(&m.cart.chr_ram).unwrap();
        self.f.write_all(&m.cart.prg_ram).unwrap();
    }
}
fn recorder(name: &str, every: u32) -> Recorder {
    let f = std::io::BufWriter::new(std::fs::File::create(name).unwrap());
    Recorder { f, skipped: 0, frame: 0, frames: 0, pictures: Default::default(), every, irqs: 0 }
}

/// iNES numbers of the boards, in the hardware's order. 34 is two boards; the second one has pattern ROM.
const BOARDS: [u16; 14] = [0, 1, 2, 3, 4, 7, 9, 10, 11, 34, 34, 66, 71, 69];

/// What the hardware needs to know about a cartridge
fn setting(image: &Ines) -> u16 {
    let mut board = BOARDS.iter().position(|&b| b == image.mapper).unwrap() as u16;
    if board == 9 && !image.chr.is_empty() {
        board = 10;
    }
    let tables = match image.mirroring {
        Mirroring::Horizontal => 0,
        Mirroring::Vertical => 1,
        _ => 2,
    };
    let (prg, chr) = (image.prg.len() / 0x2000, image.chr.len() / 0x400);
    assert!(prg.is_power_of_two() && (chr == 0 || chr.is_power_of_two()));
    let chr_log = if chr == 0 { 3 } else { chr.ilog2() };
    board | tables << 4 | (image.chr.is_empty() as u16) << 6 | (prg.ilog2() as u16) << 7 | (chr_log as u16) << 10
}

/// Banks with different contents that still compress well: the same bytes, moved
fn banks(r: &mut Rng, count: usize, size: usize, sparse: bool) -> Vec<u8> {
    let base: Vec<u8> = (0..size).map(|_| r.byte() & if sparse { r.byte() } else { 0xFF }).collect();
    (0..count).flat_map(|b| (0..size).map(|i| base[(i + b * 77) % size]).collect::<Vec<u8>>()).collect()
}

struct Code {
    at: usize,
    m: Vec<u8>,
    res: u8,
}
impl Code {
    fn put(&mut self, b: &[u8]) {
        self.m[self.at..self.at + b.len()].copy_from_slice(b);
        self.at += b.len();
    }
    fn sta(&mut self, a: u16, v: u8) {
        self.put(&[0xA9, v, 0x8D, a as u8, (a >> 8) as u8]);
    }
    fn get(&mut self, a: u16) {
        self.put(&[0xAD, a as u8, (a >> 8) as u8, 0x8D, self.res, 0x05]);
        self.res = self.res.wrapping_add(1);
    }
    fn wait(&mut self, n: u8) {
        self.put(&[0xA2, n, 0xCA, 0xD0, 0xFD]);
    }
}
fn video(c: &mut Code, r: &mut Rng) {
    let mirror = r.of(&[0x2000, 0x2000, 0x3FF8]);
    match r.below(16) {
        0 | 1 => c.sta(mirror, r.byte()),
        2 | 3 => {
            let v = if r.below(4) > 0 { r.byte() | 0x18 } else { r.byte() };
            c.sta(mirror + 1, v)
        }
        4 | 5 => c.get(mirror + 2),
        6 => {
            // A few sprites, one after the other
            c.sta(mirror + 3, r.byte());
            for _ in 0..4 {
                c.sta(mirror + 4, r.byte())
            }
            c.get(mirror + 4)
        }
        7 | 8 => {
            c.sta(mirror + 5, r.byte());
            c.sta(mirror + 5, r.byte());
        }
        9..=11 => {
            // Some bytes to or from anywhere, and mostly the scroll again
            let any = r.byte();
            let high = r.of(&[0x3F, 0x3F, 0x20, 0x24, 0x28, 0x2C, any]);
            c.sta(mirror + 6, high);
            c.sta(mirror + 6, r.byte());
            for _ in 0..r.below(5) {
                if r.below(3) == 0 { c.get(mirror + 7) } else { c.sta(mirror + 7, r.byte()) }
            }
            if r.below(4) > 0 {
                c.get(0x2002);
                c.sta(0x2006, r.byte() & 0x2F);
                c.sta(0x2006, r.byte());
            }
        }
        12 | 13 => {
            // The RAM page has sprites in it, but any other page is possible.
            let page = if r.below(5) > 0 { 0x06 } else { r.byte() };
            c.sta(0x4014, page)
        }
        _ => {
            let k = r.below(8) as u16;
            c.get(0x2000 + k)
        }
    }
}
fn sound(c: &mut Code, r: &mut Rng) {
    match r.below(8) {
        0..=3 => {
            let k = r.below(20) as u16;
            let v = if k & 3 == 3 && r.below(2) == 0 { r.byte() & 0xF8 } else { r.byte() };
            c.sta(0x4000 + k, v)
        }
        4 => c.sta(0x4015, r.byte() | r.byte()),
        5 => c.get(0x4015),
        6 => {
            // Short samples at a high rate
            c.sta(0x4010, r.byte() | 0x0C);
            c.sta(0x4013, r.byte() & 3);
            c.sta(0x4015, 0x1F)
        }
        _ => c.sta(0x4017, r.byte()),
    }
}
fn board(c: &mut Code, r: &mut Rng, kind: u32) {
    match kind {
        1 => {
            // MMC1: five writes, sometimes a reset, or two writes in a row
            if r.below(6) == 0 {
                c.sta(0x8000, 0x80 | r.byte())
            }
            let a = 0x8000 | (r.below(4) << 13) as u16;
            let v = r.byte();
            for i in 0..5 {
                c.sta(a, v >> i)
            }
            if r.below(3) == 0 {
                // INC writes 0x40, which is in every bank, and 0x41. Only the first one counts, so four bits follow.
                c.sta(0x8000, 0x80);
                c.put(&[0xEE, 0xFA, 0xFF]);
                let v = r.byte();
                for i in 0..4 {
                    c.sta(a, v >> i & 1)
                }
            }
        }
        4 => match r.below(8) {
            0..=2 => {
                c.sta(0x8000, r.byte());
                c.sta(0x8001, r.byte());
            }
            3 => c.sta(0xA000, r.byte()),
            4 | 5 => {
                c.sta(0xC000, r.byte() & 31);
                c.sta(0xC001, 0);
                c.sta(0xE001, 0);
            }
            _ => c.sta(0x8000 | r.byte() as u16 | (r.byte() as u16 & 0x7F) << 8, r.byte()),
        },
        10 => c.sta(0x7FFD + r.below(3) as u16, r.byte()),
        13 => match r.below(8) {
            0 => c.put(&[0x20, 0x00, 0x04]),              // the ROM at 0x6000 for a moment
            1 | 2 => {
                for (k, v) in [(0xE, r.byte()), (0xF, r.byte() & 1), (0xD, 0x81 & (r.byte() | r.byte()))] {
                    c.sta(0x8000, k);
                    c.sta(0xA000, v)
                }
            }
            _ => {
                let k = r.of(&[0, 1, 2, 3, 4, 5, 6, 7, 9, 10, 11, 12]);
                c.sta(0x8000, k);
                c.sta(0xA000, r.byte())
            }
        },
        _ => c.sta(0x8000 | (r.byte() as u16 & 0x7F) << 8 | r.byte() as u16, r.byte()),
    }
    for _ in 0..r.below(3) {
        c.get(0x8000 | (r.byte() as u16 & 0x7F) << 8 | r.byte() as u16);
    }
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

    let kind = seed % 14;
    let prg_size = match kind {
        0 | 3 => r.of(&[2, 4]),
        1 => r.of(&[8, 64]),
        10 => 8,
        _ => r.of(&[8, 16]),
    };
    let chr_size = match kind {
        2 | 5 | 9 | 12 => 0,
        0 => r.of(&[0, 8]),
        1 | 4 | 13 => r.of(&[0, 32, 128]),
        _ => 32,
    };
    let mut prg = banks(&mut r, prg_size, 0x2000, false);
    for bank in prg.chunks_mut(0x2000) {
        bank[0x1FFA..].copy_from_slice(&[0x40, 0x04, 0x80, 0x60, 0x50, 0x04]);
        if kind == 13 {
            // At the start, the FME-7 has ROM at 0x6000, so the program there is not visible yet.
            bank[0x1FFC..].copy_from_slice(&[0xE0, 0xFF, 0x50, 0x04]);
            bank[0x1FE0..0x1FED].copy_from_slice(&[0xA9, 8, 0x8D, 0, 0x80, 0xA9, 0xC0, 0x8D, 0, 0xA0, 0x4C, 0x80, 0x60]);
        }
    }
    let chr = banks(&mut r, chr_size, 0x400, true);
    let number = BOARDS[kind as usize] as u8;
    let mut file = b"NES\x1A".to_vec();
    let four = if r.below(8) == 0 { 8 } else { 0 };
    file.extend([prg_size as u8 / 2, chr_size as u8 / 8, number << 4 | four | r.byte() & 1, number & 0xF0]);
    file.resize(16, 0);
    file.extend(prg);
    file.extend(chr);
    let image = Ines::parse(file.leak()).unwrap();
    let mut m = Machine::new();
    m.cart.load(&image).unwrap();
    m.cart.chr_ram.copy_from_slice(&banks(&mut r, 8, 0x400, true));
    m.cart.ciram.copy_from_slice(&banks(&mut r, 4, 0x400, false));

    let mut c = Code { at: 0x80, m: vec![0; 0x2000], res: 0 };
    // In the console's RAM: the NMI counts. An IRQ notes what the sound unit says and is acknowledged.
    m.ram[0x440..0x443].copy_from_slice(&[0xE6, 0x15, 0x40]);
    let mut irq = vec![0x48, 0xE6, 0x10, 0xAD, 0x15, 0x40, 0x85, 0x11, 0x8D, 0x15, 0x40];
    match kind {
        4 => irq.extend([0x8D, 0, 0xE0, 0x8D, 1, 0xE0]),
        13 => irq.extend([0xA9, 0xD, 0x8D, 0, 0x80, 0xA9, 0x81, 0x8D, 0, 0xA0]),
        _ => {}
    }
    irq.extend([0x68, 0x40]);
    m.ram[0x450..0x450 + irq.len()].copy_from_slice(&irq);
    // For the FME-7: something else at 0x6000, and back
    let other = [
        0x08, 0x78, 0xA9, 8, 0x8D, 0, 0x80, 0xAD, 0, 0x05, 0x8D, 0, 0xA0, 0xAD, 0x23, 0x7E, 0x8D, 0x24, 0x7E, 0x85, 0x12,
        0xA9, 0xC0, 0x8D, 0, 0xA0, 0x28, 0x60,
    ];
    m.ram[0x400..0x400 + other.len()].copy_from_slice(&other);
    for i in 0..0x100 {
        m.ram[0x600 + i] = r.byte();        // sprites
    }
    c.put(&[0x78, 0xD8, 0xA2, 0xFF, 0x9A]);
    c.sta(0x2000, 0x90);
    c.sta(0x2001, 0x1E);
    c.sta(0x4015, 0x1F);
    for (k, v) in [(0, 0xBF), (2, 0x80), (3, 0x08), (8, 0xFF), (0xA, 0x90), (0xB, 0x08), (0xC, 0x3A), (0xE, 0x04), (0xF, 0x08)] {
        c.sta(0x4000 + k, v)
    }
    let top = c.at + 0x6000;
    while c.at < 0x1D00 {
        match r.below(24) {
            0..=8 => video(&mut c, &mut r),
            9..=12 => board(&mut c, &mut r, kind),
            13..=15 => sound(&mut c, &mut r),
            16 => {
                // Controllers
                c.sta(0x4016, 1);
                if r.below(3) == 0 {
                    c.get(0x4016)
                }
                c.sta(0x4016, r.byte() & 1);
                for _ in 0..r.below(12) {
                    c.get(0x4016 + r.below(2) as u16)
                }
            }
            17 => {
                // Arithmetic with the flag for decimals
                c.put(&[0xF8, 0xA9, r.byte(), 0x69, r.byte(), 0xE9, r.byte(), 0x85, 0x13, 0x08, 0x68, 0x85, 0x14]);
                if r.below(2) == 0 {
                    c.put(&[0xD8])
                }
            }
            18 => {
                // To the cartridge's RAM and back, and a place where nothing is
                let at = 0x7E00 | r.byte() as u16;
                c.sta(at, r.byte());
                c.get(at);
                c.get(0x4020 + r.byte() as u16);
            }
            19..=21 => c.wait(r.byte()),
            _ => c.put(&[if r.below(5) > 0 { 0x58 } else { 0x78 }]),
        }
    }
    c.put(&[0x4C, top as u8, (top >> 8) as u8]);
    m.cart.prg_ram.copy_from_slice(&c.m);
    m.pads = [r.byte(), r.byte()];

    // EVERY=1 records each instruction, to find the first one that goes wrong.
    let every = std::env::var("EVERY").map_or(6, |n| n.parse().unwrap());
    let mut rec = recorder(&a[3], every);
    let mut cpu = rec.start(&mut m, &image);
    for i in 0..count {
        if i % 5000 == 4999 {
            m.pads = [r.byte(), r.byte()];
            rec.keys(&m);
        }
        if !rec.step(&mut m, &mut cpu) {
            break;
        }
    }
    rec.end(&m);
    println!(
        "seed {seed}: board {kind}, {} frames, {} different, {} cycles, {} with an IRQ, pc {:04x}",
        rec.frames, rec.pictures.len(), m.now, rec.irqs, cpu.pc
    );
}

/// A cartridge with random use of the controller. Only to look at: it does not belong to us.
fn game(a: &[String]) {
    let file = std::fs::read(&a[2]).unwrap().leak();
    let image = Ines::parse(file).unwrap();
    let mut m = Machine::new();
    m.cart.load(&image).unwrap();
    let mut r = Rng(12345);
    let mut rec = recorder(&a[4], 200);
    let mut cpu = rec.start(&mut m, &image);
    let frames: u32 = a[3].parse::<u32>().unwrap() * 60;
    let mut keys = 0;
    while rec.frames < frames {
        if !rec.step(&mut m, &mut cpu) {
            break;
        }
        if rec.frames / 10 != keys {
            keys = rec.frames / 10;
            // Start now and then at first, and later mostly the other buttons
            let v = r.byte() & r.byte();
            m.pads = [if keys % 12 == 0 { 8 } else if rec.frames < 600 { 0 } else { v & 0xF3 }, 0];
            rec.keys(&m);
        }
    }
    rec.end(&m);
    if let Some(name) = a.get(5) {
        let mut f = std::fs::File::create(name).unwrap();
        write!(f, "P6\n256 240\n255\n").unwrap();
        for &p in &m.picture {
            let c = ppu::PALETTE[p as usize];
            f.write_all(&[(c >> 16) as u8, (c >> 8) as u8, c as u8]).unwrap();
        }
    }
    println!("{}: board {}, {} frames, {} different, pc {:04x}", a[2], image.mapper, rec.frames, rec.pictures.len(), cpu.pc);
}
