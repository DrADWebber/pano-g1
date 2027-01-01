// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
// Random programs for the Master System, Game Gear and SG-1000, and what the emulator's CPU, picture unit, sound unit
// and cartridges do with them. The bus between them is here, one operation of the CPU at a time.
//
// Arguments: seed, instructions, output file. The model is number seed % 4; see rtl/machine/sms_core.sv.
// File: cart16; then records with a leading letter:
//   P at32 len32 bytes        a part of the memory, before the start
//   S                         the start
//   I pc16 now32 af16 bc16 de16 hl16 ix16 iy16 sp16 irq sound16       after an instruction. sound: a sum of all so far
//   F 320x240 bytes           the picture, as numbers of the emulator's palette
//   N n32                     the next n instructions have no records
//   K pad1 pad2               what the players hold down from now on
//   E RAM video cartridge     the RAMs at the end: 8, 16 and 32 KB
use emu_core::AudioOut;
use emu_core::cpu::z80::{Bus, Z80};
use emu_core::machine::sms::psg::{Psg, Variant};
use emu_core::machine::sms::vdp::{Kind, LINE_CYCLES, Vdp};
use emu_core::machine::sms::{Console, Mapper, Model};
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

const MODELS: [Model; 4] = [Model::MasterSystem, Model::MasterSystemPal, Model::GameGear, Model::Sg1000];
const W: usize = 320;

struct Sum(u16);
impl AudioOut for Sum {
    fn push(&mut self, l: i16, r: i16) {
        self.0 = self.0.wrapping_mul(31).wrapping_add(l as u16).wrapping_add((r as u16).wrapping_mul(7));
    }
}

/// The memory and its banks are in `con`, and everything else is here.
struct Machine {
    now: u32,
    model: Model,
    con: Box<Console>,
    vdp: Vdp,
    psg: Psg,
    sum: Sum,
    line: u16,
    line_t: u32,
    psg_t: u32,
    control: u8,
    pads: [u8; 2],
    screen: Vec<u8>,
    picture: Option<Vec<u8>>,
}
impl Machine {
    fn new(model: Model, rom: Vec<u8>) -> (Self, Z80, Mapper) {
        let mut con = Box::new(Console::new(model));
        let mapper = con.load_cart(rom.leak()).unwrap();
        let cpu = std::mem::replace(&mut con.cpu, Z80::new());
        let kind = [Kind::Sms, Kind::Sms, Kind::GameGear, Kind::Tms9918][number(model)];
        let mut vdp = Vdp::new(kind, model.pal());
        vdp.regs = con.hw.vdp.regs;
        let variant = if model == Model::Sg1000 { Variant::Ti } else { Variant::Sega };
        // With this clock, there is a sample for each tick of the sound unit.
        let psg = Psg::new(variant, 16 * emu_core::AUDIO_RATE);
        let m = Machine {
            now: 0, model, con, vdp, psg, sum: Sum(0), line: 0, line_t: 0, psg_t: 0, control: 0xFF, pads: [0; 2],
            screen: vec![0; W * 240], picture: None,
        };
        (m, cpu, mapper)
    }
    fn tick(&mut self, t: u32) {
        self.now += t;
        self.psg_t += t;
        while self.psg_t >= 16 {
            self.psg_t -= 16;
            self.psg.run(16, &mut self.sum);
        }
        self.line_t += t;
        if self.line_t >= LINE_CYCLES {
            self.line_t -= LINE_CYCLES;
            self.line = (self.line + 1) % self.model.lines();
            self.start_line();
        }
    }
    fn start_line(&mut self) {
        let (line, last) = (self.line, if self.model.pal() { 240 } else { 232 });
        if line == last {
            self.picture = Some(self.screen.clone());
        }
        if line == 0 {
            self.vdp.start_frame();
        }
        let h = self.vdp.active_height();
        let mut dots = [0; 256];
        if line < h {
            self.vdp.render_line(line, &mut dots);
        } else {
            dots.fill(self.vdp.backdrop());
        }
        if self.model == Model::GameGear {
            if (24..168).contains(&line) {
                let s = line as usize - 24;
                for row in (3 * s).div_ceil(2)..(3 * (s + 1)).div_ceil(2) {
                    for i in 0..240 {
                        self.screen[(12 + row) * W + 40 + i] = dots[48 + i / 3 * 2 + (i % 3 == 2) as usize];
                    }
                }
            }
        } else {
            let row = line as i32 + (240 - h as i32) / 2 - if line >= last { self.model.lines() as i32 } else { 0 };
            if (0..240).contains(&row) {
                let out = &mut self.screen[row as usize * W..][..W];
                out.fill(self.vdp.backdrop());
                out[32..288].copy_from_slice(&dots);
            }
        }
        self.vdp.line_event(line);
    }
}
impl Bus for Machine {
    fn fetch(&mut self, a: u16, _: u16) -> u8 {
        self.tick(4);
        self.con.peek(a)
    }
    fn read(&mut self, a: u16) -> u8 {
        self.tick(3);
        self.con.peek(a)
    }
    fn write(&mut self, a: u16, v: u8) {
        self.tick(3);
        self.con.poke(a, v)
    }
    fn input(&mut self, port: u16) -> u8 {
        self.tick(4);
        let gg = self.model == Model::GameGear;
        let p = port as u8;
        if gg && p < 7 {
            return match p {
                0 => 0x40 | if self.pads[0] & 0x40 != 0 { 0 } else { 0x80 },
                1 => 0x7F,
                3 | 5 => 0,
                _ => 0xFF,
            };
        }
        let c = self.control;
        match p & 0xC1 {
            0x40 => self.vdp.v_counter(self.line),
            0x41 => self.vdp.h_counter(self.line_t),
            0x80 => self.vdp.read_data(),
            0x81 => self.vdp.read_status(),
            0xC0 => !(self.pads[0] & 63 | if gg { 0 } else { self.pads[1] << 6 }),
            0xC1 if gg => 0xFF,
            0xC1 => {
                !(self.pads[1] >> 2) & 15 | if self.pads[0] & 0x80 != 0 { 0 } else { 0x10 } | 0x20
                    | if c & 0x22 != 0 { 0x40 } else { 0 } | if c & 0x88 != 0 { 0x80 } else { 0 }
            }
            _ => 0xFF,
        }
    }
    fn output(&mut self, port: u16, v: u8) {
        self.tick(4);
        let p = port as u8;
        if self.model == Model::GameGear && p == 6 {
            self.psg.stereo = v;
            return;
        }
        match p & 0xC1 {
            0x01 => self.control = v,
            0x40 | 0x41 => self.psg.write(v),
            0x80 => self.vdp.write_data(v),
            0x81 => self.vdp.write_control(v),
            _ => {}
        }
    }
    fn internal(&mut self, _: u16, t: u8) {
        self.tick(t.into())
    }
    fn int(&mut self) -> bool {
        self.vdp.irq()
    }
    fn nmi(&mut self) -> bool {
        self.model != Model::GameGear && self.pads[0] & 0x40 != 0
    }
}

