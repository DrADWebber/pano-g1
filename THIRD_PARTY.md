# Third-party parts

Everything not listed here is © 2026 A D Webber, under the [Apache License, Version 2.0](LICENSE).

## In this repository

| Folder | Origin | Licence |
|---|---|---|
| `rtl/vendor/hazard3` | [Hazard3](https://github.com/Wren6991/Hazard3) by Luke Wren, unmodified. [Details](rtl/vendor/hazard3/README.md) | [Apache 2.0](rtl/vendor/hazard3/LICENSE) |
| `docs/lowrisc-style` | The [lowRISC Verilog style guide](https://github.com/lowRISC/style-guides), unmodified | [CC BY 4.0](docs/lowrisc-style/LICENSE) |
| `scripts/tools/g1flash` | Ours, but its network protocol is based on `panoflash.py` in [PanoTune](https://github.com/dkgrizzly/panotune) | [GPL 3.0 or later](scripts/tools/g1flash/LICENSE) |

`g1flash` is a program of its own. Only the tests use it, and nothing of it goes into the FPGA or the flash.

The recordings in `verification/machine/traces` are of random programs of ours, run in the emulator `fruitjam-emu`, also
© 2026 A D Webber. They contain no games and no original ROMs.

## Needed, but not in this repository

`scripts/setup_deps.sh` and the [tools](docs/spec/tools.md) page say how to get Zephyr, riscv-tests, the SingleStepTests, the
simulators and the rest. Each has its own licence. A flash image that contains Zephyr is subject to Zephyr's licence too, which is
mostly Apache 2.0.
