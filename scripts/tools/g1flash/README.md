# g1flash

Backs up, writes and restores the configuration flash of a Pano Logic G1 over Ethernet.
No JTAG cable or case opening is needed, as long as the G1 runs its **stock
Pano Logic firmware** or this project's [network flash loader](../../../docs/spec/README.md#network-flash-loader).

> **Status:** tested only against simulators, including this project's simulated hardware, and not yet on a real G1. Start with `info` and
> `backup`, which never erase or program the flash. Have a JTAG or SPI programmer before
> your first `write`.

It needs Python 3.8 or later and nothing else.

## Limits to understand first

- **This is one way unless your design helps.** Once your own bitstream is running, the stock
  network protocol is gone. This tool can then only reach the G1 if the design contains a flash writer, as
  this project's does. Otherwise going back needs JTAG or an SPI programmer.
- **The tool checks that a bitstream is intact and built for the right chip. It cannot tell
  whether your design works.** Test it over JTAG first.
- **Never power off during a write.** The G1 has room for only one bitstream.

## Use

```sh
python3 g1flash.py discover --subnet 192.168.1.0/24   # or get the address from your router
python3 g1flash.py info    192.168.1.50
python3 g1flash.py backup  192.168.1.50 stock.bin

python3 g1flash.py check   mydesign.bit               # offline file check
python3 g1flash.py write   192.168.1.50 --bitstream mydesign.bit --dry-run
python3 g1flash.py write   192.168.1.50 --bitstream mydesign.bit

python3 g1flash.py restore 192.168.1.50 stock.bin     # also from this project's loader
```

`write` also accepts `--data OFFSET:FILE` for firmware stored after the bitstream, for example
`--data 0xC0000:firmware.bin`. Keep a copy of `stock.bin` and `stock.bin.json` somewhere safe.

**On WSL2**, plain `discover` finds nothing because broadcasts do not leave the virtual network.
Use `--subnet`, or run the tool with Windows Python.

## If a write fails

**Leave the G1 powered.** It keeps running its old design from memory, so it can still be repaired:

```sh
python3 g1flash.py resume 192.168.1.50
```

To go back instead: `restore <ip> <backup> --discard-pending`.

Ctrl-C during a write finishes the current sector and then stops. The same rules apply.

Exit codes: `0` success, `1` refused or failed with nothing in use changed, `2` bad command
line, `3` **write incomplete, do not power off**.

## How it protects the G1

| Risk | Protection |
|---|---|
| Corrupt, truncated or wrong-chip file | Walks the whole bitstream and checks its chip ID and built-in checksums |
| Bitstream that only starts from JTAG | Refused, based on its startup-clock setting |
| Bad backup | Reads the flash twice and saves only if both match |
| No backup | `write` and `restore` always save one first, in `backups/<mac>/` |
| Flash writing does not work on this unit | Trial erase and write on an unused sector first |
| Lost, repeated or reordered packets | Sequence numbers, resends, then reconnects |
| Bad erase or write | Reads back every sector and retries up to 6 times, then checks the whole flash |
| Crash or lost connection | Saves the final image before the first erase, so `resume` can finish |
| Wrong G1 | Asks for its MAC address and refuses another unit's backup |
| Unnecessary wear and risk | Only rewrites sectors that differ |

## Tests

```sh
python3 test_g1flash.py -v      # in scripts/tools/g1flash
```

The full run takes several minutes one test at a time. `sim_g1.py` simulates the G1's flash and
an unreliable network. Set `G1_BITSTREAMS` to a folder of real `.bit` files to check those too.
The validator has accepted 8 real G1 files and rejected 3 G2 files.

## Not yet confirmed on hardware

- The protocol details, which come from PanoTune's code
- That a G1 answers `discover` when asked directly rather than by broadcast
- How long a full write takes

## Credits and licence

GPL-3.0-or-later; see [LICENSE](LICENSE). The network protocol comes from `panoflash.py` in
[PanoTune](https://github.com/dkgrizzly/panotune) (commit `cff160b`).
