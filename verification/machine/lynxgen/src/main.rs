// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
// Random Atari Lynx programs, and what the emulator does with them. Arguments: seed, instructions, output file.
// File: RAM, ROM, 4 bytes that the cartridge's 2 x 128 KB come from, joystick, switches; then records with a leading letter:
//   I pc16 now32 a x y s p status     after each instruction
//   F 160x102 bytes                   the picture so far, at the end of a frame
//   A l16 r16                         a sound sample
//   N n32                             the next n instructions have no records
//   J joystick switches               what the player holds down from now on
//   E RAM                             the end
use emu_core::{machine::lynx::Lynx, AudioOut, Machine};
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
    fn range(&mut self, a: i32, b: i32) -> i32 {
        a + self.below((b - a) as u32) as i32
    }
}
struct Samples(Vec<(i16, i16)>);
impl AudioOut for Samples {
    fn push(&mut self, l: i16, r: i16) {
        self.0.push((l, r))
    }
}
struct Code {
    at: usize,
    ram: Vec<u8>,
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
        self.put(&[
            0xAD,
            a as u8,
            (a >> 8) as u8,
            0x8D,
            self.res as u8,
            (self.res >> 8) as u8,
        ]);
        self.res = 0x5000 | (self.res + 1) & 0xFFF;
    }
    fn w16(&mut self, a: u16, v: u16) {
        self.sta(a, v as u8);
        self.sta(a + 1, (v >> 8) as u8);
    }
}
fn w(ram: &mut [u8], at: usize, v: i32) {
    ram[at] = v as u8;
    ram[at + 1] = (v >> 8) as u8;
}
fn timer(c: &mut Code, r: &mut Rng) {
    let i = r.below(12) as u16;
    let (base, off) = if i < 8 {
        (0xFD00 + 4 * i, 0)
    } else {
        (0xFD20 + 8 * (i - 8), 4)
    };
    match r.below(8) {
        0 => {
            let v = r.byte();
            c.sta(base + off, v)
        }
        1 => {
            let v = r.byte();
            c.sta(base + off + 2, v)
        }
        2 => {
            let v = r.byte() | 8;
            c.sta(base + off + 3, v)
        }
        3 | 4 => {
            let k = r.below(4) as u16;
            c.get(base + off + k)
        }
        _ => {
            // Mostly useful settings; fast ones with interrupts would leave no time for the program.
            let mut v = r.byte() | if r.below(4) > 0 { 0x58 } else { 0 };
            if v & 7 < 4 && r.below(3) > 0 {
                v |= 4
            }
            if i == 0 {
                v = (v & 0x80) | 0x18
            }
            if i == 2 {
                v = (v & 0x80) | 0x1F
            }
            c.sta(base + off, r.byte() | 0x10);
            if i == 0 {
                let b = 0x20 + r.byte() % 0x80;
                c.sta(base, b)
            }
            if i == 2 {
                let b = 0x68;
                c.sta(base, b)
            }
            c.sta(base + off + 1, v);
        }
    }
    if i >= 8 {
        let k = r.below(4) as u16;
        let v = r.byte();
        c.sta(base + k, v);
        let k = r.below(8) as u16;
        c.get(base + k);
    }
}
fn sprites(c: &mut Code, r: &mut Rng, scb: &mut usize) {
    let first = *scb;
    let n = r.range(1, 5);
    for k in 0..n {
        let at = *scb;
        *scb += 0x20;
        let c0 = r.byte();
        let mut c1 = r.byte() & !0x04;
        if r.below(12) == 0 {
            c1 |= 4
        }
        c.ram[at] = c0;
        c.ram[at + 1] = c1;
        c.ram[at + 2] = r.byte() & if r.below(3) > 0 { 0xDF } else { 0xFF };
        let next = if k == n - 1 {
            (r.byte() as i32) & 0xFF
        } else {
            *scb as i32
        };
        w(&mut c.ram, at + 3, next);
        let data = 0x8000 + r.below(0x1800) as i32;
        w(&mut c.ram, at + 5, data);
        let far = r.below(6) == 0;
        let v = if far {
            r.range(-400, 400)
        } else {
            r.range(-20, 180)
        };
        w(&mut c.ram, at + 7, v);
        let v = if far {
            r.range(-300, 300)
        } else {
            r.range(-20, 120)
        };
        w(&mut c.ram, at + 9, v);
        let mut p = at + 11;
        let d = (c1 >> 4) & 3;
        if d >= 1 {
            let v = r.range(0x40, 0x300);
            w(&mut c.ram, p, v);
            let v = r.range(0x40, 0x300);
            w(&mut c.ram, p + 2, v);
            p += 4
        }
        if d >= 2 {
            let v = r.range(-40, 40);
            w(&mut c.ram, p, v);
            p += 2
        }
        if d >= 3 {
            let v = r.range(-300, 300);
            w(&mut c.ram, p, v);
            p += 2
        }
        for j in 0..8 {
            let b = r.byte();
            c.ram[p + j] = b
        }
    }
    c.w16(0xFC10, first as u16);
    if r.below(2) == 0 {
        let v = 0xA000 + r.below(0x2000) as u16;
        c.w16(0xFC08, v)
    }
    if r.below(2) == 0 {
        let v = 0xA000 + r.below(0x2000) as u16;
        c.w16(0xFC0A, v)
    }
    if r.below(3) == 0 {
        let v = r.range(-30, 60) as u16;
        c.w16(0xFC04, v);
        let v = r.range(-30, 60) as u16;
        c.w16(0xFC06, v)
    }
    if r.below(3) == 0 {
        let v = r.byte();
        c.sta(0xFC28, v);
        let v = r.byte();
        c.sta(0xFC2A, v)
    }
    if r.below(9) == 0 {
        c.sta(0xFC29, 1)
    }
    if r.below(4) == 0 {
        let v = r.byte() & 31;
        c.w16(0xFC24, v as u16)
    }
    c.w16(0xFC18, 0x100);
    c.w16(0xFC1A, 0x100);
    let v = r.byte() & 0x7C;
    c.sta(0xFC92, v);
    c.sta(0xFC90, if r.below(9) > 0 { 1 } else { 0 });
    let v = if r.below(3) == 0 { 5 } else { 1 };
    c.sta(0xFC91, v);
    c.sta(0xFD91, 0);
    for _ in 0..3 {
        let k = r.below(0x30) as u16;
        c.get(0xFC00 + k)
    }
}
fn math(c: &mut Code, r: &mut Rng) {
    if r.below(3) == 0 {
        let v = r.byte() & 0xDE;
        c.sta(0xFC92, v)
    }
    let odd = |r: &mut Rng| match r.below(6) {
        0 => 0,
        1 => 0x80,
        2 => 0xFF,
        _ => r.byte(),
    };
    if r.below(2) == 0 {
        for a in [0x52, 0x53, 0x54, 0x55] {
            let v = odd(r);
            c.sta(0xFC00 + a, v)
        }
        if r.below(4) == 0 {
            let v = odd(r);
            c.sta(0xFC54, v);
            let v = odd(r);
            c.sta(0xFC55, v)
        }
    } else {
        for a in [0x56, 0x57, 0x60, 0x61, 0x62, 0x63] {
            let v = odd(r);
            if a != 0x57 || r.below(2) == 0 {
                c.sta(0xFC00 + a, v)
            }
        }
    }
    for a in [
        0x52, 0x53, 0x54, 0x55, 0x60, 0x61, 0x62, 0x63, 0x6C, 0x6D, 0x6E, 0x6F, 0x92, 0x56,
    ] {
        if r.below(2) == 0 {
            c.get(0xFC00 + a)
        }
    }
    if r.below(3) == 0 {
        let a = 0x6C + r.below(4) as u16;
        let v = odd(r);
        c.sta(0xFC00 + a, v)
    }
}
/// A whole game, with random keys. Only some instructions have a record, or the file would be too large.
fn game(a: &[String]) {
    let image: &'static [u8] = Box::leak(std::fs::read(&a[2]).unwrap().into_boxed_slice());
    let rom: [u8; 512] = std::fs::read(&a[3]).unwrap().try_into().unwrap();
    let end = (a[4].parse::<f64>().unwrap() * 16e6) as u64;
    let mut m = Box::new(Lynx::new());
    m.set_accurate(true);
    // Without this, the emulator does the boot itself: only to look at, not for the hardware.
    if std::env::var("OWN_BOOT").is_err() {
        m.load_boot_rom(&rom);
    }
    m.load_cart(image).ok().unwrap();
    let mut f = std::io::BufWriter::new(std::fs::File::create(&a[5]).unwrap());
    f.write_all(&m.hw.ram).unwrap();
    f.write_all(&rom).unwrap();
    // No seed, so the cartridge follows: address bits of the pages, and both banks at their full size
    let lnx = emu_core::format::lnx::Lnx::parse(image).unwrap();
    let bits = |size: u16| if size == 0 { 0 } else { size.trailing_zeros() as u8 };
    f.write_all(&[0, 0, 0, 0, bits(lnx.page_size[0]) | bits(lnx.page_size[1]) << 4]).unwrap();
    for bank in 0..2 {
        let mut data = lnx.bank(bank).to_vec();
        data.resize(0x80000, 0xFF);
        f.write_all(&data).unwrap();
    }
    f.write_all(&[0, 0]).unwrap();
    let mut r = Rng(0x1234567);
    let mut screen = vec![0u8; 320 * 240];
    let mut audio = Samples(vec![]);
    let (mut skipped, mut frames, mut count, mut next_keys) = (0u32, 0, 0u64, 24_000_000);
    let mut pictures = std::collections::HashSet::new();
    while m.hw.mikey.now < end {
        if m.hw.mikey.now >= next_keys {
            // Mostly a button or nothing for a third of a second, so that menus are passed
            next_keys += 5_000_000;
            m.hw.suzy.joystick = [0x01, 0x02, 0, 0x01, 0x10, 0x20, 0x40, 0x80, 0x41, 0x81, 0x08, 0][r.below(12) as usize];
            if skipped > 0 {
                f.write_all(b"N").unwrap();
                f.write_all(&skipped.to_le_bytes()).unwrap();
                skipped = 0;
            }
            f.write_all(&[b'J', m.hw.suzy.joystick, 0]).unwrap();
        }
        m.hw.mikey.frame_done = false;
        m.run_ticks(1, &mut screen, &mut audio);
        count += 1;
        if !m.hw.mikey.frame_done && skipped < 1000 {
            skipped += 1;
            continue;
        }
        f.write_all(b"N").unwrap();
        f.write_all(&skipped.to_le_bytes()).unwrap();
        skipped = 0;
        for (l, r) in audio.0.drain(..) {
            f.write_all(b"A").unwrap();
            f.write_all(&l.to_le_bytes()).unwrap();
            f.write_all(&r.to_le_bytes()).unwrap();
        }
        if m.hw.mikey.frame_done {
            frames += 1;
            let mut picture = vec![];
            for y in 0..102 {
                for x in 0..160 {
                    picture.push(screen[(18 + 2 * y) * 320 + 2 * x]);
                }
            }
            f.write_all(b"F").unwrap();
            f.write_all(&picture).unwrap();
            pictures.insert(picture);
        }
        let u = &m.cpu;
        f.write_all(b"I").unwrap();
        f.write_all(&u.pc.to_le_bytes()).unwrap();
        f.write_all(&(m.hw.mikey.now as u32).to_le_bytes()).unwrap();
        f.write_all(&[u.a, u.x, u.y, u.s, u.p, m.hw.mikey.status]).unwrap();
    }
    if skipped > 0 {
        f.write_all(b"N").unwrap();
        f.write_all(&skipped.to_le_bytes()).unwrap();
    }
    f.write_all(b"E").unwrap();
    f.write_all(&m.hw.ram).unwrap();
    println!("{}: {count} instructions, {frames} frames, {} different, pc {:04x}", a[2], pictures.len(), m.cpu.pc);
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
    let mut c = Code {
        at: 0x200,
        ram: vec![0; 0x10000],
        res: 0x5000,
    };
    // Sprite data: mostly short lines, so that a sprite has all four quadrants
    let mut at = 0x8000;
    while at < 0x9F00 {
        let n = match r.below(12) {
            0 => 0,
            1 | 2 => 1,
            _ => 2 + r.below(14) as usize,
        };
        c.ram[at] = n as u8;
        for k in 1..n.max(1) {
            c.ram[at + k] = r.byte()
        }
        at += n.max(1);
    }
    for i in 0xA000..0xC000 {
        c.ram[i] = r.byte()
    }
    c.put(&[0x78, 0xD8, 0xA2, 0xFF, 0x9A]);
    c.sta(0xFFF9, 0x08);
    for i in 0..32 {
        let v = r.byte();
        c.sta(0xFDA0 + i, v)
    }
    let flip = if r.below(3) == 0 { 0x0B } else { 0x09 };
    c.sta(0xFD92, flip);
    c.w16(0xFD94, 0xA000 + r.below(0x2000) as u16);
    c.sta(0xFD00, 0x9E);
    c.sta(0xFD08, 0x68);
    c.sta(0xFD01, 0x18);
    c.sta(0xFD09, 0x1F);
    c.sta(0xFD8A, 0x1B);
    let top = c.at;
    let mut scb = 0x6000;
    while c.at < 0x4C00 {
        match r.below(20) {
            0..=5 => timer(&mut c, &mut r),
            6..=8 => {
                if scb < 0x7F00 {
                    sprites(&mut c, &mut r, &mut scb)
                }
            }
            9..=11 => math(&mut c, &mut r),
            12 => {
                let v = r.byte();
                c.sta(0xFD40 + r.below(5) as u16, v);
                let v = r.byte();
                if r.below(2) == 0 {
                    c.sta(0xFD50, v)
                }
            }
            13 => {
                for _ in 0..r.below(9) {
                    let v = (r.byte() & 2) | 0x18;
                    c.sta(0xFD8B, v);
                    c.sta(0xFD87, 1);
                    if r.below(8) > 0 {
                        c.sta(0xFD87, 0)
                    }
                }
                for _ in 0..r.below(9) {
                    let b = r.below(5) == 0;
                    if r.below(9) == 0 {
                        c.sta(0xFCB2, 0)
                    }
                    c.get(if b { 0xFCB3 } else { 0xFCB2 })
                }
            }
            14 => {
                let v = [0x08, 0x09, 0x0A, 0x0C, 0x0F][r.below(5) as usize];
                c.sta(0xFFF9, v);
                for _ in 0..4 {
                    let x = 0xFC00 + r.below(0x400) as u16;
                    if x & 0xFF != 0x83 {
                        c.get(x)
                    }
                }
                c.sta(0xFFF9, 0x08)
            }
            15 => {
                let x = r.byte();
                c.put(&[0xA2, x, 0xCA, 0xD0, 0xFD]);
            }
            16 => {
                c.put(&[if r.below(3) > 0 { 0x58 } else { 0x78 }]);
            }
            17 => {
                for x in [0x80, 0x8A, 0x8B, 0x8C, 0x92, 0x88, 0x44, 0x50] {
                    if r.below(2) == 0 {
                        c.get(0xFD00 + x)
                    }
                }
                let v = r.byte();
                c.sta(0xFD80, v)
            }
            18 => {
                let k = r.below(32) as u16;
                let v = r.byte();
                c.sta(0xFDA0 + k, v);
                let k = r.below(32) as u16;
                c.get(0xFDA0 + k);
                if r.below(3) == 0 {
                    let v = 0xA000 + r.below(0x2000) as u16;
                    c.w16(0xFD94, v)
                }
            }
            _ => {
                for x in [0xFCB0, 0xFCB1, 0xFC88, 0xFC92] {
                    c.get(x)
                }
                let v = r.byte() & 0x3F;
                if r.below(4) == 0 {
                    c.sta(0xFD8A, v | 0x0A)
                }
            }
        }
    }
    c.put(&[0x4C, top as u8, (top >> 8) as u8]);
    // Interrupts: acknowledge and count
    let h = 0x100 + 0x00usize;
    let _ = h;
    let handler = [0x48u8, 0xAD, 0x80, 0xFD, 0x8D, 0x80, 0xFD, 0xE6, 0x10, 0x68, 0x40];
    c.ram[0x4F00..0x4F00 + handler.len()].copy_from_slice(&handler);
    c.ram[0xFFFE] = 0x00;
    c.ram[0xFFFF] = 0x4F;
    let mut rom = [0u8; 512];
    for b in rom.iter_mut() {
        *b = r.byte()
    }
    rom[0x1FC] = 0;
    rom[0x1FD] = 2;
    let mut lnx = vec![0u8; 64];
    lnx[..4].copy_from_slice(b"LYNX");
    lnx[5] = 2;
    lnx[7] = 2;
    lnx[8] = 1;
    let start = r.next();
    let mut x = start;
    let cart: Vec<u8> = (0..0x40000)
        .map(|_| {
            x = x.wrapping_mul(1664525).wrapping_add(1013904223);
            (x >> 24) as u8
        })
        .collect();
    lnx.extend(&cart);
    let mut m = Box::new(Lynx::new());
    m.set_accurate(true);
    m.load_boot_rom(&rom);
    m.load_cart(Box::leak(lnx.into_boxed_slice())).ok().unwrap();
    m.hw.ram.copy_from_slice(&c.ram);
    m.hw.suzy.joystick = r.byte();
    m.hw.suzy.switches = r.byte() & 1;
    let mut f = std::io::BufWriter::new(std::fs::File::create(&a[3]).unwrap());
    f.write_all(&c.ram).unwrap();
    f.write_all(&rom).unwrap();
    f.write_all(&start.to_le_bytes()).unwrap();
    f.write_all(&[m.hw.suzy.joystick, m.hw.suzy.switches]).unwrap();
    let mut screen = vec![0u8; 320 * 240];
    let mut audio = Samples(vec![]);
    let mut frames = 0;
    for _ in 0..count {
        m.hw.mikey.frame_done = false;
        m.run_ticks(1, &mut screen, &mut audio);
        for (l, r) in audio.0.drain(..) {
            f.write_all(b"A").unwrap();
            f.write_all(&l.to_le_bytes()).unwrap();
            f.write_all(&r.to_le_bytes()).unwrap();
        }
        if m.hw.mikey.frame_done {
            frames += 1;
            f.write_all(b"F").unwrap();
            for y in 0..102 {
                for x in 0..160 {
                    f.write_all(&[screen[(18 + 2 * y) * 320 + 2 * x]]).unwrap()
                }
            }
        }
        let u = &m.cpu;
        f.write_all(b"I").unwrap();
        f.write_all(&u.pc.to_le_bytes()).unwrap();
        f.write_all(&(m.hw.mikey.now as u32).to_le_bytes()).unwrap();
        f.write_all(&[u.a, u.x, u.y, u.s, u.p, m.hw.mikey.status])
            .unwrap();
    }
    f.write_all(b"E").unwrap();
    f.write_all(&m.hw.ram).unwrap();
    println!(
        "seed {seed}: {} frames, {} sprites, {} lines, {:.1} ms",
        frames,
        m.hw.suzy.sprites_drawn,
        m.hw.mikey.lines_drawn,
        m.hw.mikey.now as f64 / 16000.0
    );
}
