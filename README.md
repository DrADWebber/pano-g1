# Pano Logic G1 custom hardware

Turning a first-generation Pano Logic zero client, the one with a VGA port, into our own computer:
a RISC-V CPU and peripherals on the box's FPGA, running [Zephyr](https://zephyrproject.org).

An image can also hold one of five machines in hardware beside the CPU: an Atari Lynx, Commodore 64, NES, Master System or
ZX Spectrum. Their games come from a USB memory stick, and are not part of this project.

**Status:** everything works in simulation: the CPU and its peripherals run Zephyr, and a loader in the
FPGA can rewrite the G1's flash over Ethernet. Nothing has run on a real G1 yet. See
[what must happen first](docs/spec/README.md#updating-a-g1).

| Document | Contents |
|---|---|
| [Specification](docs/spec/README.md) | What we are building: requirements, structure, programming, timing |
| [Registers](docs/spec/registers.md) | Every register |
| [Machines](docs/spec/machines.md) | The five machines, and how to build and use them |
| [Hardware](docs/spec/hardware.md) | The G1's components, pins and quirks |
| [CPU choice](docs/spec/cpu-selection.md) | Why Hazard3, and how others compare |
| [Tools](docs/spec/tools.md) | Versions, ISE, and loading a design |
| [Plan](docs/spec/plan.md) | What is proposed, and not built yet |
| [Verification plan](docs/vplan/README.md), [status](docs/vplan/STATUS.md) | How it is tested, and the latest results |

## Quick start

On Linux or WSL2:

```sh
scripts/setup_deps.sh            # once; a few tools must be fetched by hand, see Tools
source scripts/source_env.sh     # in each terminal
make zephyr-hello                # boot Zephyr on the simulated CPU
make loader-net                  # try the network flash loader on a simulated G1
make regress                     # run every check, which takes a few hours
make help
```

## Folders

| Folder | Contents |
|---|---|
| `rtl/` | [Design source](rtl/README.md) |
| `verification/` | Tests, assertions and testbenches |
| `sw/loader/` | Network flash loader, stored in the FPGA's boot ROM |
| `sw/zephyr/` | Zephyr board support and sample programs |
| `scripts/` | Environment setup, `verification/` and `tools/` |
| `scripts/tools/g1flash/` | [Backs up and writes the G1's flash over Ethernet](scripts/tools/g1flash/README.md) |
| `filelist/`, `constraints/` | Source lists, FPGA pins and clocks |
| `docs/` | Specification, verification plan, lowRISC style guide |

## What works on the G1

| Feature | Status | Best reference | Effort to reuse |
|---|---|---|---|
| SDRAM (32 MB) | Working | [PanoTune][panotune], [pano_hello_g1][hello] | Low |
| VGA | Working | PanoTune (text), [PanoMac][panomac] (graphics up to 800x600) | Low |
| Audio out | Working | PanoTune, PanoMac, [panog1_opl3][opl3] | Low |
| Audio in | **Partial** | PanoTune reads samples, but only to detect headphones | Medium |
| USB host | Working: keyboards, mice, flash drives | PanoTune, PanoMac, [pano_z80][z80] | High without their firmware |
| Ethernet 10/100 | Working, with TCP/IP | PanoTune, PanoMac | Medium |

**Audio in:** the codec's recording line reaches the FPGA, and PanoTune already receives samples
from it. Missing pieces are a buffer into memory, the codec's input settings, and finding out
which jack feeds which input.

**USB:** the hardware side is a simple bus interface. Most of the work is the host software.

**Their licence:** PanoTune and PanoMac are GPLv3. Code reused from them brings those terms along. Only `g1flash` does so.

## Next steps

1. [ ] Back up the stock flash with `g1flash.py backup`. This changes nothing on the G1.
2. [x] Add Ethernet, the SPI flash controller and the network flash loader.
3. [x] Test `g1flash` against the simulated hardware.
4. [x] Install ISE in a build container, then build and check timing.
5. [ ] Get a 3.3 V SPI flash programmer as a safety net, or [make one](docs/spec/plan.md#spi-programmer).
6. [ ] Write our bitstream to the G1 with `g1flash`.
7. [x] Write a Zephyr driver for the Ethernet MAC.

Everything else that is proposed is in the [plan](docs/spec/plan.md).

## Licence

© 2026 A D Webber, licensed under the [Apache License, Version 2.0](LICENSE). Every source file says so at its start, and
`make docs-check` checks that. The documents carry no line of their own, and this section covers them.

These parts have other terms, listed in [THIRD_PARTY.md](THIRD_PARTY.md): `scripts/tools/g1flash` is under the GPL 3.0 or
later, `rtl/vendor/hazard3` belongs to its author, and `docs/lowrisc-style` to lowRISC.

The project contains no games and no ROMs of the original machines. All names of products belong to their owners, who have
nothing to do with this project.

## Sources

- [tomverbeure/panologic](https://github.com/tomverbeure/panologic): original reverse engineering
- [dkgrizzly/panotune][panotune], [dkgrizzly/panomac][panomac]
- [skiphansen/pano_hello_g1][hello], [pano_z80][z80], [panog1_opl3][opl3],
  [pano_progfpga](https://github.com/skiphansen/pano_progfpga)
- [chipsalliance/Cores-VeeR-EL2](https://github.com/chipsalliance/Cores-VeeR-EL2)
- [Wren6991/Hazard3](https://github.com/Wren6991/Hazard3)

[panotune]: https://github.com/dkgrizzly/panotune
[panomac]: https://github.com/dkgrizzly/panomac
[hello]: https://github.com/skiphansen/pano_hello_g1
[z80]: https://github.com/skiphansen/pano_z80
[opl3]: https://github.com/skiphansen/panog1_opl3
