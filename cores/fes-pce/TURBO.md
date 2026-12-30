<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# Turbo Tests

[Turbo Tests 1.1.2](https://github.com/drhelius/Turbo-Tests/releases/tag/1.1.2)
has 14 scored cartridges. A group passes when all its checks pass. A suite
passes only with every group green. A SYNC row counts as failed. Record the
three visual cartridges and the CD separately. Use locally supplied media.

## DATA / LATE BYTE

The board simulation connects the console to the DE25 SD reader.
It delays acknowledgement of every four-block data burst by 42,955
master ticks (about 2 ms at 21.47727 MHz). This models SD latency.
The test disc independently pauses the CPU before byte 2046.

Port `01c705f` reproduced the kit failure in group 40, check 09
(`00` normal intervals, minimum `04`). The earlier console-only model
delivered data immediately and missed it. Starting the next data read
in the other RAM bank while the current sector streams out passed all
12 checks. The simulated pickup deadline is unchanged.

Adapter `6a2c3ab` (DE25 pin `6816194`) passed **55/55 CD groups**
and **771/771 checks** in the delayed simulation using the same cue
sheet, disc and System Card as the D9 run below. The baseline trace
recorded the failure in group 40 and was interrupted
during group 46, so it has no full-suite score.

The fresh cartridge sweep passed **256/256 groups** across the 14 scored
ROMs in simulation. The three visual ROMs are unscored.

### DE25 disc result

DE25-461 passed **55/55 CD groups** with package
`54f9077c22671145cd64f928a3714b0784b4c69f7606103290bcf19df76b6fba`.
The raw 256 × 224 screen changed from 05/01 to 06/00 for DATA and
from 54/01 to 55/00 overall (pass/fail). All other category totals
matched the earlier D9 run. The kit reports groups, while simulation
also reports individual checks. No optional Arcade Card was present.

The fit used FES `5f6eb89`, the CD host and runtime `ecaa325`
and the original cue sheet. Timing admission passed with zero
unreviewed rule failures. The raw PPM files `wait-59`, `04` and `07`
had SHA-256 `9e99562e511c5d996a90c1ed92f1ffa063b9e058ad10038ca4aeffb0172594eb`.

### DE25 cartridges and restore

The same package passed **256/256 groups** across 14 scored cartridges
on DE25-461. All three visual cartridges launched and remain unscored.
Each scored group had a green marker and no red marker on its raw frame.

The CD and cartridge sweeps had separate FIFO claims. The CD run used
the managed cue reader, and cartridges used the kit baseline. Both
returned to the menu with their original package list and software,
an unchanged boot ID and **21/21 restore checks** passing in each run.

## CD rerun after the D9 fix

Portable `b1f63cc` (merged as `f635f9d`) passed **55/55 CD groups and
771/771 checks** in simulation. Every group returned state 1 with zero
failures, including the three former drive errors (44–46). The test used the original
11-track cue with INDEX 02/03 and FLAGS PRE, the extended position
records and the Japanese System Card 3.0.

The directed CD bench changes the playback endpoint after two bytes
of a stereo frame at LBA 9001. It checks that the drive holds the same
request for 4,295 clocks, accepts the remaining two bytes and plays the
complete frame after the hold. It also checks the case where a sample
is due immediately after the command. These checks are separate from
the 55 disc groups.

The 14 scored cartridges passed **256/256 groups** in both simulation
and on DE25-CBL using port `01c705f`. The kit launched all 17 ROMs.
The three visual cartridges are unscored. The cartridge run used the
baseline software and the CD run used the managed cue reader. Each
pool claim ended at the menu with the original packages and software,
21/21 restore checks passed and an unchanged boot ID.

DE25-CBL passed **54/55 CD groups** using the same
disc and System Card. All seven CD audio groups passed. The one failure
was **DATA / LATE BYTE**, check 09 (got `00`, expected `04`). The test
pauses for 2 ms before byte 2046 and expects at least four of the next
six sectors to arrive on time. Simulation passed this group.

| CD result | Simulation | DE25 |
|---|---:|---:|
| Registers | 5/5 | 5/5 |
| ADPCM memory | 9/9 | 9/9 |
| ADPCM playback | 10/10 | 10/10 |
| ADPCM transfer | 4/4 | 4/4 |
| Commands | 6/6 | 6/6 |
| Data | 6/6 | 5/6 |
| CD audio | 7/7 | 7/7 |
| Sound and subcode | 8/8 | 8/8 |
| Total | 55/55 | 54/55 |

FES `5f6eb89` used managed CD software `ecaa325` and package
`55c40fcd7191cd2179d302a03b1df815d6881a2d4e16da9ca624df20391d1330`.
Raw 256 × 224 summary captures 04 and 07 have SHA-256
`b5e63f9610051244ae30bf81aa08021a60d130a9f26983832c9d5e01f68f0a55`.
The failure screen at capture `wait-59` has SHA-256
`9902dbd6159191550d243c48e7bf3b0c865db924618b82e0aaf9fb62471f6b87`.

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

## DE25 follow-up

**235 of 256 cartridge groups passed on DE25**. Geometry improved from
0/20 to 20/20 and raster from 1/14 to 14/14 after the cartridge hold.
All 79 CPU groups passed. The kit and simulation agreed on every failed
row. Three visual tests and the CD use different acceptance criteria.

Only complete kit runs with a verified menu and baseline restore enter
the table. The first interrupted cartridge-hold attempt is excluded.
The repeat on DE25 461 passed all 21 restore checks with the same boot ID.


Port `ed8de5b` ran package `c376677c9ff49dca57d9c4d200d45a4fc2f15a1e459ae7885c8988fbc4856bbd`. All 17 launches and baseline restore verified.
Port `284a274` ran package `a45811c7f5df31e6820766f3ce5d0b7b7601e6b497531ffd6c6e2131b5225bbc`. All 17 launches and baseline restore verified.

| ROM | IRQ kit | Cartridge hold kit | Failed rows on cartridge hold |
|---|---:|---:|---|
| cpu/bus.pce | 15/15 | 15/15 | — |
| cpu/cpu.pce | 10/22 | 22/22 | — |
| cpu/interrupts.pce | 18/22 | 22/22 | — |
| cpu/timer.pce | 7/20 | 20/20 | — |
| supergrafx/dual.sgx | 3/18 | 16/18 | 10, 13 |
| supergrafx/vpc.sgx | 11/12 | 12/12 | — |
| video/dma.pce | 8/22 | 13/22 | 10, 13, 14, 15, 17, 18, 20, 21, 22 |
| video/geometry.pce | 0/20 | 20/20 | — |
| video/raster.pce | 1/14 | 14/14 | — |
| video/satb.pce | 6/18 | 14/18 | 10, 11, 14, 16 |
| video/sprites.pce | 17/22 | 19/22 | 17, 19, 20 |
| video/vce.pce | 7/16 | 16/16 | — |
| video/vdc.pce | 11/15 | 15/15 | — |
| video/vram.pce | 0/20 | 17/20 | 14, 15, 19 |
| Total | 114/256 | 235/256 | |

## Fast raster and CD controller

Portable `1ba8667` passed **256/256** in the queued Verilator run
on all 14 scored cartridges. Sprite collision timing, group 17 of
the sprite ROM, passed along with the 512-dot display latch and SATB
transfer checks. DE25 port `52fb785` contains the same portable tree.

On DE25-461, FES `5f6eb89` loaded package
`e064706b5e09a6cf8110eb712368f0c33d250b91820f6166ae9160e8009a408d`.
All 17 cartridges launched. The 14 scored raw 256 × 224 final frames
matched simulation. The menu returned, the boot ID stayed the same and
all 21 restore checks passed. The map ROM showed page 5. The SuperGrafx
visual frame was only 32 × 1. All three visual ROMs remain unscored.

| ROM | Simulation | DE25 |
|---|---:|---:|
| cpu/bus.pce | 15/15 | 15/15 |
| cpu/cpu.pce | 22/22 | 22/22 |
| cpu/interrupts.pce | 22/22 | 22/22 |
| cpu/timer.pce | 20/20 | 20/20 |
| supergrafx/dual.sgx | 18/18 | 18/18 |
| supergrafx/vpc.sgx | 12/12 | 12/12 |
| video/dma.pce | 22/22 | 22/22 |
| video/geometry.pce | 20/20 | 20/20 |
| video/raster.pce | 14/14 | 14/14 |
| video/satb.pce | 18/18 | 18/18 |
| video/sprites.pce | 22/22 | 22/22 |
| video/vce.pce | 16/16 | 16/16 |
| video/vdc.pce | 15/15 | 15/15 |
| video/vram.pce | 20/20 | 20/20 |
| Total | 256/256 | 256/256 |

### CD diagnostic

The locally supplied test disc and Japanese System Card 3.0 ran in
console simulation using a multi-track table and raw sectors. Each
number below is a one-based CD group. The result reader recorded
all 55 entries. State 2 means a failed check. State 5 means the drive
returned an error before the test could start. Both count against the total.

| Result | Simulation | Groups |
|---|---:|---|
| Pass | 37 | 1–24, 26–31, 35–38, 41, 51–52 |
| Fail | 15 | 25, 32–34, 39–40, 42–43, 47–50, 53–55 |
| CD audio drive errors | 3 | 44–46 |

The DE25 CD rerun on `52fb785` used the same admitted package and
the local System Card and test cue described below. The raw 256 × 224
summary at capture 59 showed **37 pass, 18 fail**, up from **8/55**.
It reported no Arcade Card. Those optional tests are outside the 55.
The three drive errors count in the six CD audio failures in simulation.
The kit summary only reports totals
by category. Individual failing IDs above come from simulation.

| DE25 CD category | Pass | Fail |
|---|---:|---:|
| Registers | 5 | 0 |
| ADPCM memory | 9 | 0 |
| ADPCM playback | 10 | 0 |
| ADPCM transfer | 3 | 1 |
| Commands | 3 | 3 |
| Data | 4 | 2 |
| CD audio | 1 | 6 |
| Sound and subcode | 2 | 6 |
| Total | 37 | 18 |

**DE25 CD repeat.** The pool assigned DE25-CBL for an independent run
of the same package and disc. Its summary matched **37/55**. Both raw
captures at sample 59 have SHA-256
`1dd9b1bed0352a733e7ab9ae8d3df26d115fb966e092bac27d7e391a759db349`.
The repeat returned to the menu with all 21 restore checks passing
and the boot ID unchanged. That build had 18 non-passes.

The first run on DE25-461 remains diagnostic. Its package list and
menu returned with an unchanged boot ID, but the software bundle differed
from baseline (`after_bundle`, 20/21 checks passed). The pool later
recorded a verified baseline recovery for that kit.

The DE25 ISO adapter exposes one data track. Raw-sector simulation and
kit results therefore have different media coverage. The CD score and
three visual cartridges are separate from the 256 cartridge groups.

## VDC arbitration

Portable `5650d2f` ran the 14 scored cartridges with the queued
`make turbo` target. The diagnostic run preceding the DESR write-enable fix
measured 585 CPU cycles in sprite group 17, check 6
against 579 expected at the fastest dot clock. That group failed on this earlier revision.

DE25 port `34bdfe9` on FES `5f6eb89` ran package
`9e554b6f9ef45402cba82a4f73c5309676adaa39f00803e8acb7071a438be92d`.
All 17 cartridges launched. The 14 scored ROMs matched simulation row for
row on raw 256 × 224 frames. Sprite group 17 was the only red row.
All 21 restore checks passed with the original boot ID.

| ROM | Simulation | DE25 |
|---|---:|---:|
| cpu/bus.pce | 15/15 | 15/15 |
| cpu/cpu.pce | 22/22 | 22/22 |
| cpu/interrupts.pce | 22/22 | 22/22 |
| cpu/timer.pce | 20/20 | 20/20 |
| supergrafx/dual.sgx | 18/18 | 18/18 |
| supergrafx/vpc.sgx | 12/12 | 12/12 |
| video/dma.pce | 22/22 | 22/22 |
| video/geometry.pce | 20/20 | 20/20 |
| video/raster.pce | 14/14 | 14/14 |
| video/satb.pce | 18/18 | 18/18 |
| video/sprites.pce | 21/22 | 21/22 |
| video/vce.pce | 16/16 | 16/16 |
| video/vdc.pce | 15/15 | 15/15 |
| video/vram.pce | 20/20 | 20/20 |
| Total | 255/256 | 255/256 |

## Visual and disc checks

On `34bdfe9`, the map cartridge showed page 5 and the SuperGrafx visual
capture was only 256 × 19. The three visual ROMs remain unscored.


On DE25 `284a274`, visual rows 1, 3, 4 and 6 still showed red.
The SuperGrafx visual test returned a 32 × 1 capture. The map ROM
displayed page 6. Check all pages before marking it passed.

The CD summary showed **8/55** in the DE25 geometry run and in the
portable cartridge-hold simulation. Both used a locally supplied Japanese
System Card 3.0. The DE25 test cue omitted INDEX 02/03 and FLAGS PRE to
fit the importer. The simulation passed track starts and sector data to
the core. This leaves subindex and pre-emphasis coverage open.