fn number(model: Model) -> usize {
    MODELS.iter().position(|&m| m == model).unwrap()
}

/// What the hardware needs to know about a cartridge
fn setting(model: Model, mapper: Mapper, rom: &[u8]) -> u16 {
    let kind = match mapper {
        Mapper::Sega => 0,
        Mapper::Codemasters => 1,
        _ => 2,
    };
    let ram = kind == 2 && rom.len() <= 0x8000;
    let banks = rom.len().div_ceil(0x4000).next_power_of_two();
    (number(model) | kind << 2 | (ram as usize) << 4 | (banks - 1) << 5) as u16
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
    fn start(&mut self, m: &mut Machine, setting: u16, rom: &[u8]) {
        self.f.write_all(&setting.to_le_bytes()).unwrap();
        let ram: Vec<u8> = (0xC000..0xE000).map(|a| m.con.peek(a)).collect();
        self.part(0x2000, &ram);
        self.part(0x4000, &m.vdp.vram);
        // Nothing is after the end of the cartridge.
        let mut rom = rom.to_vec();
        rom.resize(rom.len().max(0xC000).next_power_of_two(), 0xFF);
        self.part(0x100000, &rom);
        self.keys(m);
        self.f.write_all(b"S").unwrap();
        m.start_line();
    }
    fn keys(&mut self, m: &Machine) {
        self.flush();
        self.f.write_all(b"K").unwrap();
        self.f.write_all(&m.pads).unwrap();
    }
    /// One instruction and its record
    fn step(&mut self, m: &mut Machine, cpu: &mut Z80) {
        cpu.step(m);
        self.irqs += m.vdp.irq() as u32;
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
        self.f.write_all(&[m.vdp.irq() as u8]).unwrap();
        self.f.write_all(&m.sum.0.to_le_bytes()).unwrap();
    }
    fn end(&mut self, m: &mut Machine, setting: u16) {
        self.flush();
        self.f.write_all(b"E").unwrap();
        let ram: Vec<u8> = (0xC000..0xE000).map(|a| m.con.peek(a)).collect();
        self.f.write_all(&ram).unwrap();
        self.f.write_all(&m.vdp.vram).unwrap();
        let mut cart = vec![0; 0x8000];
        if setting & 12 == 0 {
            for half in 0..2 {
                m.con.poke(0xFFFC, 8 | (half as u8) << 2);
                for i in 0..0x4000 {
                    cart[half * 0x4000 + i] = m.con.peek(0x8000 + i as u16);
                }
            }
        } else if setting & 16 != 0 {
            for (i, byte) in cart[..0x2000].iter_mut().enumerate() {
                *byte = m.con.peek(0x8000 + i as u16);
            }
        }
        self.f.write_all(&cart).unwrap();
    }
}
fn recorder(name: &str, every: u32) -> Recorder {
    let f = std::io::BufWriter::new(std::fs::File::create(name).unwrap());
    Recorder { f, skipped: 0, frames: 0, pictures: Default::default(), every, irqs: 0 }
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
    fn out(&mut self, p: u8, v: u8) {
        self.put(&[0x3E, v, 0xD3, p]);
    }
    /// A to the next place in the first page of the RAM
    fn keep(&mut self) {
        self.put(&[0x32, self.res, 0xC0]);
        self.res = self.res.wrapping_add(1);
    }
    fn input(&mut self, p: u8) {
        self.put(&[0xDB, p]);
        self.keep();
    }
    fn store(&mut self, a: u16, v: u8) {
        self.put(&[0x3E, v, 0x32, a as u8, (a >> 8) as u8]);
    }
    fn load(&mut self, a: u16) {
        self.put(&[0x3A, a as u8, (a >> 8) as u8]);
        self.keep();
    }
    fn control(&mut self, lo: u8, hi: u8) {
        self.out(0xBF, lo);
        self.out(0xBF, hi);
    }
}

