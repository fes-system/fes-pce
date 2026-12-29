// SPDX-License-Identifier: GPL-2.0-or-later
// Read the public Turbo Tests v1 result page at CPU $2200 in simulation.
#include "Vpce_console.h"
#include "Vpce_console___024root.h"
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <stdexcept>
#include <vector>

struct Test {
    const char *path;
    unsigned groups;
};

static const Test suite[] = {
    {"cpu/bus.pce", 15}, {"cpu/cpu.pce", 22}, {"cpu/interrupts.pce", 22},
    {"cpu/timer.pce", 20}, {"video/dma.pce", 22}, {"video/geometry.pce", 20},
    {"video/raster.pce", 14}, {"video/satb.pce", 18}, {"video/sprites.pce", 22},
    {"video/vce.pce", 16}, {"video/vdc.pce", 15}, {"video/vram.pce", 20},
    {"supergrafx/dual.sgx", 18}, {"supergrafx/vpc.sgx", 12}
};

static unsigned run(const std::filesystem::path &root, const Test &test) {
    auto path = root / test.path;
    std::ifstream input(path, std::ios::binary);
    std::vector<uint8_t> rom(std::istreambuf_iterator<char>{input}, {});
    if (rom.empty() || (rom.size() & (rom.size() - 1)) || rom.size() > 1048576)
        throw std::runtime_error("missing or invalid ROM: " + path.string());

    Vpce_console dut;
    dut.clk = 0;
    dut.ce = 1;
    dut.pad = dut.cd = dut.usa = dut.sector_valid = dut.toc_we = dut.save_we = 0;
    dut.sgx = path.extension() == ".sgx";
    dut.rom_size = rom.size();
    auto *page = &dut.rootp->pce_console__DOT__ram[512];
    bool vsync = false;
    for (unsigned tick = 0; tick < 650000000; ++tick) {
        dut.reset = tick < 4096;
        dut.rom_ready = tick % 17 >= 9;
        dut.eval();
        dut.rom_data = rom.at(dut.rom_addr % rom.size());
        dut.eval();
        dut.clk = 1;
        dut.eval();
        dut.clk = 0;
        dut.eval();
        bool frame = dut.vsync && !vsync;
        vsync = dut.vsync;
        if (!frame || page[9] != 2 || !std::equal(page, page + 8, "TURBOTST")) continue;
        if (page[8] != 1 || page[10] != test.groups || page[13] != dut.sgx)
            throw std::runtime_error("unexpected result header: " + path.string());

        unsigned failed = 0;
        std::printf("%s", test.path);
        for (unsigned group = 0; group < test.groups; ++group) {
            unsigned state = page[16 + 8 * group];
            if (state < 1 || state > 3) throw std::runtime_error("invalid result state");
            if (state != 1) {
                ++failed;
                std::printf(" %u=%s", group + 1, state == 3 ? "SYNC" : "FAIL");
            }
        }
        if (failed != page[11]) throw std::runtime_error("incorrect failure count");
        std::printf(" %u/%u\n", test.groups - failed, test.groups);
        std::fflush(stdout);
        return test.groups - failed;
    }
    throw std::runtime_error("timeout: " + path.string());
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    unsigned passed = 0, total = 0;
    try {
        for (const Test &test : suite) {
            passed += run(argv[1], test);
            total += test.groups;
        }
    } catch (const std::exception &error) {
        std::fprintf(stderr, "%s\n", error.what());
        return 2;
    }
    std::printf("Total %u/%u\n", passed, total);
    return passed == total ? 0 : 1;
}
