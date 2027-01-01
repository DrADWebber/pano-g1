# Tools and loading a design

Run `scripts/setup_deps.sh` once, then `source scripts/source_env.sh` in each terminal.

| Tool | Version | For | From |
|---|---|---|---|
| Verilator | 5.054 | Lint and simulation | `setup_deps.sh` |
| cocotb, pyuvm | 2.1.0, 5.0.0 | Python tests | `setup_deps.sh` |
| systemrdl-compiler | 1.33.0 | Register map | `setup_deps.sh` |
| uvm-verilator | pinned commit | SystemVerilog UVM library | `setup_deps.sh` |
| riscv-tests | pinned commit | CPU instruction tests | `setup_deps.sh` |
| Zephyr | 4.5.1 | Operating system | `setup_deps.sh` |
| [Zephyr SDK][sdk] | 1.0.1, `riscv64-zephyr-elf` | Zephyr's compiler | By hand, into `$PANO_DEPS/zephyr-sdk-1.0.1` |
| RISC-V GNU toolchain | 2026.05.06 (GCC 15.2) | Network flash loader, CPU instruction tests | By hand, into `$PANO_DEPS/riscv` |
| [Verible][verible] | v0.0-4318 | Style check | By hand, into `$PANO_DEPS/verible` |
| [sv2v][sv2v] | 0.0.13 | SystemVerilog to Verilog | By hand, into `$PANO_DEPS/sv2v` |
| Yosys, SymbiYosys, Z3 | 0.72, 0.72, 5.5.0 | Size estimates, the simpler formal proofs | `setup_deps.sh` |
| [OSS CAD Suite][oss] | 2026.12.31 | All formal proofs, clock crossings, `riscv-formal` | By hand; set `OSS_CAD_SUITE` to its folder |
| riscv-formal and the CPU's harness | pinned commits | `make riscv-formal` | `setup_deps.sh` |
| slang, ruff, ShellCheck | 12.3.0, 0.17.8, 0.12.0 | Static checks | `setup_deps.sh` |
| Cppcheck | 2.13 | Static check of the loader | `sudo apt install cppcheck` |
| Xilinx ISE, **Linux version** | 14.7 | Place and route, bitstream | By hand; see below |

**Zephyr with the 2026.05.06 compiler:** the public Ubuntu download compiles Zephyr but cannot link it,
because it only includes 64-bit support libraries. Another build of it can work if
`riscv64-unknown-elf-gcc -print-multi-lib` lists an `rv32imc` or `rv32im` entry with `ilp32`. In that case set
`ZEPHYR_TOOLCHAIN_VARIANT=cross-compile` and `CROSS_COMPILE=<path>/riscv64-unknown-elf-`. We have not
tested that. Otherwise use the Zephyr SDK. The CPU instruction tests need no libraries, so they work.

**Environment modules:** if a machine has them, list the ones to load in `scripts/local_env.sh`, which is not part
of the project: `PANO_MODULES="python/3.13 verilator/v5.052"`.

Also needed from the system: Python 3.12 to 3.14, CMake, Ninja, a C++20 compiler and make. cocotb 2.1.0 does not install on
Python 3.15, so use `PANO_PYTHON=python3.14 scripts/setup_deps.sh` there. On Fedora:

```sh
sudo dnf install environment-modules python3.14 cppcheck perl-FindBin perl-vars
```

[sdk]: https://github.com/zephyrproject-rtos/sdk-ng/releases/tag/v1.0.1
[verible]: https://github.com/chipsalliance/verible/releases
[oss]: https://github.com/YosysHQ/oss-cad-suite-build/releases
[sv2v]: https://github.com/zachjs/sv2v/releases

## Getting ISE

Download **Full Installer for Linux** from [AMD's ISE 14.7 page][ise]. AMD requires a login and
an export form, so this step is manual.

| File | Size | MD5 |
|---|---|---|
| `Xilinx_ISE_DS_Lin_14.7_1015_1.tar` | 6.09 GB | `e8065b2ffb411bb74ae32efa475f9817` |

- Do **not** use "ISE 14.7 for Windows 10/11". The pano_hello_g1 author reports that it does not
  support Spartan-3E. Vivado does not support it either.
- ISE is from 2013, so [ise.sh](../../scripts/tools/ise/ise.sh) runs it in a Podman container with an older
  Ubuntu. The installer needs the machine's own desktop, not an SSH session:

  ```sh
  # Unpack the download into ~/ise-installer first
  scripts/tools/ise/ise.sh build      # once
  scripts/tools/ise/ise.sh install    # graphical; install into ~/Xilinx
  scripts/tools/ise/ise.sh licence    # load the licence file from AMD
  scripts/tools/ise/ise.sh map -help  # any ISE command, in the current folder
  ```

  [build.sh](../../scripts/tools/ise/build.sh) then places and routes the netlist from `make synth`, checks the
  timing, and writes a bitstream only if the timing is met.

  Tested so far: ISE installs and accepts our netlist and pin constraints. Placement needs a licence file. The
  free WebPACK one covers this FPGA.
- Build in the Linux file system. Files under `/mnt/c` are usually much slower.

## Loading a design

| Method | Changes flash? | Needs | Use for |
|---|---|---|---|
| JTAG, into the FPGA | No, lost at power-off | JTAG cable, case open | Development |
| JTAG, into flash | Yes | JTAG cable, case open | Permanent install, recovery |
| Ethernet, with [g1flash](../../scripts/tools/g1flash/README.md) | Yes | Stock firmware or our loader | Backup, install, updates |

- **Check the JTAG voltage before connecting.** The FPGA's JTAG runs from 2.5 V. See
  [hardware.md](hardware.md#jtag-header-j8).
- pano_hello_g1 defaults to xc3sprog with a Digilent JTAG-HS2. PanoTune and PanoMac use
  openFPGALoader with a DirtyJTAG cable, although openFPGALoader's public chip list does not
  include this FPGA.
- WSL2 needs [usbipd-win](https://github.com/dorssel/usbipd-win) to see a USB cable.
- **Ethernet flashing is one way** unless the new design has its own network flash writer. Ours does: see the
  [loader](README.md#network-flash-loader).

[ise]: https://www.amd.com/en/support/downloads/adaptive-socs-and-fpgas/legacy-ise/v2012_4---14_7.html
