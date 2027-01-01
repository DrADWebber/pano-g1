# Registers

Written by `make registers` from [pano_soc.rdl](pano_soc.rdl). Do not edit by hand.

Bits that are not listed read as zero and ignore writes. Unless noted, a write replaces the
whole field.

## UART

Base address `0x40000000`. 16550 compatible, with registers 4 bytes apart and 16-byte FIFOs. With LCR.DLAB set, offsets 0x00 and 0x04 are the low and high byte of the divisor instead.

| Offset | Register | Bits | Field | Access | Reset | Meaning |
|---|---|---|---|---|---|---|
| `0x00` | RBR: Receive buffer | 7:0 | DATA | read |  | Next received byte. Reading removes it. 0 if there is none. |
| `0x00` | THR: Transmit holding | 7:0 | DATA | write |  | Byte to send. Ignored if the FIFO is full. |
| `0x04` | IER: Interrupt enable | 0 | ERBFI | read, write | 0 | 1 enables the received data and timeout interrupts |
|  |  | 1 | ETBEI | read, write | 0 | 1 enables the transmitter empty interrupt |
|  |  | 2 | ELSI | read, write | 0 | 1 enables the line status interrupt |
|  |  | 3 | EDSSI | read, write | 0 | Stored only; there are no modem pins |
| `0x08` | IIR: Interrupt identification | 3:0 | ID | read | 1 | 1: none, 6: line status, 4: received data, 12: timeout, 2: transmitter empty. Reading it clears the transmitter empty interrupt if that is the one shown. |
|  |  | 7:6 | FIFO | read | 0 | 3 if the FIFOs are on, otherwise 0 |
| `0x08` | FCR: FIFO control | 0 | ENABLE | write |  | 1 turns the FIFOs on. A change empties both. |
|  |  | 1 | RXCLEAR | write | 0 | 1 empties the receive FIFO |
|  |  | 2 | TXCLEAR | write | 0 | 1 empties the transmit FIFO |
|  |  | 7:6 | TRIGGER | write |  | Bytes that raise the received data interrupt: 1, 4, 8 or 14 |
| `0x0C` | LCR: Line control | 1:0 | BITS | read, write | 0 | Data bits, less 5 |
|  |  | 2 | STOP | read, write | 0 | 1: two stop bits |
|  |  | 3 | PEN | read, write | 0 | 1 adds a parity bit |
|  |  | 4 | EVEN | read, write | 0 | 1: even parity, 0: odd |
|  |  | 5 | STICK | read, write | 0 | 1: the parity bit is fixed, at the opposite of EVEN |
|  |  | 6 | BRK | read, write | 0 | 1 holds the output low |
|  |  | 7 | DLAB | read, write | 0 | 1 selects the divisor registers |
| `0x10` | MCR: Modem control | 3:0 | OUTPUTS | read, write | 0 | Stored only |
|  |  | 4 | LOOP | read, write | 0 | 1 connects the transmitter to the receiver, and OUTPUTS to MSR |
| `0x14` | LSR: Line status | 0 | DR | read | 0 | 1: a received byte is waiting |
|  |  | 1 | OE | read | 0 | 1: a byte was lost because the FIFO was full. Reading clears it. |
|  |  | 2 | PE | read | 0 | 1: parity error in the next byte. Reading clears it. |
|  |  | 3 | FE | read | 0 | 1: missing stop bit in the next byte. Reading clears it. |
|  |  | 4 | BI | read | 0 | 1: the next byte is a break. Reading clears it. |
|  |  | 5 | THRE | read | 1 | 1: the transmit FIFO is empty |
|  |  | 6 | TEMT | read | 1 | 1: everything has been sent |
|  |  | 7 | FIFOERR | read | 0 | 1: some byte in the FIFO has an error that has not been read |
| `0x18` | MSR: Modem status | 7:0 | LINES | read | 0xb0 | Reads as ready, because there are no modem pins |
| `0x1C` | SCR: Scratch | 7:0 | DATA | read, write | 0 | Not used by the hardware |
| `0xC0` | DLF: Divisor fraction | 5:0 | FRAC | read, write | 0 | In 64ths. baud = 25 MHz / (16 * (divisor + DLF / 64)) |

## Timer

Base address `0x40001000`. The standard RISC-V machine timer. It counts every clock, at 25 MHz. The interrupt is high while mtime >= mtimecmp.

