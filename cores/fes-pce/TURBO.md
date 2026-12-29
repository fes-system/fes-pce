<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Turbo Tests

[Turbo Tests 1.1.2](https://github.com/drhelius/Turbo-Tests/releases/tag/1.1.2)
has 14 scored cartridges. A group passes when all its checks pass. A suite
passes only with every group green. A SYNC row counts as failed. Record the
three visual cartridges and the CD separately. Use locally supplied media.

## Reproduce the cartridge table

Extract the release locally. Set `TURBO_DIR` to the directory containing
`cpu`, `video` and `supergrafx`. Run through the Verilator queue on a
shared FES host. For example, from `sources/misteross` with a local core tree:

```sh
python3 scripts/verilator_jobs.py run --stay --label pce-turbo --jobs 2 --cap-minutes 45 -- \
  make -C "$PCE_ROOT/cores/fes-pce" turbo TURBO_DIR="$TURBO_DIR"
```

The optional target runs the 14 scored ROMs with the cartridge waits below.
Read the per-ROM lines for one-based FAIL and SYNC rows. The runner returns
0 for all groups passing, 1 for failed groups and 2 for an invalid input,
timeout or malformed report. Make reports a failed recipe for either nonzero
exit. Keep the ROMs outside the repository. The default tests need no media.

## Cartridge results

The published baseline used DE25 port `95db428`. Geometry used portable
`09498b3` and DE25 port `5b7e903`. IRQ used portable `087995a`.
The geometry kit ran package
`b5f078cfc2246bfa818d57547364b390d73e40e94510ca21c2fa3089948164b0`.
All 17 cartridges launched and the kit returned to its verified baseline.
Simulation reads the ROM result table. DE25 counts use the green and red
markers on raw 256 × 224 final frames. Failed rows are one-based.

| ROM | Published DE25 | Geometry sim | Geometry DE25 | IRQ sim | Failed DE25 rows |
|---|---:|---:|---:|---:|---|
| cpu/bus.pce | 14/15 | 15/15 | 15/15 | 15/15 | — |
| cpu/cpu.pce | 9/22 | 22/22 | 10/22 | 22/22 | 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 22 |
| cpu/interrupts.pce | 12/22 | 16/22 | 15/22 | 22/22 | 2, 13, 18, 19, 20, 21, 22 |
| cpu/timer.pce | 6/20 | 20/20 | 7/20 | 20/20 | 1, 2, 3, 4, 6, 7, 8, 10, 11, 12, 14, 16, 18 |
| supergrafx/dual.sgx | 3/18 | 16/18 | 3/18 | 16/18 | 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 15, 16, 17, 18 |
| supergrafx/vpc.sgx | 9/12 | 12/12 | 11/12 | 12/12 | 10 |
| video/dma.pce | 7/22 | 13/22 | 8/22 | 13/22 | 7, 8, 9, 10, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22 |
| video/geometry.pce | 0/20 | 20/20 | 0/20 | 20/20 | 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20 |
| video/raster.pce | 0/14 | 14/14 | 1/14 | 14/14 | 1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14 |
| video/satb.pce | 6/18 | 14/18 | 6/18 | 14/18 | 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 |
| video/sprites.pce | 14/22 | 19/22 | 17/22 | 19/22 | 16, 17, 18, 19, 20 |
| video/vce.pce | 7/16 | 16/16 | 7/16 | 16/16 | 7, 8, 9, 10, 11, 12, 13, 14, 16 |
| video/vdc.pce | 10/15 | 15/15 | 11/15 | 15/15 | 11, 12, 14, 15 |
| video/vram.pce | 0/20 | 17/20 | 0/20 | 17/20 | 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20 |
| Total | 97/256 | 229/256 | 111/256 | 235/256 | |

## Cartridge waits

The DE25 geometry screen reported SYNC in every group. To reproduce the
timing discrepancy in simulation, drive the master enable high and hold
ROM ready low for the first nine clocks of each 17-clock period, including
during reset. Read the result table when the ROM finishes. This is a
synthetic stall pattern. The board uses a cache and shared DDR.

| ROM | IRQ with waits | With cartridge hold |
|---|---:|---:|
| Timer | 3/20 | 20/20 |
| Interrupts | 10/22 | 22/22 |
| Raster | 1/14 | 14/14 |
| Geometry | 0/20 | 20/20 |

The portable regression in `sim/console_test.cpp` holds the reset vector
fetch for 256 clocks. The diagnostic also measures PSG periods and colour
bars over complete emulated frames while injecting waits. Run
`make -C cores/fes-pce test` and the DE25 adapter test with its diagnostic
image. Record physical results from the exact fitted package separately.

## Visual and disc checks

On DE25 `5b7e903`, the static picture still showed red indicators and
the SuperGrafx visual capture contained just 16 lines. One map frame is
insufficient to check every map. All three need separate visual checks.

The CD summary showed **8/55** in the DE25 geometry run and in the
portable cartridge-hold simulation. Both used a locally supplied Japanese
System Card 3.0. The DE25 test cue omitted INDEX 02/03 and FLAGS PRE to
fit the importer. The simulation passed track starts and sector data to
the core. This leaves subindex and pre-emphasis coverage open.
