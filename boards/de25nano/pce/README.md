<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Optional DE25 adapter

The [DE25 adapter](../../../PCE.sv) accepts a HuCard or System Card in slot 0 and
SuperGrafx in slot 1. It uses the shell's HPS DDR window and a one-track
ISO slot. Load the card first and then mount the ISO. Replacing a loaded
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
`44dada4b0f50a396f388d9e98b50dae63db03bf0`. From the root of fes-pce,
with that checkout next to it, run

```sh
export FES_DIR="$PWD/../fes"
make -C boards/de25nano/pce test
```

For a cartridge launch, give FogCast a headerless `.pce` image or a
`.sgx` image for SuperGrafx. The shell reads the file name extension to
choose the slot. The pad maps A and B to I and II, Select to Select,
and Start to Run. No game or System Card is distributed with this port.
The package advertises cartridge support only. Save export and CD
launch through the FES library remain open.

Select individual checks by replacing `test` with one of these targets.

| Target | What it verifies |
| --- | --- |
| `check-fes` | Checks the [licence record](../../../fes/licenses.json), shell interface and PLL plan against the root QIP. |
| `diagnostic` | Assembles the FES HuCard diagnostic, then checks RGB, stereo and backup RAM across a soft reset in the console simulation. |
| `shell-test` | Runs `check-fes` and drives the real `hps_io` with a simulated DDR port and clock. The test loads a cartridge, switches to a synthetic SuperGrafx System Card, mounts a single-track ISO and checks the guest's readback of four blocks. |

## Package the checked sources

On the `fes` branch, [files.qip](../../../files.qip) selects the original
RTL directly. After changing its sources, regenerate the record from the
root of fes-pce and review the diff before committing it.

```sh
python3 "$FES_DIR/sources/misteross/scripts/port_licenses.py" scan --tree . --project PCE
make -C boards/de25nano/pce check-fes
```

Check a published `fes` commit with the [standard DE25 port producer](https://github.com/fes-system/fes/blob/main/docs/mister-ports.md).
Set `FES_CACHE_ROOT` to an absolute path for the checkout cache.

```sh
python3 "$FES_DIR/sources/misteross/boards/de25nano/producers/build_mister_port_package.py" \
  --port-core-id mister.fes-pce --port-repo https://github.com/fes-system/fes-pce \
  --port-commit "$(git rev-parse HEAD)" --check-only
```

A full package build runs the producer without `--check-only` through a
Quartus Pro 26.3 lease with the DE25 vendor archive. The producer checks
the shell and [port findings](../../../fes/signoff.toml) and timing.
The [PLL model](sim/shell_top.sv) belongs only to simulation.
Hardware acceptance is specific to the resulting package.