| Offset | Register | Bits | Field | Access | Reset | Meaning |
|---|---|---|---|---|---|---|
| `0x00` | MTIME: Time, low half | 31:0 | VALUE | read, write |  |  |
| `0x04` | MTIMEH: Time, high half | 31:0 | VALUE | read, write | 0 |  |
| `0x08` | MTIMECMP: Compare, low half | 31:0 | VALUE | read, write | 0xffffffff |  |
| `0x0C` | MTIMECMPH: Compare, high half | 31:0 | VALUE | read, write | 0xffffffff |  |

## GPIO

Base address `0x40002000`. A subset of the Xilinx AXI GPIO. Directions are fixed.

| Offset | Register | Bits | Field | Access | Reset | Meaning |
|---|---|---|---|---|---|---|
| `0x00` | DATA: Outputs | 0 | RED | read, write | 0 | 1 lights the red LED |
|  |  | 1 | GREEN | read, write | 0 | 1 lights the green LED |
|  |  | 2 | BLUE | read, write | 0 | 1 lights the blue LED |
| `0x08` | DATA2: Inputs | 0 | BUTTON | read |  | 1 while the front button is pressed |

## SPI controller

Base address `0x40003000`. OpenCores Simple SPI layout, with registers 4 bytes apart and 4-byte FIFOs. No interrupt.

| Offset | Register | Bits | Field | Access | Reset | Meaning |
|---|---|---|---|---|---|---|
| `0x00` | SPCR: Control | 1:0 | SPR | read, write | 0 | Clock divider, low part |
|  |  | 2 | CPHA | read, write | 0 | Clock phase: 0 samples on the first edge, 1 on the second |
|  |  | 3 | CPOL | read, write | 0 | Level of the idle clock |
|  |  | 4 | MSTR | read | 1 | Always 1: controller |
|  |  | 6 | SPE | read, write | 0 | 1 turns the controller on. 0 stops it and empties the FIFOs. |
| `0x04` | SPSR: Status | 0 | RFEMPTY | read | 1 | 1: read FIFO empty |
|  |  | 1 | RFFULL | read | 0 | 1: read FIFO full |
|  |  | 2 | WFEMPTY | read | 1 | 1: write FIFO empty |
|  |  | 3 | WFFULL | read | 0 | 1: write FIFO full |
|  |  | 6 | WCOL | read, write 1 to clear | 0 | 1: a write to SPDR was lost because the FIFO was full |
|  |  | 7 | SPIF | read, write 1 to clear | 0 | 1: a byte has been transferred |
| `0x08` | SPDR: Data | 7:0 | DATA | read, write |  | Write to send a byte. Read to take a received byte. |
| `0x0C` | SPER: Extension | 1:0 | SPRE | read, write | 0 | Clock divider, high part. SPI clock = 25 MHz divided by, for {SPRE, SPR} = 0 to 11: 2, 4, 16, 32, 8, 64, 128, 256, 512, 1024, 2048, 4096. |
| `0x10` | SPSS: Chip select | 0 | SS | read, write | 0 | 1 selects the flash |

## Watchdog

Base address `0x40004000`. Xilinx AXI Timebase Watchdog layout. It runs while either enable is 1. The first expiry sets WDS and the second resets the CPU subsystem, so the timeout is 2^(WIDTH + 1) clocks.

| Offset | Register | Bits | Field | Access | Reset | Meaning |
|---|---|---|---|---|---|---|
| `0x00` | TWCSR0: Control and status 0 | 0 | EWDT2 | read | 0 | Copy of TWCSR1.EWDT2 |
|  |  | 1 | EWDT1 | read, write | 0 | First enable: 1 runs the watchdog |
|  |  | 2 | WDS | read, write 1 to clear | 0 | 1: expired once. Writing 1 clears it and restarts the count. |
|  |  | 3 | WRS | read, write 1 to clear | 0 | 1: the watchdog caused the last reset. Only power-on also clears it. |
| `0x04` | TWCSR1: Control and status 1 | 0 | EWDT2 | read, write | 0 | Second enable: 1 runs the watchdog |
| `0x08` | TBR: Timer | 31:0 | COUNT | read | 0 | Current count; 0 while stopped |
| `0x0C` | MWR: Width | 4:0 | WIDTH | read, write | 0x1f | The count expires after 2^WIDTH clocks |

## Ethernet MAC

