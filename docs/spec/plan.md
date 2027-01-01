# Plan

What is proposed and not built yet. None of it is started. Everything built so far works in simulation
only: no image of ours has run on a real G1.

## Before the first flash

1. [ ] Make the [SPI programmer](#spi-programmer), or get another one for 3.3 V.
2. [ ] Connect the G1 to the network, and back up its flash with `g1flash.py backup`. This changes nothing on the G1.
3. [ ] Write the image without a machine first. It has the most time to spare: 28.4 MHz are possible, and 25 are needed.
4. [ ] Check the network loader, display, Ethernet, sound and USB, and then the images with a machine.

The checklist for the first write is in the [specification](README.md#updating-a-g1). USB will most likely need
corrections, because the driver has only met our own model of the chip.

## SPI programmer

A Pimoroni Pico Plus 2 becomes a bridge between USB and SPI, for `flashrom` on a PC. Other RP2350 boards would do
too. Its pins are for 3.3 V, like the G1's flash.

### Parts

- The board with its header pins soldered on, and a USB-C cable for data
- Five wires of 10 to 15 cm. We do not know the pitch of the G1's header, or whether it has pins
- A jumper or short wire for the G1's "short to program" link
- A multimeter
- The G1's own power supply

### Wires

| G1's SPI header | Signal | Pico Plus 2 |
|---|---|---|
| 1 | GND | GND, pin 3 |
| 2 | CS# | GP5, pin 7 |
| 3 | MISO | GP4, pin 6 |
| 4 | CLK | GP2, pin 4 |
| 5 | MOSI | GP3, pin 5 |
| 6 | VCC | **Not connected**: the G1 supplies its flash itself |

The order of the header's pins is from other people's notes. Check that pin 1 is ground, and that pin 6 has 3.3 V, before
connecting the signals. The steps are in [hardware.md](hardware.md#spi-header).

### On the PC

- `flashrom`, which knows the M25P80
- The right to use the board's serial port, usually with the group `dialout`

### To write

| Part | What it does |
|---|---|
| Firmware for the board | Speaks `flashrom`'s `serprog` protocol. SPI starts at about 1 MHz. The pins stay disconnected until `flashrom` asks for them |
| Script for the PC | Reads the flash twice and compares. Writes only if there is a good backup. Fills an image up to 1 MB, and checks it after writing |

There is ready firmware, such as [pico-serprog](https://github.com/kukrimate/pico-serprog), but we only found it for the
older RP2040.

### First use

Practise on a spare 3.3 V flash chip if there is one. Otherwise only read the G1's flash at first. Two equal copies show
that the wires are right, and are the backup.

## Features

| Feature | Notes |
|---|---|
| Games over the network | In place of the memory stick, or beside it. The menu and the archives can stay as they are |
| VNC viewer | The G1 as a terminal for a PC's desktop, as it was sold for |
| Saves of games with a battery | They are lost when another game starts. To keep them, the program must write to the stick, which it never does now |

## Improvements

| Subject | Why |
|---|---|
| Timing of the C64 and the Lynx | They reach 25.03 and 25.06 MHz, so any change can make them miss 25 MHz. Do this before adding hardware |
| Memory sticks with FAT32 and exFAT | Not tested, only FAT16 is |
| Tapes on a 128K Spectrum | Its menu with the original ROMs is not tested |
| Code coverage of the machines and the board-level wrappers | They have tests, but it is not measured what those reach |

## Order

1. The programmer, because the first flash waits for it
2. The timing of the C64 and the Lynx
3. Games over the network, then VNC
