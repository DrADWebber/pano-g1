# Pano Logic G1 hardware reference

What is known about the first-generation Pano Logic zero client, the one with a VGA port.
For project plans, tools and the CPU study, see [the specification](README.md).

**How far to trust this:** it was compiled from other people's reverse
engineering, source code and datasheets. Nothing here has been measured on our own unit yet.
Open questions are listed [at the end](#not-verified-or-unknown).

## Identifying a G1

| | G1 | G2 |
|---|---|---|
| Video connector | VGA | DVI |
| FPGA | Spartan-3E XC3S1600E | Spartan-6 LX150 or LX100 |

A low-profile G1 also exists and reportedly behaves the same as the cube [1].

## Main components

| Function | Part | Notes |
|---|---|---|
| FPGA | Xilinx XC3S1600E, FG320 package | Notes and build files give speed grade -5, commercial |
| SDRAM | Micron MT46H8M32LFB5-6 | 32 MB **Mobile LPDDR**, 32 bits wide, 1.8 V, marked `D9FSD` |
| Config flash | Micron M25P80 | 1 MB SPI |
| Ethernet PHY | Micrel KSZ8721BL | 10/100, MII |
| Video DAC | TI THS8135 | 10-bit part; 8 bits per colour are connected |
| Audio codec | Wolfson WM8750BL | I2C address `0x1A` (8-bit write address `0x34`) |
| USB host | NXP ISP1760 | USB 2.0 high speed, 16-bit parallel bus |
| USB hub | SMSC USB2513 | 3 ports, sits behind the ISP1760, I2C address `0x2C` |
| Clock generator | IDT ICS307M-02LF | Programmable, used for audio or pixel clocks |
| Oscillator | 100 MHz | FPGA pin U10 |

The annotated board photo in [1] labels the SDRAM "LPDDR3". That is a mistake; it is
first-generation Mobile LPDDR.

**Connectors on the main board:** Ethernet, one USB port, two 3.5 mm audio jacks, an internal
speaker header, JTAG, SPI and a board-to-board connector. That connector carries VGA, the
button, the LEDs and the other two USB ports to the second board.

**Power:** 5 V supply.

## FPGA resources

| Resource | Available |
|---|---|
| 4-input LUTs | 29,504 |
| Flip-flops | 29,504 |
| Slices | 14,752 |
| Block RAMs (RAMB16, 18 Kbit) | 36, or 72 KB of data without parity |
| 18x18 multipliers | 36 |
| DCMs (clock managers) | 8 |

**Block RAM is the scarcest resource.** Both full-featured G1 designs we looked at use all 36.

## Programming and recovery

### JTAG header (J8)

With the I/O connectors at the bottom, J8 is above the FPGA and pin 1 is on the left [1].

| Pin | 1 | 2 | 3 | 4 | 5 | 6 |
|---|---|---|---|---|---|---|
| Signal | VCC | TDI | TMS | TDO | TCK | GND |

> **Check the voltage first.** The Xilinx datasheet (DS312) says the Spartan-3E JTAG interface
> is powered from the **2.5 V** VCCAUX supply. We found no record of the voltage on J8 pin 1.
> Measure it, and use a cable that follows the target's reference voltage. Do not assume
> 3.3 V signals are safe.

The pin order does not match common Digilent-style cables, so use individual jumper wires.

### SPI header

| Pin | 1 | 2 | 3 | 4 | 5 | 6 |
|---|---|---|---|---|---|---|
| Signal | GND | CS# | MISO | CLK | MOSI | VCC |

Fitting the "short to program" jumper holds the FPGA in reset (PROG_B low) and releases its
pins, so an external programmer can use the flash.

A board with an RP2040 or RP2350, such as a Raspberry Pi Pico or an Adafruit Fruit Jam, can be the programmer, because
its pins are 3.3 V too. It needs firmware for `flashrom`'s `serprog` protocol, such as `pico-serprog`. We have not tried
this. Parts, wires and what is left to write are in the [plan](plan.md#spi-programmer).

1. Switch the G1 off, fit the jumper, and connect GND, CS#, MISO, CLK and MOSI with short wires. Leave pin 6 open.
2. Switch the G1 on. It supplies the flash itself. Pin 6 should have 3.3 V: measure this before the first use.
3. Read the flash twice, and compare the two files, before writing anything.

### Flash layout

- An uncompressed bitstream is 5,969,696 bits, or 746,212 bytes.
- That leaves 302,364 bytes (about 295 KB) for firmware. The notes in [1] say about 512 KB,
  which does not match their own figures.
- There is room for only **one** bitstream, so there is no fallback image if a flash fails.
- `panotune` and `panomac` support a 4 MB replacement chip such as the W25Q32.
  `panomac` requires one.

| Offset | Size | How `panotune` uses it |
|---|---|---|
| `0x000000` | 768 KB | Bitstream |
| `0x0C0000` | 192 KB | Compressed firmware |
| `0x0F0000` | 64 KB | Settings |

### Stock firmware

The original firmware accepts flash reads and writes over Ethernet (UDP ports 8320 and 8321).
This allows backup and flashing without opening the case. A bad flash still needs JTAG or an
SPI programmer to recover.

A flashing log in [pano_progfpga](https://github.com/skiphansen/pano_progfpga/blob/master/Series1.md)
shows a "RevC" board with board ID `0x00050000` and firmware 4.14. PanoTune's tool refuses FPGA
revision `0x3000C` and older. Our own tool is [g1flash](../../scripts/tools/g1flash/README.md).

The FPGA's configuration ID is `0x01C3A093` (the top 4 bits vary with silicon revision).

## Subsystem notes

### Clocks

- The 100 MHz oscillator feeds a DCM. `panotune` derives 100 and 50 MHz for SDRAM and 25 MHz
  for the CPU and Ethernet.
- A second DCM makes 24 MHz for the USB hub and the ICS307M. Dividing it by 2 gives 12 MHz
  for the ISP1760.
- The FPGA must supply the ICS307M's reference clock, so that chip does nothing until configured.

| ICS307M output (24 MHz in) | Control word | Use |
|---|---|---|
| 12.288 MHz | `0x301C17` | 48 and 96 kHz audio |
| 11.2895 MHz | `0x3243CA` | 44.1 and 88.2 kHz audio |

### SDRAM

- Xilinx's MIG generator targets 8- and 16-bit regular DDR, not this 32-bit LPDDR [1]. We use our own controller.
- Organisation: 4 banks x 4,096 rows x 512 columns x 32 bits. CS# is tied low on the board.
- `panotune` runs it at 50 MHz (400 MB/s peak). The chip is rated for 166 MHz.
- **Placement trap:** DM2/DQS2 (J14/J15) and RAS#/DM3 (H14/H15) are pin pairs that share output
  clocks. Driving them from different clock phases fails with `ERROR:Place:17`. `panotune`
  avoids it by clocking every SDRAM pin from a single 100 MHz clock.
- `panotune` calibrates its read timing at boot by trying different capture delays. At 25 MHz that is not needed.
- There is no lower limit to the clock, because the chip has no delay-locked loop. CAS latency 2 allows up to 83 MHz.

### VGA

- HSYNC, VSYNC and the monitor's I2C lines are 3.3 V. The DAC data, clock and blank pins are 1.8 V.
- Demonstrated modes include 640x480 and 800x600 at 60 Hz, and 1024x768 by doubling 512x384.
- **Blue bits 1 and 2 are disputed.** Projects disagree on which of B6 and C5 is which:
  - `panologic/shared/top.ucf`, `panotune` and `panomac`: blue 2 = B6, blue 1 = C5
  - `pano_hello_g1`, `pano_z80`, `pano_man` and others: blue 2 = C5, blue 1 = B6
  - A blue gradient test would settle it. A mistake only causes slight colour errors.

### Audio

- The FPGA must supply the codec's master clock (pin U9) and set it up over I2C.
- The internal speaker is mono, driven differentially from LOUT2/ROUT2 (`ROUT2INV=1`).
- The codec's recording data line does reach the FPGA (pin V3).
- From the codec's datasheet: it accepts a master clock of 256 times the sample rate, and at most 526 kHz on SCL.
- `panotune` reads the RINPUT3 input to sense whether headphones are plugged in.

### USB

- The hub was added to work around an ISP1760 chip bug. All three external ports go through it [1].
- The hub must be set up over I2C (register `0xFF` = `0x01`) before it will attach.
- ISP1760 memory reads need at least 90 ns, so the bus interface needs wait states.

### Ethernet

- The FPGA supplies the PHY's 25 MHz reference clock (J1) and its reset (K3).
- From the PHY's datasheet [6]: it needs a reset pulse of at least 50 µs and at most 2.5 MHz on MDC. Its
  default address is 1, but it takes the address and its isolate setting from pins at reset, so software
  should search for it and clear isolate.
- K2 is the PHY's LED 0 output: low with a link, high without, and **toggling with traffic**. It is not a
  steady link signal, so read the link from PHY register 1, bit 2.
- The receive and transmit clocks (K4, K5) are not on dedicated clock routes. The build needs
  `CLOCK_DEDICATED_ROUTE = FALSE`.

### Button and LEDs

- The button reads 1 when pressed.
- All three LEDs are active low. The red LED is wired to a supply of about 4.8 V on the board,
  though 3.3 V was measured at the FPGA pin.

## FPGA pinout

From `panotune`'s [`pano_g1.ucf`][ucf], which that project uses on real hardware. Buses are
listed from the highest bit to the lowest. Pins are 3.3 V (`LVCMOS33`) unless noted.

### Clocks, flash, UART, button and LEDs

| Signal | Pin | Signal | Pin |
|---|---|---|---|
| 100 MHz oscillator | U10 | SPI CS# | U3 |
| ICS307 SCLK | F2 | SPI CLK | U16 |
| ICS307 STROBE | G5 | SPI MOSI | T4 |
| ICS307 DATA | F1 | SPI MISO (pull-up) | N10 |
| ICS307 reference (output) | J2 | UART TX | E1 |
| ICS307 CLK1 (input) | J4 | UART RX | E2 |
| LED green | H1 | Button | R7 |
| LED blue | L1 | LED red | L3 |

`panotune` uses E1 and E2 for its debug UART. Its pin file says they reach test pads on the bottom of the board, at 3.3 V. We have not confirmed that on our box.

### Audio

| MCLK | BCLK | DACDAT | DACLRC | ADCDAT | ADCLRC | SDA | SCL |
|---|---|---|---|---|---|---|---|
| U9 | P10 | U15 | N12 | V3 | V15 | T3 | R10 |

### VGA

| Signal | Pins |
|---|---|
| Red [7:0], 1.8 V | D9 E9 C9 F9 F8 C7 E8 F7 |
| Green [7:0], 1.8 V | G9 D11 C4 A7 A10 D10 C11 B10 |
| Blue [7:0], 1.8 V | A4 D6 C3 E6 B4 B6 C5 A6 (bits 2 and 1 disputed, see above) |
| Pixel clock, blank#, 1.8 V | E10, A8 |
| HSYNC, VSYNC | C2, D1 |
| Monitor SCL, SDA | D4, G3 |

### Ethernet

| Signal | Pins |
|---|---|
| RXD [3:0] | K7 M1 N1 N2 |
| RXC, RXDV, RXER | K4, R1, U1 |
| TXD [3:0] | P3 P2 P1 P4 |
| TXC, TXEN, TXER | K5, R3, R2 |
| COL, CRS | N5, N4 |
| MDC, MDIO | T2, M5 |
| INT#, LED0# (link and activity) | T1, K2 |
| 25 MHz reference, RESET# | J1, K3 |

### USB

| Signal | Pins |
|---|---|
| ISP1760 A [17:1] | P9 R11 U6 U13 T5 R5 P6 R6 V5 V7 P7 N7 N8 P8 T8 R8 N11 |
| ISP1760 D [15:0], pull-ups | V13 R9 V11 U4 M10 R13 P13 R14 T14 T16 M9 N9 V12 T15 U5 V6 |
| ISP1760 CS#, RD#, WR# | R12, T12, P12 |
| ISP1760 IRQ, RESET#, 12 MHz clock | U14, P11, K6 |
| Hub 24 MHz clock, RESET# | L2, H4 |
| Hub SCL, SDA, HS_IND | H2, H3, H5 |

### SDRAM (all 1.8 V, `LVCMOS18`, fast slew)

| Signal | Pins |
|---|---|
| A [11:0] | A13 B14 A14 D14 A11 A12 A16 B16 E11 E13 D13 F11 |
| BA [1:0] | E12 F12 |
| DQ [31:16] | C18 C17 D17 D16 F15 F14 F18 F17 G14 G13 G15 G16 H16 H17 J12 J13 |
| DQ [15:0] | K15 K14 L16 L15 N18 M18 M15 M16 P17 P18 N15 N14 R18 T18 U18 T17 |
| DQS [3:0], pull-downs | E16 J15 L18 R15 |
| DM [3:0] | H15 J14 K13 K12 |
| CK, CK#, CKE | J17, J16, E15 |
| RAS#, CAS#, WE# | H14, M14, P16 |

## Board-to-board connector

From [1]. Side A faces inward and side A' faces outward. Pins 12 and 13 are not listed there.

| Pin | Side A | Side A' |
|---|---|---|
| 1 | GND | GND |
| 2 | VGA SCL (D4) | FPGA 3.3 V I/O supply |
| 3 | GND | GND |
| 4 | VGA SDA (G3) | Unknown, 1.8 V measured |
| 5 | GND | GND |
| 6 | VGA blue, analog | VGA 5 V |
| 7 | GND | GND |
| 8 | VGA green, analog | Button (R7) |
| 9 | VGA VSYNC (D1) | LED green (H1) |
| 10 | VGA red, analog | LED blue (L1) |
| 11 | VGA HSYNC (C2) | LED red (L3) |
| 14 | GND | GND |
| 15 | USB port 2 D+ | Unknown, 3.1 V measured |
| 16 | USB port 2 D- | Unknown, 2.45 V measured (FPGA B7) |
| 17 | GND | GND |
| 18 | USB port 3 D- (table also lists FPGA E5) | Unknown, 1.2 V measured |
| 19 | USB port 3 D+ | Unknown, 2.75 V measured |
| 20 | GND | GND |

## Not verified or unknown

- [ ] Voltage on JTAG J8 pin 1
- [ ] Blue bit order (B6 and C5)
- [ ] What RINPUT3 reads with headphones plugged in, and whether the codec can then turn the speaker off by itself
- [ ] Which audio jack goes to which codec input, and whether microphone or line recording works
- [ ] Which bottom test pads carry UART pins E1 and E2 (reported by `panotune`, see above)
- [ ] Our unit's flash chip, FPGA speed grade marking and stock firmware version
- [ ] Which stock firmware versions accept network flashing
- [ ] Current draw, and the size and polarity of the power connector

## Sources

1. [tomverbeure/panologic](https://github.com/tomverbeure/panologic): board photo, connectors,
   component list, and copies of most datasheets in `doc/`
2. [dkgrizzly/panotune](https://github.com/dkgrizzly/panotune) (commit `cff160b`): `docs/specs/`
   for clocks, SDRAM, audio, USB, Ethernet and flash
3. [dkgrizzly/panomac](https://github.com/dkgrizzly/panomac) (commit `6c2f8c8`): graphics modes
   and clocking
4. [skiphansen/pano_z80](https://github.com/skiphansen/pano_z80) and
   [pano_hello_g1](https://github.com/skiphansen/pano_hello_g1): power supply and pin cross-check
5. Xilinx DS312, Spartan-3E datasheet: JTAG voltage
6. Micrel KS8721BL/SL datasheet: Ethernet PHY

[ucf]: https://github.com/dkgrizzly/panotune/blob/master/constraints/pano_g1.ucf