Base address `0x40005000`. 10/100, full duplex, with two receive buffers and one transmit buffer. Change MACLO, MACHI or PROMISC only while RXEN is 0, and allow a frame time for a frame in progress to end.

| Offset | Register | Bits | Field | Access | Reset | Meaning |
|---|---|---|---|---|---|---|
| `0x00` | CTRL: Control | 0 | RXEN | read, write | 0 | 1 receives frames |
|  |  | 1 | PROMISC | read, write | 0 | 1 accepts every destination address |
|  |  | 2 | RXIE | read, write | 0 | 1 enables the interrupt while a received frame is waiting |
|  |  | 3 | TXIE | read, write | 0 | 1 enables the interrupt while the transmitter is idle |
| `0x04` | STATUS: Status | 0 | LEDN | read |  | Level of the PHY's LED 0 pin: 0 while the link is up, but it blinks with traffic. Read the link from the PHY over MDIO instead. |
|  |  | 1 | PHYREADY | read |  | 1: the PHY is out of reset |
|  |  | 2 | RXVALID | read | 0 | 1: a received frame is waiting |
|  |  | 3 | TXBUSY | read | 0 | 1: a frame is being sent |
|  |  | 4 | RXINDEX | read | 0 | Which receive buffer holds the waiting frame |
|  |  | 5 | PHYINT | read |  | 1: the PHY requests attention |
| `0x08` | RXLEN: Received length | 10:0 | LENGTH | read | 0 | Bytes in the waiting frame, without its check sequence |
| `0x0C` | RXFREE: Free receive buffer | 31:0 | ANY | write |  | Writing anything frees the waiting frame's buffer. No effect if there is none. |
| `0x10` | TXLEN: Transmit length | 10:0 | LENGTH | read, write | 0 | Writing sends that many bytes, 14 to 1514. Ignored while TXBUSY is 1. |
| `0x14` | MACLO: Address, last four bytes | 31:0 | BYTES | read, write | 0 | The first of the four is in bits 31:24 |
| `0x18` | MACHI: Address, first two bytes | 15:0 | BYTES | read, write | 0 | The first is in bits 15:8 |
| `0x1C` | MDIO: PHY management pins | 0 | MDC | read, write | 0 | Level of MDC |
|  |  | 1 | OUT | read, write | 0 | Level to drive on MDIO |
|  |  | 2 | OE | read, write | 0 | 1 drives MDIO, 0 releases it |
|  |  | 3 | IN | read |  | Level on the MDIO pin |
| `0x20` | RXBAD: Damaged frames | 15:0 | COUNT | read | 0 | Counts frames with a wrong checksum, a wrong size or an error signal. Wraps. |
| `0x24` | RXDROP: Lost frames | 15:0 | COUNT | read | 0 | Counts good frames lost because both buffers were full. Wraps. |

## Ethernet receive buffers

Base address `0x40006000`. Read only. Buffer 0 is at 0x000 and buffer 1 at 0x800. A frame starts at byte 2 of its buffer.

## Ethernet transmit buffer

Base address `0x40007000`. Write only, in whole words. A frame starts at byte 2.

## Copy engine

Base address `0x40008000`. Copies or fills rectangles in the SDRAM, and moves frames between the SDRAM and the Ethernet buffers. The registers ignore writes while BUSY is 1, except for STATUS.

| Offset | Register | Bits | Field | Access | Reset | Meaning |
|---|---|---|---|---|---|---|
| `0x00` | SRC: Source | 31:0 | ADDR | write |  | Address of the first byte, in the SDRAM or the Ethernet receive buffers |
| `0x04` | DST: Destination | 31:0 | ADDR | write |  | Address of the first byte, in the SDRAM or the Ethernet transmit buffer |
| `0x08` | SIZE: Size | 15:0 | WIDTH | write |  | Bytes in each row |
|  |  | 31:16 | ROWS | write |  | Number of rows, which each run uses up. 1 for a simple copy. |
| `0x0C` | STRIDE: Stride | 15:0 | SRC | write |  | Bytes from one source row to the next, signed |
|  |  | 31:16 | DST | write |  | The same for the destination |
| `0x10` | FILL: Fill pattern | 31:0 | WORD | write |  | Goes to word addresses, whatever the first address is |
| `0x14` | CTRL: Control | 0 | COPY | write | 0 | 1 starts a copy |
|  |  | 1 | FILL | write | 0 | 1 starts a fill |
|  |  | 2 | IE | write | 0 | 1 enables the interrupt when DONE is 1 |
|  |  | 3 | CLEAR | write | 0 | 1 clears SUM first |
| `0x18` | STATUS: Status | 0 | BUSY | read | 0 | 1: at work |
|  |  | 1 | DONE | read, write 1 to clear | 0 | 1: finished, and the CPU sees the new data. Writing anything to this register clears it. |
| `0x1C` | SUM: Sum | 31:0 | TOTAL | read | 0 | Sum of the little-endian 16-bit words that went from or to an Ethernet buffer, for checksums. Bytes outside the copy count as 0. |

