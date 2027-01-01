<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Optional DE25 adapter

The [DE25 adapter](../../../PCE.sv) accepts a HuCard or System Card in
file slot 0 and SuperGrafx in file slot 1. It uses the shell's HPS DDR
window for the card and the read-only S0 slot for a CD-ROM. A region or
SuperGrafx mode change resets the console. Downloads clear backup RAM.
Soft resets preserve it. There is no save export. **Console** is Auto by
default and follows the `usa` output of
[pce_cart](../../../cores/fes-pce/rtl/pce_cart.sv).

## Launch a CD

Use a FogCast host and DE25 kit software with PC Engine CD support. Configure
a `pcecd` library and set `firmware.pce_cd_system_card` to your own 256 KiB
System Card. Scan the library, select a disc, then press Run at the System
Card prompt. The library accepts a single Mode 1 ISO with 2048-byte sectors,
a CUE sheet with raw BIN or IMG tracks and standalone CD CHD images.
Extract archives first. The card and any files named by the sheet must
be available to FogCast. The normal cartridge importer remains for HuCards.

## Disc interface

The host loads the System Card under reset, mounts the disc and releases
reset. On a replacement, stop the previous host worker and reset the shell
to end outstanding SD transactions. Soft resets re-read the directory.
The [disc reader](../../../rtl/pce_sd_disc.sv) holds the guest clock enable
low until it has loaded the track table. It accepts only ordered, complete
bursts of 16-bit words under ACK. Data and audio alternate between two RAM
banks. As one sector streams out, the reader can fetch the next one.
Even a one-sector read can cause one extra burst, bounded by leadout.
Audio needs a full 2352-byte fill even if a 2048-byte read cached the
same LBA.

* ISO has one data track starting at LBA 0. Read four 512-byte blocks
  starting at `4 * LBA`.
* PCD is the runtime's virtual SD view of a verified FESPCD2 stream.
  Its size is `512 + 4096 * sector_count` bytes. Block zero holds a
  little-endian 32-bit directory. Word zero stores the track count in
  bits 31–24 and the exclusive leadout in bits 20–0. Words 1–99 store
  the index-1 LBA in bits 20–0 and the data flag in bit 31.
  Bits 30–24 count that track's additional Q position records. Words
  100–127 store up to 28 records in track order. Bit 31 is PRE, bits
  30–24 hold the binary index, and bits 20–0 hold its starting LBA.
  Emit each as the host's track 126/127 pair after its ordinary track.
  A zero count preserves the previous track-only directory.
* Each PCD sector starts at block `1 + 8 * LBA`. Fetch four blocks for
  2048 data bytes or five for 2352 audio bytes. Ignore the final 208 bytes
  of audio padding. CD-DA samples are signed little-endian stereo at
  44.1 kHz. The host supplies silence in pregaps. The runtime and host must both support indexed CUE
  sheets to transport the extra positions. The drive reports the PRE bit
  in Q. It does not apply audio de-emphasis. See [CD limitations](../../../cores/fes-pce/CD.md#fidelity-and-references).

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

For a cartridge launch, give FogCast a `.pce` image or a
`.sgx` image for SuperGrafx. The shell reads the file name extension to
choose the slot. The pad maps A and B to I and II, Select to Select,
and Start to Run. No game or System Card is distributed with this port.
The package advertises only cartridge extensions to the single-file importer.

Select individual checks by replacing `test` with one of these targets.

| Target | What it verifies |
| --- | --- |
| `check-fes` | Checks the [licence record](../../../fes/licenses.json), shell interface and PLL plan against the root QIP. |
| `diagnostic` | Assembles the FES HuCard diagnostic, then checks RGB, stereo and backup RAM across a soft reset in the console simulation. |
| `shell-test` | Runs `check-fes` and drives the real `hps_io` with a simulated DDR port and clock. The test loads a cartridge, switches to a synthetic SuperGrafx System Card, mounts a single-track ISO and checks the guest's readback from both ISO and a second-track PCD data sector. |
| `disc-test` | Tests 99 tracks, malformed replies, soft reset, audio backpressure, data and audio read-ahead and leadout bounds. |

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
Hardware acceptance is specific to the resulting package. The [kit results](../../../fes/tested.toml)
apply only to the listed package.
