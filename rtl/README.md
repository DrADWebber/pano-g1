# RTL

SystemVerilog source, following the [lowRISC style guide](../docs/lowrisc-style/VerilogCodingStyle.md).
The structure, memory map and registers are in the [specification](../docs/spec/README.md).

| Folder | Contents |
|---|---|
| `top/` | Top level and shared types |
| `soc/` | CPU subsystem: buses, RAM, boot ROM, UART, timer, GPIO, SPI, watchdog, Ethernet MAC, copy engine, display |
| `periph/` | VGA, USB and Ethernet wrappers |
| `user/` | `user_ip`, which joins the CPU subsystem to the pins, and the VGA test pattern |
| `prim/` | Synchronizers, clock crossings and FIFO |
| `prim_generic/`, `prim_xilinx_s3e/` | Clock cells, RAM and ROM with matching ports, for simulation and for the FPGA |
| `vendor/hazard3/` | CPU, unmodified; see its [README](vendor/hazard3/README.md) |

## What each wrapper does

| Interface | Provided | Still needed for real use |
|---|---|---|
| VGA | Timing. Your IP gets `x`, `y` and returns a colour one clock later | Nothing |
| USB | 16-bit reads and writes to the ISP1760, with safe timing | Hub setup over I2C and a USB host stack, normally firmware on a CPU |
| Ethernet | Registered MII signals in the PHY's clock domains, for the MAC in `soc/` | A Zephyr driver |

Everything except the MII signals runs on one 25 MHz clock.

The test pattern draws red, green, blue and grey ramps. The blue ramp will also show whether blue bits
1 and 2 are swapped (see [hardware.md](../docs/spec/hardware.md#vga)).

ISE cannot read SystemVerilog. `make synth` converts the design with sv2v and estimates its size with
Yosys. The ISE step is not written yet.