## Display

Base address `0x40009000`. Shows a picture of 640x480 bytes from the SDRAM, row by row without gaps. A palette turns each byte into a colour. EN and BASE take effect at the end of a frame. Without EN, the monitor shows the test picture.

| Offset | Register | Bits | Field | Access | Reset | Meaning |
|---|---|---|---|---|---|---|
| `0x00` | CTRL: Control | 0 | EN | read, write | 0 | 1 shows the picture |
|  |  | 1 | IE | read, write | 0 | 1 enables the interrupt when ENDED is 1 |
| `0x04` | BASE: Picture | 24:7 | BASE | read, write | 0 | Address of the picture, bits 24:7. It must be a multiple of 128. |
| `0x08` | STATUS: Status | 0 | ENDED | read, write 1 to clear | 0 | 1: a frame has ended. What was in EN and BASE before that is now in use. |
|  |  | 1 | LATE | read, write 1 to clear | 0 | 1: the memory was too slow, and the rest of a frame was wrong |
|  |  | 31:16 | FRAMES | read | 0 | Counts frames, whether or not EN is 1 |
| `0x0C` | MODE: Mode | 1:0 | SCALE | read, write | 0 | Enlarges the picture: 0 not at all, 1 twice, 2 four times |
|  |  | 2 | RGB | read, write | 0 | 1: pixels of 16 bits, 0x0RGB, that do not use the palette |
|  |  | 3 | FOLLOW | read, write | 0 | 1: shows the picture of the emulated machine, and not BASE |
|  |  | 15:8 | BORDER | read, write | 0 | Black lines at the top, and as many at the bottom. The rest must be a multiple of the enlargement. |

## Display palette

Base address `0x40009400`. Write only, in whole words of 0x00RRGGBB. One colour for each value of a pixel.

## Emulated machine

Base address `0x4000A000`. Only in designs with a machine; see machines.md. Without one, everything reads as 0. The machine stops without RUN or with HOLD. It then writes its data to the SDRAM, and STOPPED becomes 1. Without RUN it also goes back to its reset.

