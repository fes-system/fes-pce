<!-- SPDX-License-Identifier: GPL-2.0-or-later -->

# PC Engine, TurboGrafx-16, SuperGrafx and CD

[![PC Engine CI](https://github.com/fes-system/fes-pce/actions/workflows/ci.yml/badge.svg?branch=fes)](https://github.com/fes-system/fes-pce/actions/workflows/ci.yml)

This `fes` branch packages the [portable core on main](https://github.com/fes-system/fes-pce/tree/main)
for the FES DE25 shell as **mister.fes-pce**. See the [adapter guide](boards/de25nano/pce/README.md)
for cartridge loading, tests and packaging.

This repository contains a portable SystemVerilog console and its component
chips. The CPU, video, audio, cartridge and CD tests generate their own inputs.
You can build and simulate the console without FES, FPGA vendor tools,
firmware or games.

**GPL-2.0-or-later.** You may use, modify and redistribute this project's
original sources under the [GNU GPL version 2](LICENSE) or any later version,
including [version 3](cores/fes-pce/COPYING.GPL3). They come without
warranty. Keep the notices and supply corresponding source when distributing
compiled versions. The optional FES build links the separate GPL-3.0-or-later
shell and uses GPLv3.

## Build the portable core

Install GNU Make, a C++17 compiler, Python 3, Verilator 5 and Yosys with ABC.
On Debian trixie the packages are `make g++ python3 verilator yosys`.

```sh
git clone -b fes https://github.com/fes-system/fes-pce.git
cd fes-pce
make -C cores/fes-pce test synth
```

The [portable directory](cores/fes-pce) contains the entire standalone
source distribution. See its README for clocks, memory, input and video
interfaces. Synthesis writes `cores/fes-pce/.build/pce_console.json`.
For a source archive containing just that directory, run

```sh
git archive --format=tar.gz --prefix=fes-pce/ -o fes-pce.tar.gz HEAD:cores/fes-pce
```

## Integrate a component

| Component | Guide |
| --- | --- |
| HuC6280 CPU | [Bus protocol, timing and instruction tests](cores/fes-pce/CPU.md) |
| PC Engine and SuperGrafx video | [VDCs, priority, palette and VRAM](cores/fes-pce/VIDEO.md) |
| CD and ADPCM | [Sector interface, track table, DMA and audio](cores/fes-pce/CD.md) |
| Console, PSG, cartridge and ISO | [Ports and host adapters](cores/fes-pce/README.md) |
| Optional DE25 adapter | [FES shell tests and diagnostic build](boards/de25nano/pce/README.md) |

## Status and origin

The DE25 port runs PC Engine and TurboGrafx-16 HuCards (`.pce`) and
SuperGrafx cartridges (`.sgx`). It skips a 512-byte copier header,
corrects US dumps with reversed data bits and picks the US console for cards
that need it. To choose it yourself, set **Console** in the core options. The
[CD adapter](boards/de25nano/pce/README.md#launch-a-cd)
uses a separate PC Engine CD library and a user-supplied System Card.
The DE25 Linux port supports cartridge and CD play. The [kit results](fes/tested.toml)
identify the tested packages. The DE25 tests covered
a SuperGrafx cartridge with directional input and firing, ISO gameplay,
mixed CUE/BIN and CHD audio, and two commercial CDs. One commercial CD
reached the city controls and the other reached its title screen. Game
compatibility varies. Backup RAM lasts until the next download and has no
save export.

The [portable ISO bridge](cores/fes-pce/rtl/pce_iso.sv)
remains independent of the DE25 transport.

The initial RTL comes from the [original FES development branch at
f2dfd3eec](https://github.com/fes-system/fes/tree/f2dfd3eec9ff415731139b555ec98586a35d3a98/sources/misteross/cores/fes-pce).
The component guides cite the hardware references used for this implementation.
No third-party console RTL, game, firmware or disk image is bundled.
