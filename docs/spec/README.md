# Specification

What we are building on the Pano Logic G1, and how it behaves. Tests are written from this document, not
from the RTL. If the two disagree, one of them has a bug.

1. [Introduction](#introduction)
2. [Requirements](#requirements)
3. [Functional description](#functional-description)
4. [Implementation](#implementation)
5. [Integration](#integration)
6. [Programming](#programming)
7. [Timing and corner cases](#timing-and-corner-cases)
8. [Open issues](#open-issues)

## Introduction

A RISC-V CPU with memory and peripherals on AMBA buses, running Zephyr as the base software layer,
with room for custom hardware.

| Part | State |
|---|---|
| CPU, block RAM, SDRAM with instruction and data caches, UART, timer, GPIO, SPI, watchdog, Ethernet MAC, copy engine | Built, tested in simulation |
| Network flash loader | Built, tested in simulation with the real `g1flash` |
| VGA output of a picture in the SDRAM, with a Zephyr driver | Built, tested in simulation |
| USB memory sticks, with Zephyr's host stack and our driver for the ISP1760 | Built, tested in simulation against our own model of the chip |
| Zephyr driver for the Ethernet MAC, with the copy engine | Working in simulation |
| Text terminal on the monitor, for Zephyr's console and log | Working in simulation |
| [Emulated machines](machines.md), the Atari Lynx, the Commodore 64, the NES, the Sega Master System and the ZX Spectrum | Their CPU only |
| Sound output through the codec, from the CPU or an emulated machine, with a Zephyr driver | Built, tested in simulation |
| USB keyboards and gamepads | Built, tested in simulation in the same way |
| Games from a memory stick, with a menu: [machines.md](machines.md#playing-games) | Built, tested in simulation |
| Recording | Later |
| Place and route in ISE | Fits and meets timing |
| Real hardware | Not done |

| Related document | Contents |
|---|---|
| [registers.md](registers.md) | Every register, generated from [pano_soc.rdl](pano_soc.rdl) |
| [hardware.md](hardware.md) | The board, its pins and its quirks |
| [cpu-selection.md](cpu-selection.md) | Why Hazard3 |
| [machines.md](machines.md) | Old computers and consoles as hardware, and how to play games on them |
| [plan.md](plan.md) | What is proposed and not built yet |
| [tools.md](tools.md) | Tool versions, ISE and loading a design |
| [Verification plan](../vplan/README.md) | How each requirement is checked |

| Term | Meaning |
|---|---|
| Image | A Zephyr program in the flash, with the loader's header |
| Identity | A small flash record with the unit's Ethernet address |
| Loader | Our program in the boot ROM. It answers on the network and starts Zephyr |
| Stock | Made by Pano Logic |
| TNP | The stock network protocol for reading and writing the flash |

## Requirements

Every requirement has a test in the [verification plan](../vplan/README.md#requirements). `make docs-check`
enforces that.

### System

| ID | Requirement |
|---|---|
| SYS-1 | The design shall fit the XC3S1600E and run from one 25 MHz clock, except the Ethernet pins and the USB hub clock. |
| SYS-2 | The buses shall be AHB-Lite for the CPU and memories, and APB4 for peripherals. |
| SYS-3 | The CPU shall be RV32IMC with Zicsr and Zifencei. |
| SYS-4 | An access to an address without a device shall return a bus error. |
| SYS-5 | Zephyr shall run and drive the UART, timer, GPIO, SPI flash and watchdog with its standard drivers. |
| SYS-6 | Every register shall match the [register map](registers.md), including its reset value and access type. |
| SYS-7 | Zephyr's network stack shall use the Ethernet MAC, and follow the cable's state. |

### Peripherals

| ID | Requirement |
|---|---|
| UART-1 | The UART shall work with 16550 drivers, with 16-byte FIFOs, 5 to 8 data bits, every parity mode, and 1 or 2 stop bits. |
| UART-2 | The baud rate error shall be at most 0.1% at 115200 and 0.5% at 921600. |
| UART-3 | The receiver shall accept a sender that is up to 3.5% fast or slow. |
| UART-4 | Parity, framing, break and overrun errors shall be reported with the byte that they belong to. |
| UART-5 | Interrupts shall follow the 16550 causes and priorities, including the receive timeout. |
| TMR-1 | The timer shall count every clock in 64 bits, and hold its interrupt high while `mtime >= mtimecmp`. |
| GPIO-1 | Software shall control the three LEDs and read the button. |
| SPI-1 | The SPI controller shall support all four clock modes and dividers from 2 to 4096. |
| SPI-2 | The SPI controller shall never lose a received byte. |
| WDT-1 | The watchdog shall reset the CPU subsystem 2^(WIDTH + 1) clocks after it was last fed. |
| WDT-2 | Software shall be able to tell a watchdog reset from power-on. |
| VGA-1 | The VGA output shall have standard 640x480 timing and be black outside the picture. |
| VGA-2 | The display shall show a picture of 640x480 bytes from the SDRAM, through a palette of 256 colours, without gaps while other hardware uses the memory. |
| VGA-3 | Software shall be able to change the picture between two frames, and learn when that has happened. |
| VGA-4 | Zephyr's console and log shall appear on the monitor as 80x30 characters, with the usual VT100 and ANSI sequences for the cursor, erasing, scrolling and 16 colours. |
| VGA-5 | A program that prints shall never wait for the monitor, and the network shall keep working while the text scrolls. |
| VGA-6 | The display shall enlarge smaller pictures 2 or 4 times, with black lines at the top and bottom, and show 12-bit colours without the palette. |
| SND-1 | The sound output shall play 48,828 samples of 2 x 16 bits a second from the CPU, without a gap while software keeps the buffer filled, and report when it ran empty. |
| SND-2 | It shall play the sound of the emulated machine at its right pitch, although the machine stops for the memory now and then. |
| SND-3 | No constant voltage shall reach the speaker. |
| SND-4 | Zephyr shall set up the codec, its volume and its power. |
| MEM-1 | The CPU shall run programs from, and keep data in, all 32 MB of the SDRAM. |
| MEM-2 | Every command and signal to the SDRAM shall meet its datasheet timing, without calibration. |
| MEM-3 | The SDRAM shall be refreshed often enough, whatever else is happening. |
| MEM-4 | Instructions and data that are in the caches shall be read without wait states. |
| MEM-5 | After `fence.i`, the CPU shall run what was last written to memory. |
| DMA-1 | The copy engine shall copy and fill rectangles in the SDRAM, at any byte address, size and stride, and change nothing else. |
| DMA-2 | It shall copy what the CPU wrote before it started. When it has finished, the CPU shall read the new data, whatever its cache held. |
| DMA-3 | It shall move frames from and to the Ethernet buffers, in any number of parts, and add up their 16-bit words. |
| DMA-4 | Zephyr shall send correct IPv4, ICMP, TCP and UDP checksums, and discard frames in which one is wrong. |
| MCH-1 | The CPU, chips, picture and sound of the emulated Atari Lynx, Commodore 64, NES, Sega Master System and ZX Spectrum shall do in each of its clocks what `fruitjam-emu` does, however busy the SDRAM is. The C64's sound filter follows a model of our own instead. |
| MCH-2 | Software shall be able to load, start, pause, inspect and stop the machine, and set what the player holds down. |
| MCH-3 | The machine shall run at the speed of the original, and report when the memory was too slow for that. |
| MCH-4 | The machine's picture shall never be shown half drawn. |
| MCH-5 | A user shall be able to start games from a memory stick with a keyboard or a gamepad, also from `.zip`, `.tar.gz` and `.gz` archives, and to go back to the menu and on with the game. |
| MCH-6 | No archive, however damaged, shall crash the program that reads it. |
| MCH-7 | A keyboard for the USA shall type on the C64 and the ZX Spectrum the signs that are on its keys. |
| USB-1 | Accesses to the ISP1760 shall meet its datasheet timing. |
| USB-2 | The CPU shall reach every register and all memory of the ISP1760, and get its interrupt, and shall not hang while the chip is in reset. |
| USB-3 | Zephyr shall find high-speed and full-speed devices at the sockets, through both hubs. |
| USB-4 | Zephyr shall read and write files on a memory stick with FAT, although packets and interrupts get lost. |
| USB-5 | A memory stick may be pulled out at any time, and another one shall work afterwards. |
| USB-6 | Software shall never format a memory stick by itself. |
| USB-7 | Zephyr shall report the keys that are held on USB keyboards, also low-speed ones, and forget them when a keyboard is pulled out. |
| USB-8 | It shall report the buttons of two gamepads: those that describe their reports, and those with the protocol of the Xbox 360. |
| USB-9 | No description or report of a gamepad shall crash it. |

### Ethernet MAC

| ID | Requirement |
|---|---|
| ETH-1 | The MAC shall work at 10 and 100 Mbit/s, full duplex, with receive and transmit clocks unrelated to the system clock. |
| ETH-2 | It shall deliver every undamaged frame of 60 to 1514 bytes (without check sequence) sent to its own address or to everyone, while a buffer is free. |
| ETH-3 | It shall discard and count damaged frames: wrong checksum, wrong size, or an error signal from the PHY. |
| ETH-4 | It shall count good frames lost because both buffers were full, and never overwrite an unread frame. |
| ETH-5 | It shall ignore frames for other addresses, unless PROMISC is 1. |
| ETH-6 | It shall send frames with a correct preamble and check sequence, pad short ones with zeros, and leave at least 96 bit times between frames. |

### Network flash loader

| ID | Requirement |
|---|---|
| LDR-1 | At every reset, the loader shall run before Zephyr and be reachable over the network. |
| LDR-2 | It shall speak TNP, so that `g1flash` can back up, write, resume and restore the flash. |
| LDR-3 | It shall start Zephyr only if the image's checksums are right. Without a valid image it shall stay reachable. |
| LDR-4 | It shall start Zephyr without a network cable, a DHCP server or a working PHY. |
| LDR-5 | It shall take over again if Zephyr hangs before taking control of the watchdog. |
| LDR-6 | Once the flash has been changed, it shall not start Zephyr again until the power is cut. |
| LDR-7 | It shall not change the flash unless the host has unlocked it. |
| LDR-8 | A repeated request shall get the same reply and not act twice. |
| LDR-9 | It shall get an address by DHCP, or choose a link-local one, and answer ARP and ping. |
| LDR-10 | No packet from the network shall crash it. |
| LDR-11 | It shall decide whether there is a link from the PHY's registers, whatever the PHY's address. |

## Functional description

```
pano_g1_top              pins, clocks, resets
├── vga_ctrl             640x480 timing
├── usb_host_if          bus bridge to the ISP1760, chip resets
├── eth_mii_if           MII pins and PHY reset
├── sdram_phy            SDRAM pins
└── user_ip
    ├── vga_test_pattern
    └── pano_soc         CPU subsystem
        ├── Hazard3      instruction and data AHB ports
        ├── ahb_demux    address decode, one per port
        ├── ahb_ram ×2   both ports of one block RAM
        ├── ahb_rom ×2   both ports of the boot ROM, which holds the loader
        ├── ahb_cache ×2 instruction and data caches for the SDRAM
        ├── apb_disp     display: reads the picture from the SDRAM
        ├── apb_machine  an emulated machine, if the image has one; see [machines.md](machines.md)
        ├── apb_audio    sound: samples to the codec
        ├── apb_dma      copy engine for the SDRAM and the Ethernet buffers
        ├── sdram_ctrl   SDRAM controller, shared by the caches, display, machine and copy engine
        └── ahb_to_apb   UART, timer, GPIO, SPI, watchdog, Ethernet MAC, copy engine, display, sound and machine registers
```

**CPU:** Hazard3 with counters. Machine mode only, without atomics, a debug module or memory protection. It
starts at the boot ROM.

<a id="cpu-limits"></a>**Limit of the CPU:** its branch predictor remembers one taken branch by its address. A program goes wrong if it
jumps into the middle of a 4-byte instruction whose second half is itself a branch that the predictor remembers.
Compilers never make such code, but someone who writes it on purpose can. riscv-formal found this. We leave the CPU's
source as it is. `BRANCH_PREDICTOR` = 0 in `pano_soc.sv` would avoid it, for some speed.

**SDRAM:** the memory runs at 25 MHz, in step with the CPU, and moves 64 bits per clock: 200 MB/s. It could run
faster, but at this speed read data stays valid for so long that it can be sampled at a fixed time. The
controller serves its ports in turn. Each port has a small interface of its own, `mem_req_t`, with bursts of 16 to
128 bytes.

**Instruction cache:** 8 KB, direct mapped, 32-byte lines. The wanted word comes first, and the CPU goes on while
the rest arrives. It does not notice writes, so changed code needs `fence.i`. Block RAM and ROM need no cache.

**Data cache:** the same block, also 8 KB. Every store goes to the SDRAM through a queue of four, and also changes
the cache if the word is there. So a `fence` only has to wait for the queue, and other hardware can read what
the CPU wrote. The copy engine names each line that it changes, and the cache drops it. For that it has a second
copy of its tags, so the CPU is not disturbed. A store alone never brings a line into the cache, so the loader's check of an image reads the real SDRAM.

**Copy engine:** moves up to 1 KB at a time through a buffer of its own: it reads a piece, shifts it to the
alignment of the destination, and writes it. Its bursts are only 32 bytes, so that the CPU never waits long for
the memory. It copies about four times as fast as the CPU, which meanwhile can do something else. The instruction
cache does not notice its writes, so copied code needs `fence.i`.

For Ethernet, it reads the receive buffers or writes the transmit buffer in place of one end, and adds up the
16-bit words. Software completes the checksums from that sum, since it knows where the headers are.

**Display:** reads one byte per pixel and looks its colour up in a palette. That takes 25 MB/s, an eighth of what the
memory can do. Its buffer holds six lines, so it needs no priority at the memory: even with another port that never
pauses, no pixel is late. After power-on, and whenever software has turned the display off, the monitor shows the
test picture instead.

**Sound:** the codec's master clock is 12.5 MHz, half of ours, and one sample takes 256 of its clocks. So everything stays
in one clock domain, and the clock generator chip is not needed. The price is an unusual rate of 48,828 samples a
second, 25 MHz / 512, which is 1.7% more than 48 kHz.

- A buffer of 512 samples, 10 ms, stands between the source and the codec. If it runs empty, the last sample stays.
- An emulated machine gives one sample for each 512 of our clocks in its *own* time, the average of 16 values. So its
  pitch is right even when it stops for the memory and then hurries. The buffer starts half full, to outlast the stops.
- A high-pass filter at 7.6 Hz removes constant values. Some machines make only positive ones, and the speaker is
  connected without a capacitor.
- Software drives the codec's two control lines itself, with Zephyr's library for that.

**USB:** the ISP1760 does the work of a host controller, with descriptors and data in its own 64 KB of memory. The CPU
reaches that through an address register and a data register. Each access of 32 bits becomes two of 16 on the chip's
bus and takes about 25 clocks, so at most 4 MB/s are possible. The address moves on by itself.

- The chip has one port, and it leads to a hub inside the chip. The USB2513 is connected to that, and the sockets to the
  USB2513. So each device is behind two hubs.
- The USB2513 connects itself only after a message over its control lines. Our driver sends it, with Zephyr's library.
- Zephyr supplies the host stack and the hubs' driver. The driver for the ISP1760 and the one for memory sticks are
  ours. The ISP1760 can lose an interrupt, so its driver also looks by itself every 10 ms while something is going on.
- The first memory stick is the disk `USB` for Zephyr's file systems. Zephyr formats a disk that it cannot mount unless
  told otherwise. We turn that off, and the build fails if somebody turns it on again.
- Keyboards send the simple reports for a PC's BIOS, with up to six keys and the modifiers. All keyboards count as one.
- Gamepads describe their reports themselves. Which number a button has is only a custom, so on some pads the four
  buttons will be in other places than expected. Pads for the Xbox One and later have another protocol, and do not work.

**UART:** 16550 with a fractional divisor. Without the fraction, 115200 baud would be about 3% off at this
clock. MSR reads as if the other end is always ready.

**SPI:** a general controller that Zephyr has a driver for. It is wired to the flash that also holds the
FPGA's bitstream.

**Watchdog:** resets the whole CPU subsystem, including the MAC, but not VGA, USB or the PHY.

**Ethernet MAC:** checks and stores whole frames. The copy engine or the CPU moves them. There is no multicast
filter and no collision handling, so a half-duplex hub will lose some frames.

### Network flash loader

We have no JTAG equipment, and the flash holds only one bitstream with no fallback. The design must
therefore be able to rewrite its own flash over Ethernet. The loader is part of the bitstream, so it is
there from the first moment.

**When it starts Zephyr:**

| Situation | Action |
|---|---|
| No cable | After 5 s |
| Cable, but no address yet | After 12 s |
| Has an address | 5 s later. 60 s after a watchdog reset, so that a crashing program leaves time to replace it |
| Someone opened a TNP session, the button was held at reset, or there is no valid image | Stays |
| The flash has been changed since power-on | Stays, even after a watchdog reset |

It starts the watchdog with a 21 s timeout before it jumps to Zephyr. Our Zephyr port turns that off once the
kernel starts, unless the application uses the watchdog itself. Zephyr's `sys_reboot()` returns to the loader.

**Network:** DHCP, asking 4 times at 2 s intervals. Without an answer it uses `169.254.x.y`, derived from the
Ethernet address, and keeps asking. It answers ARP and pings of up to 548 bytes.

**Signals:** blue LED while it runs, blue and red if there is no valid image. Messages at 115200 baud on
the UART.

### TNP

UDP port 8321, big-endian. One session at a time, and a new SYN replaces the old one.

Each packet starts with 8 bytes:

| Bits | Field |
|---|---|
| 8 | Version, 1 |
| 8 | Flags: `0x80` SYN, `0x40` ACK, `0x10` RST, `0x08` datagram outside a session |
| 12 | Sequence number of this packet |
| 12 | Last sequence number received |
| 24 | Zero |

Then any number of messages:

| Bytes | Field |
|---|---|
| 2 | Bits 15:11 endpoint, 0. Bits 10:0 size of the rest |
| 4 | Bits 31:28 operation, bits 23:0 address |
| 2 | Transaction number, copied to the reply |
| 4 | Value, except in read requests |

| Operation | Number | Reply |
|---|---|---|
| Read configuration | 0 | 2 |
| Read register | 3 | 5 |
| Write register | 4 | An empty ACK |

| Configuration address | Value |
|---|---|
| `0x00` | Board, `0x00050000` as on a stock G1 |
| `0x01` | Revision, `0x01000001` (256.1). Stock revisions are far lower, so tools can tell them apart |
| `0x10`, `0x11` | Ethernet address: first 2 bytes, last 4 bytes |

| Register | Use |
|---|---|
| `0x00FC` | Write 1 to unlock changes to the flash |
| `0x5001` | Flash address, in 32-bit words |
| `0x5000` | Reads or programs the word at that address. The address does not advance |
| `0x5002` | Writing anything erases the 64 KB sector at that address |

- The next sequence number is handled, a repeat gets the previous reply again, and anything else is dropped.
- While the flash is erasing, requests that need it are not answered. The host repeats them.
- A packet from a host without a session gets RST.

## Implementation

### Clocks and resets

| Clock | Frequency | Used by |
|---|---|---|
| System | 25 MHz | Everything not listed below |
| Hub | 24 MHz | USB hub; divided by 2 for the ISP1760 |
| MII receive, MII transmit | 25 or 2.5 MHz, from the PHY | `eth_rx`, `eth_tx` |

| Reset | Cause | Resets |
|---|---|---|
| Power-on | Clocks not locked | Everything |
| Watchdog | Second expiry | `pano_soc`, except the bit that records the cause |

Block RAM keeps its contents over a watchdog reset, and the FPGA loads it with zeros at power-on. The SDRAM also
keeps its contents, except for a store in progress, but it holds random data after power-on. It starts up again
after every reset, and accesses wait for that.

**SDRAM pins:** registers of its own at each pin, clocked at 100 MHz, because some pairs of pins must share a clock.
The memory has at least 10 ns of setup and hold on everything. A read has 20 ns from the memory's clock pin to our
register, and needs at most 14 ns by ISE's figures and the datasheet, plus the board's wires.

**Clock crossings:** frames cross in dual-clock RAMs. Events cross as toggles through two flip-flops
(`prim_pulse_sync`). The received length and transmit length cross without synchronisers, because they are
stable whenever the other side reads them.

**PHY reset:** held low for 10 ms, because the board has an RC filter on that pin.

### Size

From Xilinx ISE after place and route, with the loader in ROM (`make ise`):

| Resource | Used | Available |
|---|---|---|
| LUTs | 10,352 (35%) | 29,504 |
| Flip-flops | 3,540 (12%) | 29,504 |
| Block RAMs | 34 (94%) | 36 |
| Multipliers | 4 (11%) | 36 |

Block RAMs: 8 for RAM, 5 for the instruction cache, 6 for the data cache, 4 for ROM, 3 for Ethernet, 2 for the copy
engine, 3 for the display, 1 for the sound and 2 for the CPU's registers. The loader uses 6.3 KB of the 8 KB ROM.

The system clock can run at up to 28.4 MHz on the slower speed grade (-4), against the 25 MHz needed. The result
changes by a few MHz from one build to the next, so `make ise` checks it every time.

### Third-party parts

| Part | Licence | Use |
|---|---|---|
| Hazard3 | Apache 2.0 | CPU, unmodified |
| Stock protocol details, from PanoTune | GPLv3 | `g1flash` is based on its code and is GPLv3. The loader was written from the description above, without copying code |

## Integration

Pins are in [hardware.md](hardware.md) and `constraints/pano_g1.ucf`.

| Parameter of `pano_g1_top` | Default | Meaning |
|---|---|---|
| `RstHoldCycles` | 250,000 | Clocks that the external chips stay in reset. At least 1,250 (50 µs) for the PHY |
| `RstWaitCycles` | 50,000 | Clocks from then until they are used |
| `RamBytes` | 16 KB | Size of the block RAM |
| `RomInitFile` | None | Contents of the boot ROM. Without it the CPU does nothing useful |

Nothing checks these limits.

**Interrupts:** RISC-V cause 7 is the timer. Cause 11 is shared by the UART, the Ethernet MAC, the copy
engine, the display and the sound output.

## Programming

### Memory map

| Address | Size | Device |
|---|---|---|
| `0x0000_0000` | 16 KB | Block RAM, for instructions and data. The loader uses the top 4 KB |
| `0x1000_0000` | 8 KB | Boot ROM |
| `0x4000_0000` | 4 KB | UART |
| `0x4000_1000` | 4 KB | Timer |
| `0x4000_2000` | 4 KB | GPIO |
| `0x4000_3000` | 4 KB | SPI |
| `0x4000_4000` | 4 KB | Watchdog |
| `0x4000_5000` | 4 KB | Ethernet registers |
| `0x4000_6000` | 4 KB | Ethernet receive buffers, read only |
| `0x4000_7000` | 4 KB | Ethernet transmit buffer, write only, whole words |
| `0x4000_8000` | 4 KB | Copy engine |
| `0x4000_9000` | 4 KB | Display; its palette is at `0x4000_9400` |
| `0x4000_A000` | 4 KB | Emulated machine, if the image has one |
| `0x4000_B000` | 4 KB | Sound |
| `0x4000_C000` | 4 KB | USB |
| `0x8000_0000` | 32 MB | SDRAM, for instructions and data |

Registers are in [registers.md](registers.md). They match these Zephyr drivers:

| Device | Zephyr driver |
|---|---|
| UART | `ns16550` |
| Timer | `riscv,machine-timer` |
| GPIO | `xlnx,xps-gpio-1.00.a` |
| SPI | `opencores,spi-simple`, with `SPI_OC_SIMPLE_BUS_WIDTH=32` |
| Watchdog | `xlnx,xps-timebase-wdt-1.00.a` |
| Ethernet MAC | `pano,g1-eth` and `pano,g1-mdio`, our own, in `sw/zephyr/drivers` |
| Copy engine | `pano,g1-dma`, our own, with the interface in `pano/dma.h` |
| Display | `pano,g1-display`, our own. `pano/display.h` adds the palette and changing the picture |
| Sound | `pano,g1-audio`, our own, with the interface in `pano/audio.h` |
| USB | `pano,g1-usb`, our own, for Zephyr's USB host stack. Memory sticks are the disk `USB`, and `pano/input.h` has the keyboards and gamepads |

### Flash layout

| Address | Contents |
|---|---|
| `0x00000` | Bitstream, 746,212 bytes |
| `0xC0000` | Image |
| `0xF0000` | Identity |

`scripts/tools/make_image.py` writes both formats. Numbers are little-endian, and checksums are CRC-32 as in zlib.

| Image offset | Contents |
|---|---|
| `0x00` | `PG1Z` |
| `0x04` | Size of the program, at most 191 KB |
| `0x08` | Entry point, from the start of the program |
| `0x0C` | Checksum of the program |
| `0x10` | Checksum of the 16 bytes above |
| `0x100` | Program, copied to `0x8000_0000` and checked there |

| Identity offset | Contents |
|---|---|
| `0x0` | `PG1M` |
| `0x4` | Ethernet address, 6 bytes, then 2 zero bytes |
| `0xC` | Checksum of the 12 bytes above |

Without a valid identity the loader uses `02:50:41:4E:4F:47`, which only works for one G1 per network.

### Sending and receiving frames

1. Wait until STATUS.PHYREADY is 1. Find the PHY over MDIO, clear power-down and isolate, and poll its link
   status.
2. Write MACLO and MACHI, then set CTRL.RXEN.
3. To receive: when STATUS.RXVALID is 1, read RXLEN and the buffer that RXINDEX names, then write RXFREE.
4. To send: when STATUS.TXBUSY is 0, write the frame at byte 2 of the transmit buffer, then its length to
   TXLEN. Leave the buffer alone until TXBUSY is 0 again.

### Using the copy engine

1. Write SRC, DST, SIZE and, for more than one row, STRIDE. For a fill, write FILL instead of SRC.
2. Write CTRL. The engine waits for the CPU's earlier writes by itself, so no `fence` is needed.
3. Wait until STATUS.BUSY is 0, or for the interrupt, then write STATUS.

- Source and destination may overlap if the destination is lower. To move something to a higher address, go from
  the last row to the first with negative strides. Within a row, moving to a higher address is not possible.
- A frame can go to the transmit buffer in several copies, in order and without gaps. Set CTRL.CLEAR in the first
  one only, and SUM covers the whole frame.
- Addresses outside the SDRAM mean the Ethernet buffers: the receive buffers as a source, the transmit buffer as
  a destination. There is no check for others.
- SRC, DST and SIZE change during a run, so write them all for each one.

In Zephyr, the network driver and the terminal share the engine. `pano_dma_lock()` keeps it for one user until
`pano_dma_unlock()`. Received frames wait for that, and the MAC holds only two, so keep it for 0.1 ms at most.

### Using the display

1. Write the 256 colours of the palette, and the picture's address to BASE.
2. Set CTRL.EN. The picture appears with the next frame.
3. To change the picture without flicker, draw it somewhere else and execute a `fence`. Then write BASE, clear
   STATUS.ENDED and wait until it is 1 again. The old picture is then no longer in use.

Changes to the palette, or to the picture on show, are visible at once. Zephyr calls the format `L_8`, greyscale,
because it has none for 256 colours. Its driver starts with a grey palette.

MODE enlarges smaller pictures and shows 16-bit pixels. The lines of such a picture start every 1024 bytes. With
MODE.FOLLOW, the address comes from the emulated machine. Zephyr's driver does not use MODE yet.

### Using the sound output

Set `CONFIG_AUDIO_PANO_G1=y`. The sample `sw/zephyr/samples/sound` plays a tone on each side.

1. `pano_audio_start()` gets the codec ready, which takes 0.1 s, and chooses the source: samples or the machine.
2. `pano_audio_write()` takes samples, and waits while the buffer is full. `pano_audio_ran_empty()` tells whether they
   came too late.
3. `pano_audio_set_volume()` changes the headphones and the speaker together. Both always play, because we do not know
   yet how the board reports that headphones are plugged in.

### Using the terminal

`CONFIG_PANO_TERMINAL=y`, with `CONFIG_DISPLAY=y`, shows Zephyr's console and log on the monitor. They still go to
the UART as well. `pano_terminal_write()` in `pano/terminal.h` shows text on the monitor only.

- Printing only puts the text into a buffer, so it also works in an interrupt. A thread draws it. What does not
  fit is lost, but `pano_terminal_write()` returns how much did fit.
- The thread takes at most 4 KB of text at a time, draws the result once, and rests for 30 ms. It can show about
  70 KB/s, six times as much as the UART can send.
- It has a higher priority than most threads, or busy ones could stop the screen. The network's own threads
  still come first.
- With `CONFIG_LOG=y`, also set `CONFIG_LOG_PRINTK=n`. Otherwise `printk` goes through the log's small queue, which
  loses lines when many come at once.
- Log messages appear up to a second late, unless `CONFIG_LOG_PROCESS_THREAD_SLEEP_MS` is lower.
- The zero has a dot, because it would look like the letter O in Zephyr's font.

### Updating a G1

| Update | If it goes wrong |
|---|---|
| Image | The loader still works, so send it again |
| Bitstream, write interrupted | Repairable while the power stays on |
| Bitstream, design does not work | The G1 is stuck until the flash is rewritten through the board's [SPI header](hardware.md#spi-header) or JTAG |

**Before the first write to a real G1:**

1. [x] `g1flash` passes against the simulated hardware, with packet loss and interrupted writes.
2. [x] The design meets timing in ISE.
3. [x] The placed and routed design starts in simulation, from the same file that goes into the flash (`make netlist`).
4. [ ] The stock flash is backed up.
5. [ ] A 3.3 V SPI flash programmer is on hand; see the [plan](plan.md#spi-programmer).

No image without the loader may ever be written to a G1.

## Timing and corner cases

This section is normative. Times are in system clocks unless noted.

### Latency

| From | To | Clocks |
|---|---|---|
| CPU address phase, RAM or ROM | Read data | 1 |
| The same, read straight after a write to RAM | Read data | 2 |
| Instruction fetch, cache hit | Read data | 1 |
| Load, cache hit | Read data | 1 |
| Cache miss, from an open row | Read data | 7 |
| The same, from another row of the bank | Read data | 9 |
| SDRAM store | End of the access | 1, or longer if four others are waiting |
| Copy engine, 4 KB within the SDRAM | Finished | About 1,130 with setting up |
| Copy engine, fill of 4 KB | Finished | About 580 with setting up |
| Copy engine, a frame of 1,514 bytes | Finished | About 600 |
| Display on, loop within the caches | Slowdown | Below 1% |
| Display on, CPU copies or fills 4 KB | Slowdown | About 6% and 20% |
| SDRAM refresh, every 15 us | Delay of an access that meets it | Up to 5 |
| CPU address phase, any peripheral | End of the access | 3 |
| `mtime` reaches `mtimecmp` | Timer interrupt | 1 |
| Write to SPDR with an idle controller | End of the byte | 8 SPI clocks, plus about 3 |
| End of a received frame | STATUS.RXVALID | About 2 receive clocks and 3 system clocks |
| Second watchdog expiry | CPU subsystem in reset | 1, for one clock |

### Bus behaviour

- Peripherals never insert wait states. Only the Ethernet buffers return errors: for a write to the receive
  buffer, and for a read or partial write of the transmit buffer.
- Other reads and writes of undefined offsets inside a peripheral are harmless, and read as zero.
- The timer and GPIO accept byte writes. Every other register is written as a whole; the UART, SPI and watchdog
  use only the lowest byte lane and ignore a write without it.
- Writes to the ROM, and accesses beyond the end of the RAM or ROM, return a bus error.

### What wins when two things happen at once

| Conflict | Result |
|---|---|
| Write to `mtime` while it counts | Written bytes take the new value; the others still count |
| UART overrun while LSR is read | The read returns the old value, and the overrun stays set for the next read |
| UART transmit FIFO becomes empty while a byte is written | No transmitter empty interrupt |
| UART transmit FIFO becomes empty while IIR is read | The interrupt stays pending |
| Watchdog fed in the clock when it would expire | The feed wins; no reset |
| Watchdog reset while software clears WRS | WRS is 1 |
| Write to TXLEN while TXBUSY is 1 | Ignored |
| Several blocks need the SDRAM | They take turns, one burst each |
| The CPU and the copy engine need an Ethernet buffer | The CPU goes first |
| The CPU loads from a place that is being copied to | It gets the old or the new data |
| Write to CTRL, BASE or MODE of the display during a frame | Used from the next frame on |
| The memory is too slow for the display | The rest of the frame is wrong, and LATE is set. The next one is right again |
| Another source for the sound, or CTRL.PLAY = 0 | The samples in the buffer are lost |
| A sample for a full sound buffer | It is lost |
| Write to the copy engine's registers while BUSY is 1 | Ignored, except for STATUS |
| Write to SPDR while the write FIFO is full | Byte lost, and WCOL set |
| A receive buffer is freed as a frame arrives | The frame is either stored or counted in RXDROP |

### Limits

| Item | Limit | Beyond it |
|---|---|---|
| UART divisor | 1 to 65535; 0 stops the UART | |
| UART receive timeout | 4 characters of 10 bits | Interrupt, if data waits below the trigger level |
| Ethernet frame length counter | 2047 bytes | Stays there; the frame is damaged anyway |
| RXBAD, RXDROP | 65535 | Wrap to 0 |
| Watchdog WIDTH | 0 gives a reset after 2 clocks | The loader uses this to restart |
| Watchdog WIDTH, changed while it runs | Holds from the next feed | If the timer is already past the new end, it counts to 2^32 first, unless it is fed |

### After reset

- The first received frame goes to buffer 0, and then they alternate.
- Changing the address or PROMISC while a frame arrives may deliver or ignore that frame wrongly.
- Enabling the receiver in the middle of a frame ignores the rest of that frame.
- An odd half byte at the end of a frame is ignored. A preamble may be shortened to 2 nibbles.

## Open issues

- [ ] Behaviour of the real PHY: reset time through its RC filter, and how long the link takes to come up
- [ ] Which Ethernet address range to use for a G1 whose identity is lost
- [ ] The SDRAM on the real board: signal quality, and whether full drive strength suits its short wires
