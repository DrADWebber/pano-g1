# Emulated machines

A plan for building old computers and consoles as hardware next to our own processor. The first is the Atari Lynx,
the second the Commodore 64 (PAL), the third the NES (NTSC), the fourth the Sega Master System with the Game Gear and the
SG-1000, and the fifth the ZX Spectrum, 48K and 128K. See [Status](#status) for what exists.

## Idea

One FPGA image has our usual design and one machine. `make ise MACHINE=lynx` picks it, or `c64`, `nes`,
`sms` or `zx`. The flash has room for one image, so changing the machine means flashing another image over the network.

- **Hazard3 with Zephyr** is the host. It loads games, shows the menu, passes on the keyboard and joystick, and
  starts and stops the machine.
- **The machine** has its own CPU, video and sound hardware. Its memory is a part of the SDRAM.
- **The picture** goes to a frame buffer in the SDRAM, and the display shows it enlarged.

Games come from a USB memory stick at first, and over the network later. The machine does not notice
the difference: either way the host puts the game into the SDRAM.

## Time

The SDRAM is shared, so an access takes a different time every time. The machine must still behave the same every
time. So it has its own count of time, in clocks of the original:

1. Every step of the machine takes as many of its clocks as in the original, whatever our memory does.
2. A budget grows at the original's speed. The machine runs while there is budget left.
3. When the memory is slow, the machine falls behind and then catches up. Nothing in the machine can tell.

This also makes tests exact: for the same input, the hardware and the model in `fruitjam-emu` must produce the same
picture, however busy the memory is.

| | Original clock | Our clocks for each |
|---|---|---|
| Lynx, one tick | 16 MHz | 1.56 |
| Lynx, one CPU bus cycle of 4 or 5 ticks | 3.2 to 4 MHz | 6.3 to 7.8 |
| Lynx, one memory access of the sprite engine | 5.3 MHz | 4.7 |
| C64, one cycle of the CPU and one of the video chip | 985,248 Hz | 25.4 |
| NES, one cycle of the CPU and three pixels | 1,789,773 Hz | 14.0 |
| Master System, one T-state of the CPU | 3,579,545 Hz | 7.0 |
| ZX Spectrum, one T-state of the CPU | 3,500,000 Hz, or 3,546,900 Hz for a 128K | 7.1 |

A read from the SDRAM takes 7 to 9 clocks when nothing else uses it. That is too slow for all of them, so they share
one design of a cache.

## Atari Lynx

| Part | Plan |
|---|---|
| CPU, a 65SC02 | `cpu_65xx` with a cache of 4 KB in front of the SDRAM |
| Suzy, sprites | Uses the same cache as the CPU |
| Suzy, multiply and divide | One hardware multiplier used in steps, and a divider |
| Mikey, timers and sound | One set of logic that takes the 12 counters in turn |
| Mikey, picture | Copies each line with its 12-bit colours into the frame buffer, because games change colours between lines |
| Cartridge | Read from the SDRAM |
| Boot ROM | The original is copyrighted. Ours, `sw/lynx_boot`, decrypts the start of a game with the Lynx's own CPU |

The CPU, the sprites and the picture take turns, because time stands still while one of them works. So one memory port
and one cache serve all three, and they always see the same data. Suzy paints first, and its time passes afterwards.

## Commodore 64

| Part | How |
|---|---|
| CPU, a 6510 | `cpu_65xx` with `Cmos = 0`. Its port and the map of the memory are in `c64_core` |
| Video chip, a 6569 | `c64_vic`. Eight pixels in each cycle, with sprites, collisions, bad lines and changes in the middle of a line |
| Timers and ports, two 6526 | `c64_cia` |
| Sound chip, a 6581 | `c64_sid`. One set of logic takes the three voices in turn, and one multiplier does the filter |
| Cartridges | Plain ones of 8 and 16 KB, Ocean, Fun Play, Magic Desk and EasyFlash |
| ROMs | From the user, or free replacements. A cartridge can also do without them |

In each cycle the video chip reads first. The CPU has its access while the chip draws, so there is one memory port and
one cache here too. The CPU waits for the video chip where the original does.

**The sound** is a model of the filter with fixed-point arithmetic, and not a copy of the emulator's. On 40 test sounds,
the two differ by 0.8 dB on average in each octave and by 7 dB at most. Our band-pass and high-pass filters are a
little too loud.

Not there: disk and tape drives, the light pen, NTSC, writing to an EasyFlash, and the exact shape of combined
waveforms.

## NES

| Part | How |
|---|---|
| CPU, a 2A03 | `cpu_65xx` with `Cmos = 0` and without decimal arithmetic. The map of the memory, both kinds of DMA and the controllers are in `nes_core` |
| Picture unit, a 2C02 | `nes_ppu`. It makes eight pixels at once, as the emulator does, with its sprites, its collisions and its mistake when it looks for a ninth sprite |
| Sound | `nes_apu`: two tones, triangle, noise and samples |
| Cartridges | `nes_cart`, with the boards below |

In each cycle the picture unit has the memory first, for three pixels, and then the CPU. The picture unit draws on while
the CPU works. Only an access to its registers waits for that.

| Board | iNES number | | Board | iNES number |
|---|---|---|---|---|
| 0 NROM | 0 | | 7 MMC4 | 10 |
| 1 MMC1 | 1 | | 8 Color Dreams | 11 |
| 2 UxROM | 2 | | 9 BNROM | 34, without pattern ROM |
| 3 CNROM | 3 | | 10 NINA-001 | 34, with pattern ROM |
| 4 MMC3 | 4 | | 11 GxROM | 66 |
| 5 AxROM | 7 | | 12 Camerica | 71 |
| 6 MMC2 | 9 | | 13 FME-7 | 69 |

**A hit of sprite 0** shows one pixel after it happens. The emulator can show it up to 7 pixels late when it is on the
first of eight pixels, so the tests let it run one pixel at a time.

Not there: PAL, the sound that some cartridges have of their own, saving the RAM of a cartridge with a battery, the
light gun, and program or pattern ROMs whose size is not a power of two.

## Master System

| Part | How |
|---|---|
| CPU | `cpu_z80`. It asks for one operation at a time and says how many T-states that takes. The map of the memory, the cartridges' banks and the controllers are in `sms_core` |
| Picture unit | `sms_vdp`: mode 4 with its two taller pictures, and the four modes of the TMS9918A |
| Sound | `sms_psg`: three tones and noise, and the Game Gear's stereo |

After each operation of the CPU, the other parts catch up. When a line begins, the picture unit draws all of it, and the
CPU waits. `fruitjam-emu` does the same, so changes in the middle of a line show from the next line on.

| Model | Differences |
|---|---|
| 0 Master System, 1 with 50 Hz | The BIOS is not needed: the machine starts as the BIOS leaves it |
| 2 Game Gear | 4,096 colours, stereo and the Start button. The 160x144 pixels are enlarged to 240x216, so every other line is drawn twice |
| 3 SG-1000 | Only the modes of the TMS9918A, other noise, and cartridges without banks |

Cartridges have Sega's banks, with up to 32 KB of RAM, or those of Codemasters, or none. The picture has a border in the
colour that the game sets, which the Game Gear does not have.

Not there: the FM sound, the light gun, the paddle, the 3-D glasses, saving the RAM of a cartridge with a battery, and
cartridges of more than 1 MB. The ColecoVision and the MSX have the same chips, but would need their own maps of the
memory, and their BIOS.

## ZX Spectrum

| Part | How |
|---|---|
| CPU | `cpu_z80`, as in the Master System. The map of the memory, its ports and its waiting are in `zx_core` |
| Picture unit | `zx_ula`: two pixels in each T-state, the border, FLASH, the interrupt, and when the CPU has to wait |
| Sound | `zx_ay`: the speaker, and the AY-3-8912 of a 128K |
| Tape | `zx_tape` makes the signal of a cassette from blocks in the memory, so also programs with a loader of their own work |

First the T-states of an operation pass, one after the other. In each, the picture unit may read the memory, and may make
the CPU wait. Then the CPU gets its byte. The picture unit reads in the same T-state as the original, so programs that
change colours in time with the beam look right. `fruitjam-emu` draws its picture at the end of a frame instead, so it
shows such effects only in the border.

Not there: the later models with a disk drive, their sound in stereo, microdrives, printers, saving to a tape, and
clones with their own timing.

## Changes to the platform

| Change | Why |
|---|---|
| Two more ports on the SDRAM controller | The machine's memory and its picture. The controller already takes any number of ports |
| Enlarging in the display: 2x and 4x | 160x102 becomes 640x408, and 320x200 becomes 640x400 |
| 12-bit colour in the display, without a palette | The Lynx's frame buffer |
| Control registers for the machine | Reset, pause, joystick, address of its memory |
| Sound output to the codec | `machine_sound` makes 48,828 samples a second from it, and `apb_audio` plays them |
| A menu over the picture | Not planned. The host pauses the machine and shows its own picture |

## Room

After place and route with ISE, with sound and USB:

| | LUTs | Flip-flops | Block RAMs | Highest clock, of 25 MHz needed |
|---|---|---|---|---|
| Available | 29,504 | 29,504 | 36 | |
| The design without a machine | 10,352 | 3,540 | 34 | 28.43 MHz |
| The design with the Lynx | 19,071 | 6,191 | 36 | 25.06 MHz |
| The design with the C64 | 18,027 | 6,381 | 36 | 25.03 MHz |
| The design with the NES | 16,944 | 5,635 | 36 | 27.36 MHz |
| The design with the Master System | 15,722 | 5,142 | 36 | 27.36 MHz |
| The design with the ZX Spectrum | 14,404 | 4,948 | 36 | 26.14 MHz |

The clock changes by more than 1 MHz from one version of the design to the next, because ISE places it anew. The Lynx and
the C64 have almost nothing to spare, so a small change can make them miss.

**Block RAM is the limit**: with a machine none is left, unless we shrink Hazard3's caches in such an image. The Lynx's parts,
measured with Yosys:

| | LUTs | Block RAMs |
|---|---|---|
| CPU | 950 | 0 |
| Mikey | 2,100 | 0 |
| Suzy | 3,200 | 0 |
| Cache, picture buffers, registers and the rest | 1,250 | 2 |

The C64 without cache, picture buffers and registers has 6,060 LUTs and 5 multipliers: the video chip 1,950, the sound
chip 1,550, each of the two 6526 about 530, and the CPU and the map of the memory the rest.

The NES without them has 4,900 LUTs: the picture unit 1,630, the sound 1,230, the cartridge 880, and the CPU and the map
of the memory the rest.

The Master System without them has 4,010 LUTs: the picture unit 1,670, the CPU 1,630, the sound 270, and the map of the
memory the rest.

The Spectrum without them has 2,650 LUTs: the CPU 1,630, the sound 410, the tape 250, the picture unit 140, and the map
of the memory the rest.

## Order of work

1. CPU, against recorded instructions.
2. The machine's time, its memory port and the cache.
3. Lynx: Mikey's timers and picture, then Suzy's arithmetic, then the sprites. Each is compared with the model.
4. Display, control registers, and loading a game from Zephyr.
5. Sound.
6. C64: video chip, timers and ports, sound chip.
7. NES: sound, cartridges, picture unit.
8. Z80, and the Sega Master System.
9. ZX Spectrum.

## Using the Lynx

The registers are in [registers.md](registers.md), and the block is at 0x4000_A000. MEMORY points to 2 MB of the SDRAM:

| From | Content |
|---|---|
| 0x000000 | RAM, 64 KB |
| 0x01FE00 | Boot ROM and the CPU's vectors, 512 bytes |
| 0x100000 | Bank 0 of the cartridge, up to 512 KB. What the cartridge does not have must be 0xFF |
| 0x180000 | Bank 1 of the cartridge |

1. Write 0 to CTRL and wait for STATUS.STOPPED. Put everything into the SDRAM and execute a `fence`.
2. Set MEMORY, PICTURE and CART. Set MODE of the display to 0x240E: four times enlarged, 12-bit colours, from the
   machine, with 36 black lines at the top and bottom.
3. To set registers before the program starts, set RUN and HOLD together. The CPU then waits before its first cycle, and
   ACCESS can write them.
4. Set RUN without HOLD. Write to INPUT whenever a key changes. Bits 7:0 are the joystick register at 0xFCB0, and 15:8
   the switches at 0xFCB1.

In Zephyr, `pano/machine.h` does all this: `pano_lynx_load()`, `pano_machine_run()`, `pano_machine_pause()` and
`pano_machine_set_input()`. The sample `sw/zephyr/samples/lynx` starts a small program of ours.

HOLD pauses the machine. When STOPPED is 1, the SDRAM has all its data, and the machine forgets its cache. So the host
may read and change the memory.

**The boot ROM** needs about 0.7 s for each encrypted block of 51 bytes. Games have up to ten, so they start after about
7 s. The original is faster.

## Using the C64

MEMORY points to 2 MB of the SDRAM here as well:

| From | Content |
|---|---|
| 0x000000 | RAM, 64 KB |
| 0x01A000 | BASIC, 8 KB |
| 0x01D000 | Characters, 4 KB |
| 0x01E000 | KERNAL, 8 KB |
| 0x02D800 | Colour RAM, 1,000 bytes. Only their low 4 bits count |
| 0x02DF00 | The RAM of an EasyFlash, 256 bytes |
| 0x100000 | The cartridge's banks for 0x8000, 8 KB each. A Magic Desk has up to 128, and the others 64 |
| 0x180000 | Its banks for 0xA000 or 0xE000, 64 of 8 KB |

A bank of 4 KB is there twice. What a cartridge does not have is 0xFF. The banks of an Ocean cartridge are in both
places.

- **CART** has the kind of the cartridge, its lines and the number of its banks. That number must be a power of 2.
- **MODE** of the display is 0x000D: twice enlarged, 12-bit colours, from the machine. The picture is 320x240, so it
  has 20 lines of the border at the top and bottom, and none at the sides.
- **INPUT** has joystick 1 in bits 4:0 and joystick 2 in 12:8, each up, down, left, right, fire. Bit 15 is RESTORE.
- **KEYS0** and **KEYS1** have one bit for each key: number 8 x column + row, with the column on port A of the first
  6526 and the row on port B.

In Zephyr, `pano_c64_load()` takes the ROMs and a `.crt` file, and `pano_c64_set_keys()` the keys.
`pano_c64_run_program()` puts a `.prg` file into the memory of the running machine and types RUN. The sample
`sw/zephyr/samples/c64` starts a cartridge of ours that needs no ROMs.

## Using the NES

| From | Content |
|---|---|
| 0x000800 | RAM, 2 KB |
| 0x002000 | RAM for the tables of tiles, 2 KB, or 4 KB for a cartridge with four tables |
| 0x004000 | RAM for patterns, 8 KB, if the cartridge has no ROM for them |
| 0x006000 | RAM of the cartridge, 8 KB |
| 0x100000 | The cartridge's program, up to 512 KB |
| 0x180000 | Its patterns, up to 512 KB |

- **CART** has the board from the list [above](#nes), how the tables of tiles are connected, and the sizes.
- **MODE** of the display is 0x000D, as for the C64. The NES draws the middle 256 of the 320 pixels. The host makes the
  sides of all three picture buffers black.
- **INPUT** has controller 1 in bits 7:0 and controller 2 in 15:8, each A, B, select, start, up, down, left, right.

In Zephyr, `pano_nes_load()` takes a `.nes` file and does all this. The sample `sw/zephyr/samples/nes` starts a cartridge
of ours.

## Using the Master System

| From | Content |
|---|---|
| 0x002000 | RAM, 8 KB |
| 0x004000 | RAM of the picture unit, 16 KB |
| 0x008000 | RAM of the cartridge, 32 KB |
| 0x100000 | The cartridge, up to 1 MB. The rest of its last bank is 0xFF, up to the next power of two and to at least 48 KB |

- **CART** has the model, the kind of banks and their number.
- **MODE** of the display is 0x000D, as for the C64. The Game Gear leaves the sides alone, so the host makes them black.
- **INPUT** has controller 1 in bits 5:0 and controller 2 in 13:8, each up, down, left, right, button 1, button 2. Bit 6
  is Pause, or Start on the Game Gear, and bit 7 Reset.

In Zephyr, `pano_sms_load()` takes the model and a `.sms`, `.gg` or `.sg` file and does all this. The sample
`sw/zephyr/samples/sms` starts a cartridge of ours.

## Using the ZX Spectrum

| From | Content |
|---|---|
| 0x020000 | RAM, 8 banks of 16 KB. A 48K has bank 5 at 0x4000, 2 at 0x8000 and 0 at 0xC000 |
| 0x100000 | ROM 0 of a 128K, 16 KB |
| 0x104000 | ROM 1 of a 128K, or the ROM of a 48K |
| 0x108000 | A program of up to 256 bytes that runs first, if CART says so. The CPU sees it at 0x0000 until it runs something at 0x0100 or higher |
| 0x140000 | The tape, up to 768 KB, in the format that `rtl/machine/zx_tape.sv` describes |

- **CART** bit 0 makes it a 128K, and bit 1 starts it with the program at 0x108000.
- **MODE** of the display is 0x000D, as for the C64.
- **INPUT** has a Kempston joystick in bits 4:0: right, left, down, up, fire. Bit 5 lets the tape run, and bit 6 rewinds
  it while it does not.
- **KEYS0** and **KEYS1** have 8 bits for each half of a row, in the order of the address bits from 8 to 15. Only the low
  5 count, and bit 0 is the outer key.

In Zephyr, `pano_zx_load()` takes the model and the ROM, `pano_zx_set_tape()` a `.tap` or `.tzx` file, and
`pano_zx_set_keys()` the keys. `pano_zx_load_snapshot()` takes a `.sna` or `.z80` file. It writes a program to 0x108000
that sets all registers and then jumps to where the snapshot was made. The sample `sw/zephyr/samples/zx` starts a ROM of
ours.

## Files

| Machine | Files | Not possible without more hardware |
|---|---|---|
| Lynx | `.lnx`, `.lyx`, `.o` | |
| C64 | `.crt`, `.prg`, `.t64` (its first program) | `.tap` needs a tape drive, and `.d64` a disk drive |
| NES | `.nes` | |
| Master System | `.sms`, `.gg`, `.sg` | |
| ZX Spectrum | `.tap`, `.tzx`, `.sna`, `.z80`, `.szx` | |

They can also be in archives, as `fruitjam-emu` reads them: `.zip` with stored or deflated files, `.tar.gz`, `.tgz` and
`.gz`, but not encrypted ones, ZIP64, RAR or 7z. `sw/zephyr/drivers/archive.c` reads the whole archive into the memory,
at most 8 MB, and unpacks it there.

## Playing games

`sw/zephyr/games` is one program for all machines. It finds out which one the FPGA has.

1. Plug in a USB memory stick with FAT or exFAT, and a keyboard or gamepad. Nothing is ever written to the stick.
2. The menu starts in the machine's folder, or at the top if there is none. It shows folders, archives, and the files
   that the machine can use. An archive with one game starts it at once.
3. F12, or Select and Start together on the first gamepad, brings the menu back. The game waits. Esc goes on with it.

| Machine | Folder | ROMs that it needs |
|---|---|---|
| Lynx | `lynx` | |
| C64 | `c64` | `roms/c64/basic.rom`, `kernal.rom` and `chargen.rom`. Most cartridges need them too |
| NES | `nes` | |
| Master System | `sms` | |
| ZX Spectrum | `spectrum` | `roms/spectrum/zx48.rom`, and for a 128K also `zx128-0.rom` and `zx128-1.rom` |

These folders can also be in a folder `emu`, so the memory card of `fruitjam-emu` works as it is.

In the menu:

| Key | Gamepad | |
|---|---|---|
| Up, down, page up and down, a letter | Cross | Select. A letter goes to the next name that starts with it |
| Enter | A | Start a game, or open a folder or archive |
| Backspace | B | The folder above |
| F1 | Y | 48K or 128K for the Spectrum, 60 or 50 Hz for the Master System. It counts from the next start on |
| Esc, F12 | Start | Go on with the game |

In a game, by the first gamepad's buttons. The second gamepad is the second player.

| Machine | Keyboard | Gamepad |
|---|---|---|
| Lynx | Cursor keys, X and Z for A and B, 1 and 2 for the options, Enter for pause | A, B, L, R, Start |
| NES | Cursor keys, X and Z for A and B, Enter for Start, Tab for Select | A, B, Start, Select |
| Master System | Cursor keys, Z and X for 1 and 2, Enter for pause, F2 for reset | A, B, Start |
| C64 | As on the PC, by the signs of a keyboard for the USA. Esc is RUN/STOP, Ctrl the Commodore key, Tab is CTRL, Page Up is RESTORE. The number keys at the right are joystick 2 | Joystick 2, Start for F1, Select for space |
| ZX Spectrum | As on the PC. Shift is Caps Shift, and Ctrl is Symbol Shift. The number keys at the right are a Kempston joystick | Kempston, and a Sinclair joystick for the second one |

- A tape is loaded as on the original, which takes minutes. The program types `LOAD ""` and starts the tape. F11 stops it
  or lets it go on, and F10 rewinds it while it stands.
- A C64 program starts 3 s after the machine, when BASIC is ready.
- Games that save to a battery lose this when another game starts.

## Status

| Part | State |
|---|---|
| 6502 and 65SC02 (`rtl/machine/cpu_65xx.sv`) | Passes all 512,000 recorded instructions, cycle by cycle, and random programs with interrupts |
| Z80 (`rtl/machine/cpu_z80.sv`) | Passes all 160,400 recorded instructions, with every flag and every operation on its bus, and random programs with interrupts |
| Lynx (`rtl/machine/lynx_*.sv`) | Matches the emulator in random programs, alone and with cache and SDRAM, on a free and on a busy memory. Three commercial games also match for 26 s each, with random keys: every picture, all the sound, and the memory at the end |
| Cache, picture buffers, registers, display modes | Work in simulation, from loading a program to its picture at the DAC's pins |
| Size | Fits, and meets the timing with each machine, see [Room](#room) |
| Speed of the Lynx | Typically 1.2 to 1.5 of our clocks for each tick with the SDRAM, and 1.56 are available. The three games need 1.2 to 1.3 on average. Programs with extreme sprites, or hundreds of pictures a second, need more and run slowly |
| C64 (`rtl/machine/c64_*.sv`) | Matches the emulator in random programs, alone and with cache and SDRAM, on a free and on a busy memory. One commercial game matches for 30 s. Its sound matches our model, not the emulator |
| Speed of the C64 | About 16 of our clocks for each cycle with the SDRAM, and 25.4 are available |
| NES (`rtl/machine/nes_*.sv`) | Matches the emulator in random programs for each of the 14 boards, alone and with cache and SDRAM, on a free and on a busy memory. Three commercial games match for 15 s each, with random keys, alone and with cache and SDRAM |
| Games from a memory stick (`sw/zephyr/games`) | Works in simulation with each machine: a user finds a demo with the keyboard, plays it, opens the menu and goes on. |
| Speed of the NES | 9 to 10 of our clocks for each cycle with the SDRAM, and 14.0 are available |
| Master System (`rtl/machine/sms_*.sv`) | Matches the emulator in random programs for each of the four models, alone and with cache and SDRAM, on a free and on a busy memory. Three commercial games match for 15 s each, with random keys, alone and with cache and SDRAM |
| Speed of the Master System | 3.4 to 4 of our clocks for each T-state with the SDRAM, and 7.0 are available |
| ZX Spectrum (`rtl/machine/zx_*.sv`) | Matches the emulator's CPU and sound chip, and our model of the rest, in random programs for a 48K and a 128K, alone and with cache and SDRAM, on a free and on a busy memory. The original ROMs match for 20 s each, with random keys, and the whole emulator has the same registers after each frame. One commercial game loads from its tape |
| Speed of the ZX Spectrum | 3.5 to 3.9 of our clocks for each T-state with the SDRAM, and 7.1 are available |
| Boot ROM | Starts the three games we tried |
| Starting a program from Zephyr | Works in simulation. The NES, the Master System and the ZX Spectrum have only our samples so far. Snapshots of the Spectrum are tested on its core. The C64 only with a cartridge: ROMs and `.prg` files have not been tried with the driver |
| Loading games from a memory stick or over the network, archives, keys | Not started. Zephyr can read files on a memory stick |
| Sound output | Works in simulation. Each machine's sample plays a tone, which arrives at the codec with the right pitch |
