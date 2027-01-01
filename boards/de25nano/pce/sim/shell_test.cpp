// SPDX-License-Identifier: GPL-2.0-or-later
// Drive the real shell hps_io file protocol and model an arbitrated DDR port.
#include "Vshell_top.h"
#include "disc_program.h"
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <stdexcept>
#include <vector>

static void check(bool result, const char *why) {
    if (!result) throw std::runtime_error(why);
}

int main(int argc, char **argv) {
    check(argc == 2, "need FES backup diagnostic");
    std::ifstream input(argv[1], std::ios::binary);
    std::vector<uint8_t> image((std::istreambuf_iterator<char>(input)), {});
    check(image.size() == 32768, "need a 32 KiB ROM");
    std::vector<uint8_t> ram(image.size());
    std::vector<uint8_t> save(2048);
    Vshell_top d;
    d.clk = d.strobe = d.host_word = d.file_io = d.user_io = 0;
    unsigned cycle = 0, pending = 0, reads = 0, writes = 0;
    uint64_t word = 0;
    auto step = [&]() {
        check(++cycle < 8500000, "shell timeout");
        d.dd_busy = (cycle % 23 < 6);
        d.dd_valid = pending && !--pending;
        d.dd_read = word;
        d.eval();
        if (d.save_wr) save.at(d.save_addr) = d.save_data;
        if (!d.dd_busy && (d.dd_rd || d.dd_wr)) {
            const unsigned pos = (d.dd_addr - 0x06000000u) * 8;
            check(!pending && pos < ram.size() && d.dd_rd != d.dd_wr, "invalid DDR transaction");
            if (d.dd_wr) {
                for (int b = 0; b < 8; ++b)
                    if ((d.dd_be >> b) & 1) ram[pos+b] = uint8_t(d.dd_write >> (8*b));
                ++writes;
            } else {
                word = 0;
                for (int b = 0; b < 8; ++b) word |= uint64_t(ram[pos+b]) << (8*b);
                pending = 13;
                ++reads;
            }
        }
        d.clk = 1;
        d.eval();
        d.clk = 0;
        d.eval();
    };
    auto send = [&](unsigned value) {
        while (d.wait_io) step();
        d.host_word = value;
        d.strobe = 1;
        step();
        d.strobe = 0;
        for (int i = 0; i < 5; ++i) step();
    };
    auto end = [&]() {
        while (d.wait_io) step();
        d.file_io = d.user_io = 0;
        for (int i = 0; i < 5; ++i) step();
    };
    d.reset = 1; d.eval();
    end();
    d.reset = 0;
    end();
    auto load = [&](const std::vector<uint8_t>& rom, int slot) {
        d.file_io = 1; send(0x55); send(slot); end();
        d.file_io = 1; send(0x53); send(1); end();
        d.file_io = 1;
        send(0x54);
        for (unsigned i = 0; i < rom.size(); i += 2)
            send(rom[i] | (rom[i+1] << 8));
        end();
        d.file_io = 1; send(0x53); send(0); end();
    };
    load(image, 0);
    check(writes == image.size()/2 && ram == image, "DDR download mismatch");
    d.user_io = 1; send(2); send(0x10); end();
    constexpr unsigned frame = 2 * 1365 * 262;
    unsigned red = 0, green = 0, blue = 0, events = 0;
    for (unsigned i = 0; i < frame*5; ++i) {
        int16_t prev = d.audio_l;
        step();
        if (i < frame*4) continue;
        if (prev < 0 && int16_t(d.audio_l) > 0) ++events;
        check(d.audio_l == d.audio_r, "shell stereo routing");
        if (d.pixel_ce && d.de) {
            red += d.red == 255 && !d.green && !d.blue;
            green += d.green == 255 && !d.red && !d.blue;
            blue += d.blue == 255 && !d.red && !d.green;
        }
    }
    std::printf("hps_io + DDR model: %u writes, %u reads, RGB %u/%u/%u, %u periods\n",
                writes,reads,red,green,blue,events);
    check(red == 3072 && green == 3072 && blue == 3072, "wrong shell pixels");
    check(events == 8 || events == 9, "wrong shell audio");

    // A shell execution reset must quiesce the guest and invalidate the
    // loaded image. Releasing it alone must not restart the old program.
    d.reset = 1;
    for (unsigned i = 0; i < 32; ++i) step();
    unsigned previous = reads;
    for (int held : {1,0}) {
        d.reset = held;
        for (unsigned i = 0; i < 4096; ++i) {
            step();
            check(!d.dd_rd && !d.dd_wr && reads == previous, "stale DDR access after RESET");
        }
    }

    auto expect_read = [&](unsigned lba, unsigned count) {
        for (;;) {
            d.user_io = 1; send(0x16);
            const unsigned status = d.host_reply;
            send(0); send(0);
            unsigned block = d.host_reply;
            send(0);
            block |= unsigned(d.host_reply) << 16;
            end();
            if (!(status & 1)) continue;
            check(status == (0x8081 | ((count - 1) << 9)), "wrong SD burst size or slot");
            check(block == lba, "wrong disc block");
            return;
        }
    };
    for (bool mixed : {false,true}) {
        // Replace the card, then mount a 200-sector ISO or a three-track
        // image with data on track 2. Both run the same guest READ(6).
        load(disc_program(), 1);
        unsigned size = mixed ? 512 + 200*4096 : 200*2048;
        d.user_io = 1; send(0x1d); send(size & 0xffff); send(size >> 16); send(0); send(0); end();
        d.user_io = 1; send(0x1c); send(0x81); end();
        save.assign(2048, 0);
        if (mixed) {
            expect_read(0, 1);
            d.user_io = 1; send(0x17);
            for (unsigned word = 0; word < 128; ++word) {
                unsigned entry = word == 0 ? 0x030000c8 : word == 2 ? 0x80000007 :
                                 word == 3 ? 100 : 0;
                send(entry & 0xffff); send(entry >> 16);
            }
            end();
        }
        expect_read(mixed ? 57 : 28, 4);
        d.user_io = 1; send(0x17);
        for (int i = 0; i < 2048; i += 2)
            send(uint8_t(i*17+3) | (uint8_t(i*17+20) << 8));
        end();
        // The SD slot fetches one sector ahead even for a single-sector
        // READ. Finish that transfer before replacing the medium.
        expect_read(mixed ? 65 : 32, 4);
        d.user_io = 1; send(0x17);
        for (int i = 0; i < 1024; ++i) send(0xbeef);
        end();
        while (save[11] != 0x5a) step();
        check(save[6] == 3 && save[7] == 242 && save[1] == 0x55, "disc or SGX mismatch");
    }
    std::puts("hps_io + DDR model: SGX reload, ISO and mixed disc mounts, TOC and READ(6) passed");

    // Auto picks the console from the card. The option overrides it.
    auto console = [&](unsigned choice) {
        d.user_io = 1; send(0x1e); send(choice << 3); end();
        for (int i = 0; i < 32; ++i) step();
        return bool(d.usa);
    };
    load(image, 0);
    check(!console(0) && !console(1) && console(2), "wrong console for an unlocked card");
    static const uint8_t lock[5] = {0xad,0x00,0x10,0x29,0x40};
    std::copy(lock, lock + 5, image.begin() + 0x7001);
    load(image, 0);
    check(console(0) && !console(1) && console(2), "wrong console for a US card");
    std::puts("hps_io + DDR model: console follows the card and the option");
}