fn video(c: &mut Code, r: &mut Rng, model: Model) {
    let sg = model == Model::Sg1000;
    match r.below(20) {
        0..=2 => {
            // Mostly mode 4, and also the taller pictures
            let v = if sg {
                r.of(&[0, 2, 2])
            } else {
                r.byte() & 0x79 | r.of(&[4, 4, 4, 6, 6, 0, 2])
            };
            c.control(v, 0x80)
        }
        3 | 4 => {
            let v = if r.below(8) > 0 { r.byte() | 0x40 } else { r.byte() };
            c.control(v & if r.below(4) > 0 { 0xE3 } else { 0xFF }, 0x81)
        }
        5 | 6 => c.control(r.byte(), 0x88),
        7 => c.control(r.byte(), 0x89),
        8 => c.control(r.byte() & r.byte() & 31, 0x8A),
        9 | 10 => {
            let k = r.of(&[2, 3, 4, 5, 6, 7]);
            c.control(r.byte(), 0x80 | k)
        }
        11 => c.control(r.byte(), 0x80 | r.byte()),
        12..=14 => {
            // To the memory, with the CPU's block instructions
            c.control(r.byte(), 0x40 | r.byte() & 0x3F);
            let n = 1 + r.below(70) as u8;
            c.put(&[0x21, r.byte(), r.of(&[0x00, 0x40, 0x80, 0xC1]), 0x06, n, 0x0E, 0xBE]);
            c.put(&[0xED, r.of(&[0xB3, 0xB3, 0xBB])]);
        }
        15 | 16 => {
            // Colours
            c.control(r.byte() & 0x3F, 0xC0);
            for _ in 0..1 + r.below(6) {
                c.out(0xBE, r.byte())
            }
        }
        17 => {
            // Reading, and one write in between
            c.control(r.byte(), r.byte() & 0x3F);
            for _ in 0..1 + r.below(4) {
                c.input(0xBE)
            }
            c.out(0xBE, r.byte());
            c.input(0xBE);
        }
        18 => {
            c.input(r.of(&[0x7E, 0x7F, 0x7E, 0x7F, 0xBF, 0x40, 0x41]));
        }
        _ => {
            // Half an address, then something else
            c.out(0xBF, r.byte());
            c.input(r.of(&[0xBF, 0xBE]));
        }
    }
}