| Offset | Register | Bits | Field | Access | Reset | Meaning |
|---|---|---|---|---|---|---|
| `0x00` | CTRL: Control | 0 | RUN | read, write | 0 | 1 lets the machine run |
|  |  | 1 | HOLD | read, write | 0 | 1 stops it between two cycles of its CPU |
|  |  | 2 | FAST | read, write | 0 | 1: as fast as the memory allows |
| `0x04` | MEMORY: Memory | 24:21 | BASE | read, write | 0 | Address of the machine's memory, bits 24:21. It must be a multiple of 2 MB. |
| `0x08` | PICTURE: Picture buffers | 24:20 | BASE | read, write | 0 | Address of three buffers of 256 KB, bits 24:20. It must be a multiple of 1 MB. |
| `0x0C` | INPUT: Input | 15:0 | KEYS | read, write | 0 | What the player holds down. Its meaning depends on the machine; see machines.md. |
| `0x10` | CART: Cartridge | 15:0 | CART | read, write | 0 | Lynx: 3:0 and 7:4 are the address bits of a page in banks 0 and 1, 8 to 11, or 0 for no bank. C64: 2:0 kind, 0 none, 1 plain, 2 Ocean, 3 Fun Play, 4 Magic Desk, 5 EasyFlash; 3 and 4 its lines EXROM and GAME; 14:8 number of banks - 1. NES: 3:0 board, 5:4 tables of tiles, 0 one below the other, 1 side by side, 2 four, 6 pattern RAM, 9:7 and 13:10 size of the program and of the patterns, as powers of 2 in 8 KB and in 1 KB. Master System: 1:0 model, 0 with 60 Hz, 1 with 50 Hz, 2 Game Gear, 3 SG-1000; 3:2 banks, 0 Sega, 1 Codemasters, 2 none, 4 then RAM from 0x8000, 10:5 number of 16 KB banks - 1. ZX Spectrum: 0 a 128K, 1 start with the program at 0x108000. |
| `0x14` | STATUS: Status | 0 | STOPPED | read |  | 1: the machine stands still, and all its data is in the SDRAM |
|  |  | 1 | LATE | read, write 1 to clear | 0 | 1: the memory was so slow that the machine lost time |
|  |  | 15:8 | KIND | read | 1 | 0 none, 1 Atari Lynx, 2 Commodore 64, 3 NES, 4 Sega Master System, 5 ZX Spectrum |
|  |  | 31:16 | PICTURES | read | 0 | Counts the machine's pictures |
| `0x18` | TIME: Time | 31:0 | TICKS | read | 0 | Clocks of the original since the start. Lynx: 16 MHz. C64: 985,248 Hz. NES: 1,789,773 Hz. Master System: 3,579,545 Hz, or 3,546,893 Hz with 50 Hz. ZX Spectrum: 3,500,000 Hz, or 3,546,900 Hz for a 128K. |
| `0x1C` | ACCESS: Access | 15:0 | ADDR | read, write | 0 | Address |
|  |  | 23:16 | DATA | read, write | 0 | To write, or what was read |
|  |  | 24 | WE | write | 0 | 1 writes, 0 reads |
|  |  | 31 | BUSY | read | 0 | 1: not done yet |
| `0x20` | KEYS0: Keyboard, first half | 31:0 | KEYS | read, write | 0 | 1 for a key that is down. C64: 8 bits for each column of its keyboard, from column 0. ZX Spectrum: 8 bits for each half of a row, of which 5 count. |
| `0x24` | KEYS1: Keyboard, second half | 31:0 | KEYS | read, write | 0 | Columns 4 to 7 |

## Sound

Base address `0x4000B000`. Plays 48,828 samples a second (25 MHz / 512) through the WM8750 codec, with a buffer of 512. A filter removes what does not change. Without PLAY, the buffer is empty and the codec gets silence.

| Offset | Register | Bits | Field | Access | Reset | Meaning |
|---|---|---|---|---|---|---|
| `0x00` | CTRL: Control | 0 | PLAY | read, write | 0 | 1 plays |
|  |  | 1 | MACHINE | read, write | 0 | 1: the samples come from the emulated machine, and not from DATA. A change empties the buffer. |
|  |  | 2 | IE | read, write | 0 | 1 enables the interrupt while there is room for 256 samples. Only for samples from DATA. |
| `0x04` | STATUS: Status | 9:0 | LEVEL | read | 0 | Samples in the buffer |
|  |  | 16 | EMPTY | read, write 1 to clear | 0 | 1: the buffer ran empty |
| `0x08` | DATA: Data | 15:0 | LEFT | write | 0 | Left, signed |
|  |  | 31:16 | RIGHT | write | 0 | Right, signed |
| `0x0C` | I2C: Codec control lines | 0 | SCL | read, write | 1 | 0 pulls SCL low, 1 lets it go |
|  |  | 1 | SDA | read, write | 1 | The same for SDA |
|  |  | 8 | SCL_IN | read |  | SCL as it is |
|  |  | 9 | SDA_IN | read |  | SDA as it is |

## USB

Base address `0x4000C000`. Reaches the ISP1760 USB host controller, through its bus of 16 bits, and the control lines of the hub behind it.

| Offset | Register | Bits | Field | Access | Reset | Meaning |
|---|---|---|---|---|---|---|
| `0x00` | CTRL: Control | 0 | IE | read, write | 0 | 1 enables the interrupt |
|  |  | 8 | READY | read |  | 1: the chip is out of reset. Before that, DATA does nothing. |
|  |  | 9 | IRQ | read |  | 1: the chip asks for an interrupt |
| `0x04` | ADDR: Address | 17:2 | ADDR | read, write | 0 | Address, in units of 4 bytes |
| `0x08` | DATA: Data | 31:0 | DATA | read, write |  |  |
| `0x0C` | I2C: Hub control lines | 0 | SCL | read, write | 1 | 0 pulls SCL low, 1 lets it go |
|  |  | 1 | SDA | read, write | 1 | The same for SDA |
|  |  | 8 | SCL_IN | read |  | SCL as it is |
|  |  | 9 | SDA_IN | read |  | SDA as it is |
