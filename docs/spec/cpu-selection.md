# Choosing the CPU

**Decision: Hazard3.** It is small, uses AHB buses, and runs Zephyr.

The FPGA has 29,504 LUTs, 29,504 flip-flops and 36 block RAMs. The sizes below are Yosys estimates
from before place and route. Clock speeds come from our own timing model and are rougher still.

| CPU core | LUTs | Estimated clock | Verdict |
|---|---|---|---|
| Hazard3, as PanoTune configures it | 3,583 (12%) | about 28 MHz | **Chosen** |
| VexRiscv | | about 48 to 52 MHz | Fastest, but not SystemVerilog and no AHB by default |
| Ibex | | about 23 to 24 MHz | Fits, but slower than Hazard3 |
| VeeR EL2, no tightly coupled memories or instruction cache | 22,267 (75%) | about 14 MHz | Poor fit |
| VeeR EL2, no tightly coupled memories | 23,549 (80%) | about 14 MHz | Poor fit |
| VeeR EL2, cut down, with memories | 25,787 (87%) | about 12 MHz | Poor fit |
| VeeR EL2, matched configuration | about 33,000 (112%) | | Does not fit |
| VeeR EH1 | about 48,000 (163%) | | Does not fit |
| VeeR EH2, one thread | about 58,000 (197%) | | Does not fit |
| VeeR EH2, two threads | about 95,000 (322%) | | Does not fit |

Even with everything removable taken out, EL2 uses three quarters of the chip and runs at about half
the speed of Hazard3. The Pano Logic **G2** has a much larger Spartan-6 and suits EL2 better.

## How EL2 was measured

- Yosys 0.72 with PanoTune's Spartan-3E synthesis settings. These are estimates from before
  place-and-route, for the CPU core only. Caches and tightly coupled memories are not included.
- VeeR EL2 commit `072538a`, converted from SystemVerilog with sv2v 0.0.13.
- The cut-down version removes memory protection, user mode and bit-manipulation instructions,
  and uses the smallest branch predictor, buffers and memories. It might shrink further.
- The default version was too big for the normal mapping step in this Yosys build. A simpler
  method gave 82,618 LUTs. That method read 21 to 23% high on the other two cores, so the table
  shows a corrected figure.
