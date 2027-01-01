<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Optional DE25 adapter

The [DE25 adapter](PCE.sv) accepts a HuCard or System Card in slot 0 and
SuperGrafx in slot 1. It uses the shell's HPS DDR window and a one-track
ISO slot. **Console** is Auto by default and follows the `usa` output of
[pce_cart](../../../cores/fes-pce/rtl/pce_cart.sv). Load the card first and then mount the ISO. Replacing a loaded
card detaches the old disc. A region or SuperGrafx mode change resets the
console. Downloads clear backup RAM. Soft resets preserve it.
It does not yet export saves or implement the FES mixed-disc transport.
The adapter runs its fixed PLL directly from the board clock from power-up.
It depends on the FES shell holding RESET until the host asserts RUN and
the DDR window is granted. A three-stage synchronizer brings that request
into the console clock domain.

## Check the adapter

The combined build uses GPLv3. These tests need the portable tools, Python 3.11+, cc65
and a checkout of [FES](https://github.com/fes-system/fes) for the shared
shell, licence checker and HuCard diagnostic. CI uses FES commit
`28baa00ec944e3856672e487d97d26d8e49cf982`. From the root of fes-pce,
with that checkout next to it, run

```sh
export FES_DIR="$PWD/../fes"
make -C boards/de25nano/pce test
```

The Makefile stages the [portable RTL](../../../cores/fes-pce) with this
board's files under `.build/port`. The FES checkout stays unchanged.
Select individual checks by replacing `test` with one of these targets.

| Target | What it verifies |
| --- | --- |
| `check-fes` | Checks the [licence record](fes/licenses.json), shell interface and PLL plan against the staged QIP. |
| `diagnostic` | Assembles the FES HuCard diagnostic, then checks RGB, stereo and backup RAM across a soft reset in the console simulation. |
| `shell-test` | Runs `check-fes` and drives the real `hps_io` with a simulated DDR port and clock. The test loads a cartridge, switches to a synthetic SuperGrafx System Card, mounts a single-track ISO and checks the guest's readback of four blocks. |

When the list of synthesis sources changes, update [files.qip](files.qip),
regenerate and review the licence record. Keep `FES_DIR` set and run from
the root of fes-pce.

```sh
cd boards/de25nano/pce
make stage
python3 "$FES_DIR/sources/misteross/scripts/port_licenses.py" scan --tree .build/port --project PCE
cp .build/port/fes/licenses.json fes/licenses.json
make check-fes
```

## Diagnostic FPGA build

For an experimental fit, use the [DE25 shell workflow](https://github.com/fes-system/fes/blob/28baa00ec944e3856672e487d97d26d8e49cf982/sources/misteross/boards/de25nano/mister_shell/README.md#building)
from a clean FES checkout with Quartus Pro 26.3. Pass the absolute path of
the checked `.build/port` to `--port` and use `--core-id mister.pce`.
The [PLL model](sim/shell_top.sv) belongs only to simulation.
This path produces a diagnostic candidate. For the DE25 cartridge package
use the [port on the fes branch](https://github.com/fes-system/fes-pce/tree/fes/boards/de25nano/pce)
and core ID `mister.fes-pce`. Its [kit results](../../../fes/tested.toml)
apply only to the listed package.
