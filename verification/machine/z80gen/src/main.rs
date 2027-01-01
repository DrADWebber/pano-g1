// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
// Random Z80 programs with interrupts, and what the emulator's CPU does on its bus.
//
// Arguments: programs, operations in each. A line has the seed of the memory and then each operation in hexadecimal:
// 33 INT, 32 NMI, 31 the first of an instruction, 30:28 kind, 27:24 T-states, 23:8 address, 7:0 value.
// Kinds: 0 fetch, 1 read, 2 write, 3 in, 4 out, 5 work, 6 interrupt.
use emu_core::cpu::z80::{Bus, Z80};

fn next(s: &mut u32) -> u32 {
    *s ^= *s << 13;
    *s ^= *s >> 17;
    *s ^= *s << 5;
    *s
}

/// What random bytes have too rarely. verification/machine/cpu_z80_main.cpp has the same list.
const PIECES: [&[u8]; 10] = [
    &[0xFB],
    &[0xED, 0x56],
    &[0xED, 0x5E],
    &[0xED, 0x46],
    &[0xFB, 0x76],
    &[0xED, 0x57],
    &[0xED, 0x5F],
    &[0xED, 0x45],
    &[0xFB, 0xED, 0x4D],
    &[0xED, 0xB0],
];

fn memory(seed: u32) -> Vec<u8> {
    let mut s = seed;
    let mut m: Vec<u8> = (0..0x10000).map(|_| (next(&mut s) >> 8) as u8).collect();
    for _ in 0..6000 {
        let at = (next(&mut s) >> 8) as usize & 0xFFFF;
        for (i, &b) in PIECES[(next(&mut s) >> 8) as usize % PIECES.len()].iter().enumerate() {
            m[(at + i) & 0xFFFF] = b;
        }
    }
    m
}

struct Machine {
    m: Vec<u8>,
    s: u32,
    int: bool,
    nmi: bool,
    first: bool,
    out: Vec<u64>,
}
impl Machine {
    fn note(&mut self, kind: u64, t: u64, addr: u16, value: u8) {
        let lines = (self.int as u64) << 33 | (self.nmi as u64) << 32 | (self.first as u64) << 31;
        self.out.push(lines | kind << 28 | t << 24 | (addr as u64) << 8 | value as u64);
        self.first = false;
    }
    fn random(&mut self) -> u8 {
        (next(&mut self.s) >> 8) as u8
    }
}
impl Bus for Machine {
    fn fetch(&mut self, a: u16, _: u16) -> u8 {
        let v = self.m[a as usize];
        self.note(0, 4, a, v);
        v
    }
    fn read(&mut self, a: u16) -> u8 {
        let v = self.m[a as usize];
        self.note(1, 3, a, v);
        v
    }
    fn write(&mut self, a: u16, v: u8) {
        self.m[a as usize] = v;
        self.note(2, 3, a, v);
    }
    fn input(&mut self, a: u16) -> u8 {
        let v = self.random();
        self.note(3, 4, a, v);
        v
    }
    fn output(&mut self, a: u16, v: u8) {
        self.note(4, 4, a, v);
    }
    fn internal(&mut self, a: u16, t: u8) {
        self.note(5, t as u64, a, 0);
    }
    fn int(&mut self) -> bool {
        self.int
    }
    fn nmi(&mut self) -> bool {
        self.nmi
    }
    fn int_ack(&mut self, a: u16, _: u16) -> u8 {
        let v = self.random();
        self.note(6, 7, a, v);
        v
    }
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let (programs, count): (u32, usize) = (a[1].parse().unwrap(), a[2].parse().unwrap());
    let first: u32 = a.get(3).map_or(0, |v| v.parse().unwrap());
    let mut kinds = [0; 7];
    for i in first..first + programs {
        let seed = (i + 1).wrapping_mul(2654435761) >> 8 | 1;
        let mut b = Machine { m: memory(seed), s: seed ^ 0x5A5A5A, int: false, nmi: false, first: false, out: vec![] };
        let mut cpu = Z80::new();
        cpu.wz = 0;
        while b.out.len() < count {
            // The interrupt line stays for a while, and also NMI.
            let r = next(&mut b.s) >> 8;
            if r & 7 == 0 {
                b.int = !b.int;
            }
            if (r >> 3) & if b.nmi { 3 } else { 63 } == 0 {
                b.nmi = !b.nmi;
            }
            b.first = true;
            cpu.step(&mut b);
        }
        for v in &b.out {
            kinds[(v >> 28 & 7) as usize] += 1;
        }
        println!("{seed:x} {}", b.out.iter().map(|v| format!("{v:x}")).collect::<Vec<_>>().join(" "));
    }
    eprintln!("operations of each kind: {kinds:?}");
}