fn sound(c: &mut Code, r: &mut Rng) {
    match r.below(6) {
        0 | 1 => {
            // A tone, sometimes a very high one
            c.out(0x7F, 0x80 | r.byte() & 0x6F);
            c.out(0x7F, r.byte() & r.of(&[0x3F, 7, 0]));
        }
        2 => c.out(0x7F, 0x90 | r.byte() & 0x67),
        3 => c.out(0x7E, 0xE0 | r.byte() & 15),
        4 => c.out(0x7F, r.byte()),
        _ => c.out(0x06, r.byte()),
    }
}

fn banks(c: &mut Code, r: &mut Rng, setting: u16) {
    match setting >> 2 & 3 {
        0 => match r.below(6) {
            0 => {
                // The RAM of the cartridge, for a moment or longer
                c.store(0xFFFC, r.byte() | 8);
                let a = 0x8000 | r.next() as u16 & 0x3FFF;
                c.store(a, r.byte());
                c.load(a);
            }
            1 => c.store(0xFFFC, r.byte()),
            _ => c.store(0xFFFD + r.below(3) as u16, r.byte()),
        },
        1 => {
            let a = r.of(&[0x0000, 0x4000, 0x8000, 0x4000, 0x8000, 0x8001, 0x2000]);
            c.store(a, r.byte())
        }
        _ => {
            let a = r.next() as u16 & 0xBFFF;
            c.store(a, r.byte());
            c.load(a);
        }
    }
    for _ in 0..r.below(3) {
        let low = r.of(&[0xBFFF, 0x07FF]);
        c.load(r.next() as u16 & low);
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

    // The cartridge: banks with different contents that still compress well, all with the same start
    let model = MODELS[seed as usize % 4];
    let size = match model {
        Model::Sg1000 => r.of(&[2, 3, 3, 8]),
        _ => r.of(&[1, 2, 4, 8, 16]),
    };
    let base: Vec<u8> = (0..0x4000).map(|_| r.byte()).collect();
    let mut rom: Vec<u8> = (0..size).flat_map(|b| (0..0x4000).map(|i| base[(i + b * 77) % 0x4000]).collect::<Vec<u8>>()).collect();
    for bank in rom.chunks_mut(0x4000) {
        bank[..6].copy_from_slice(&[0xF3, 0x31, 0xF0, 0xDF, 0x18, 0x0A]);     // DI, LD SP,0xDFF0, JR 0x10
        bank[0x10..0x15].copy_from_slice(&[0xED, 0x56, 0xC3, 0x00, 0xC1]);      // IM 1, JP 0xC100
        // An interrupt keeps the status. Pause counts.
        bank[0x38..0x46].copy_from_slice(&[0xF5, 0xDB, 0xBF, 0x32, 0xFF, 0xC0, 0x3A, 0xFE, 0xC0, 0x3C, 0x32, 0xFE, 0xC0, 0xF1]);
        bank[0x46..0x49].copy_from_slice(&[0xFB, 0xED, 0x4D]);
        bank[0x66..0x72].copy_from_slice(&[0xF5, 0x3A, 0xFD, 0xC0, 0x3C, 0x32, 0xFD, 0xC0, 0xF1, 0xED, 0x45, 0x00]);
    }
    if model != Model::Sg1000 && size > 2 && r.below(3) == 0 {
        // The sum that says that it comes from Codemasters
        rom[0x7FE6..0x7FEA].copy_from_slice(&[0x34, 0x12, 0xCC, 0xED]);
    }
    let (mut m, mut cpu, mapper) = Machine::new(model, rom.clone());
    let set = setting(model, mapper, &rom);

    // The picture unit's memory: sparse patterns, and many sprites
    for i in 0..0x4000 {
        m.vdp.vram[i] = r.byte() & if i & 0x800 != 0 { 0xFF } else { r.byte() };
    }

    let mut c = Code { at: 0x100, m: vec![0; 0x2000], res: 0 };
    for v in &mut c.m[..0x100] {
        *v = r.byte();
    }
    for v in &mut c.m[0x1E00..0x1F00] {
        *v = r.byte();
    }
    if model != Model::Sg1000 {
        c.control(0, 0xC0);
        for _ in 0..if model == Model::GameGear { 64 } else { 32 } {
            c.out(0xBE, r.byte())
        }
    }
    c.control(0xE0 | r.byte() & 0x1B, 0x81);
    for v in [0x8A, 0x03, 0x90, 0xAC, 0x01, 0xB1, 0xC5, 0x02, 0xD2, 0xE4, 0xF3] {
        c.out(0x7F, v);
    }
    let top = c.at as u16 + 0xC000;
    while c.at < 0x1D00 {
        match r.below(24) {
            0..=9 => video(&mut c, &mut r, model),
            10..=12 => banks(&mut c, &mut r, set),
            13..=15 => sound(&mut c, &mut r),
            16 | 17 => {
                // The controllers
                c.out(0x3F, r.byte());
                c.input(r.of(&[0xDC, 0xDD, 0xC0, 0xC1]));
                c.input(r.below(8) as u8);
            }
            18..=20 => c.put(&[0x06, r.byte(), 0x10, 0xFE]),
            21 => c.put(&[0x21, r.byte(), 0xC0, 0x34, 0xDD, 0x21, r.byte(), 0xDE, 0xDD, 0x35, r.byte() & 0x7F]),
            _ => c.put(&[if r.below(5) > 0 { 0xFB } else { 0xF3 }]),
        }
    }
    c.put(&[0xC3, top as u8, (top >> 8) as u8]);
    for (i, &v) in c.m.iter().enumerate() {
        if i < 0x1FFC {
            m.con.poke(0xC000 + i as u16, v);
        }
    }
    m.pads = [r.byte() & 0xBF, r.byte() & 0x3F];

    // EVERY=1 records each instruction, to find the first one that goes wrong.
    let every = std::env::var("EVERY").map_or(6, |n| n.parse().unwrap());
    let mut rec = recorder(&a[3], every);
    rec.start(&mut m, set, &rom);
    for i in 0..count {
        if i % 3000 == 2999 {
            m.pads = [r.byte(), r.byte() & 0x3F];
            rec.keys(&m);
        }
        rec.step(&mut m, &mut cpu);
    }
    rec.end(&mut m, set);
    println!(
        "seed {seed}: {model:?}, {mapper:?}, {size} banks, {} frames, {} different, {} T, {} with an IRQ, pc {:04x}",
        rec.frames, rec.pictures.len(), m.now, rec.irqs, cpu.pc
    );
}

/// A cartridge with random use of the controller. Only to look at: it does not belong to us.
fn game(a: &[String]) {
    let mut rom = std::fs::read(&a[2]).unwrap();
    if rom.len() % 0x4000 == 512 {
        rom.drain(..512);
    }
    let model = match a[2].rsplit('.').next().unwrap() {
        "gg" => Model::GameGear,
        "sg" => Model::Sg1000,
        _ => Model::MasterSystem,
    };
    let (mut m, mut cpu, mapper) = Machine::new(model, rom.clone());
    let set = setting(model, mapper, &rom);
    let mut r = Rng(12345);
    let mut rec = recorder(&a[4], 200);
    rec.start(&mut m, set, &rom);
    let frames: u32 = a[3].parse::<u32>().unwrap() * 60;
    let mut keys = 0;
    while rec.frames < frames {
        rec.step(&mut m, &mut cpu);
        if rec.frames / 10 != keys {
            keys = rec.frames / 10;
            // The first button now and then at first, and later anything but pause and reset
            let v = r.byte() & r.byte();
            m.pads = [if keys % 12 == 0 { 0x10 } else if rec.frames < 600 { 0 } else { v & 0x3F }, 0];
            rec.keys(&m);
        }
    }
    let screen = m.screen.clone();
    rec.end(&mut m, set);
    if let Some(name) = a.get(5) {
        // Three bits of red, green and blue are enough to see what it is.
        let mut f = std::fs::File::create(name).unwrap();
        write!(f, "P6\n320 240\n255\n").unwrap();
        for &p in &screen {
            let c = match model {
                Model::GameGear => [p / 36 * 51, p / 6 % 6 * 51, p % 6 * 51],
                _ if p < 64 => [(p & 3) * 85, (p >> 2 & 3) * 85, (p >> 4) * 85],
                _ => {
                    let c = emu_core::machine::sms::vdp::TMS_COLOURS[p as usize & 15];
                    [(c >> 16) as u8, (c >> 8) as u8, c as u8]
                }
            };
            f.write_all(&c).unwrap();
        }
    }
    println!("{}: {mapper:?}, {} frames, {} different, pc {:04x}", a[2], rec.frames, rec.pictures.len(), cpu.pc);
}
