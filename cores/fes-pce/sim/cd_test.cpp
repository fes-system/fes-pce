// SPDX-License-Identifier: GPL-2.0-or-later
// Host-side bus and media transaction tests. No firmware or disc files.
#include "Vpce_cd.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <initializer_list>

namespace {
Vpce_cd cd;
uint64_t cycles = 0;
uint8_t enables = 0;

#define CHECK(test) do { if (!(test)) { \
    std::fprintf(stderr, "cd_test:%d at clock %llu: %s\n", __LINE__, \
                 static_cast<unsigned long long>(cycles), #test); std::exit(1); \
} } while (false)

void tick(unsigned count = 1) {
    for (unsigned i = 0; i < count; ++i) {
        cd.clk = 0;
        cd.eval();
        cd.clk = 1;
        cd.eval();
        ++cycles;
    }
}

void write_reg(unsigned address, uint8_t data) {
    cd.sel = cd.we = 1;
    cd.addr = address;
    cd.wdata = data;
    tick();
    cd.sel = cd.we = 0;
    cd.eval();
}

uint8_t read_reg(unsigned address) {
    cd.sel = 1;
    cd.addr = address;
    cd.eval();
    const uint8_t data = cd.rdata;
    tick();
    cd.sel = 0;
    cd.eval();
    return data;
}

uint8_t phase() {
    cd.addr = 0;
    cd.eval();
    return cd.rdata & 0xf8;
}

void wait_phase(uint8_t wanted, unsigned limit = 500) {
    for (unsigned i = 0; i < limit && phase() != wanted; ++i) tick();
    if (phase() != wanted) std::fprintf(stderr, "phase %02x expected %02x\n", phase(), wanted);
    CHECK(phase() == wanted);
}

void mask(uint8_t data) {
    enables = data;
    write_reg(2, data);
}

void ack() {
    CHECK(phase() & 0x40);
    write_reg(2, enables | 0x80);
    CHECK(!(phase() & 0x40));
    // Rewriting the same level is not a second transaction.
    write_reg(2, enables | 0x80);
    write_reg(2, enables);
}

void command(std::initializer_list<uint8_t> bytes) {
    CHECK(phase() == 0 || phase() == 0x80);
    write_reg(0, 0x81);
    for (auto byte : bytes) {
        CHECK(phase() == 0xd0);
        write_reg(1, byte);
        ack();
    }
}

void finish(uint8_t expected = 0) {
    wait_phase(0xd8, 440000);
    CHECK(read_reg(1) == expected);
    ack();
    CHECK(phase() == 0xf8);
    CHECK(read_reg(1) == 0);
    ack();
    CHECK(phase() == 0);
}

void reply(std::initializer_list<uint8_t> bytes) {
    wait_phase(0xc8);
    for (auto byte : bytes) {
        CHECK(phase() == 0xc8);
        CHECK(read_reg(1) == byte);
        CHECK(read_reg(1) == byte);
        ack();
    }
    finish();
}

void track(unsigned number, unsigned start, bool data) {
    cd.toc_we = 1;
    cd.toc_track = number;
    cd.toc_lba = start;
    cd.toc_data = data;
    tick();
    cd.toc_we = 0;
    cd.eval();
}

void registers_and_toc() {
    CHECK(!cd.bram_enable && !cd.irq && !cd.request);
    write_reg(7, 0x75);
    CHECK(!cd.bram_enable);
    write_reg(7, 0x80);
    CHECK(cd.bram_enable);
    CHECK(read_reg(0x103) == 0xff && cd.bram_enable);
    CHECK((read_reg(3) & 2) == 0 && !cd.bram_enable);
    CHECK((read_reg(3) & 2) == 0);
    CHECK(read_reg(0xc5) == 0x55 && read_reg(0xc6) == 0xaa);
    cd.usa = 1;
    CHECK(read_reg(0xc5) == 0xaa && read_reg(0xc6) == 0x55);
    cd.usa = 0;
    command({0,0,0,0,0,0}); // no media
    finish(2);
    command({3,0,0,0,18,0});
    reply({0x70,0,2,0,0,0,0,2,0,0x0b});

    track(0, 90000, false);
    track(1, 0, true);
    track(2, 9000, false);
    track(3, 15000, false);
    track(4, 20000, true);
    command({0,0,0,0,0,0});
    finish();
    command({0xde,0,0,0,0,0,0,0,0,0});
    reply({1,4,0,0});
    command({0xde,1,0,0,0,0,0,0,0,0});
    reply({0x20,0x02,0,0});
    command({0xde,2,1,0,0,0,0,0,0,0});
    reply({0,2,0,4});
    command({0xde,1,0,0,0,0,0,0,0,0});
    reply({0x20,0x02,0,0}); // data flag from the preceding track must clear
    command({0xde,2,3,0,0,0,0,0,0,0});
    reply({3,0x22,0,0});
    command({0xde,2,0xaa,0,0,0,0,0,0,0});
    finish(2); // leadout belongs to directory mode 1
    command({3,0,0,0,10,0});
    reply({0x70,0,5,0,0,0,0,2,0,0x21});
    command({0xde,2,5,0,0,0,0,0,0,0});
    finish(2);
    command({3,0,0,0,3,0});
    reply({0x70,0,5});
    command({3,0,0,0,3,0});
    reply({0x70,0,0});
    command({8,1,0x5f,0x8f,2,0}); // crosses lead-out
    CHECK(!cd.request);
    finish(2);
    command({8,0,0x23,0x28,1,0}); // data read on an audio track
    wait_phase(0xd8, 440000);
    CHECK(!cd.request);
    finish(2);
    command({3,0,0,0,13,0});
    reply({0x70,0,5,0,0,0,0,2,0,0x64});
    command({0x1f,0,0,0,0,0});
    finish(2);
}

uint8_t payload(unsigned offset) {
    return static_cast<uint8_t>(offset * 37 + (offset >> 8) * 11 + 0x17);
}

void wait_request() {
    for (int i = 0; i < 114000 && !cd.request; ++i) tick();
    CHECK(cd.request);
}

void feed(unsigned lba) {
    wait_request();
    for (unsigned i = 0; i < 2048; ++i) {
        CHECK(cd.request && !cd.audio_sector && cd.sector_ready);
        CHECK(cd.lba == lba && phase() == 0x88);
        if (i % 23 == 0) {
            cd.sector_valid = 0;
            tick(7);
        }
        cd.sector_valid = 1;
        cd.sector_data = payload(i);
        tick();
    }
    CHECK(!cd.sector_ready && !cd.request && phase() == 0x88);
    cd.sector_valid = 0;
}

void subcode_clock() {
    // The subcode bus runs with a quiet drive. Reading the request flags
    // must not consume a byte, even with IRQ2 enabled.
    mask(0x10);
    read_reg(7);
    CHECK(!cd.irq);
    unsigned long long last = cycles;
    for (int i = 0; i < 100; ++i) {
        while (!cd.irq && cycles - last < 3000) tick();
        CHECK(cd.irq);
        if (i) CHECK(cycles - last >= 2921 && cycles - last <= 2923);
        last = cycles;
        CHECK(read_reg(3) & 16);
        CHECK(cd.irq);
        auto byte = read_reg(7);
        CHECK(!cd.irq && read_reg(7) == byte);
        if (byte == 0x1f) {
            tick(2922);
            CHECK(read_reg(7) == 0xfd);
            mask(0);
            return;
        }
    }
    CHECK(false);
}

void read_sectors() {
    mask(0x60);
    command({8,0xe1,0x23,0x45,2,0});
    CHECK(phase() == 0x80);
    wait_request();
    cd.ce = 0;
    feed(0x12345);
    tick();
    CHECK(phase() == 0xc8 && cd.irq);
    CHECK((read_reg(3) & 0x60) == 0x40);
    mask(0x20);
    CHECK(!cd.irq);
    mask(0x60);
    CHECK(cd.irq);
    CHECK(read_reg(1) == payload(0));
    ack();
    cd.ce = 1;
    const auto start = cycles;
    for (unsigned i = 1; i < 2048; ++i)
        CHECK(read_reg(8) == payload(i));
    CHECK(!cd.irq);
    feed(0x12346);
    wait_phase(0xc8, 290000);
    CHECK(cycles - start == 286364);
    CHECK(cd.irq);
    for (unsigned i = 0; i < 2048; ++i)
        CHECK(read_reg(8) == payload(i));
    CHECK((read_reg(3) & 0x60) == 0x20 && cd.irq);
    finish();
    CHECK(!cd.irq && !cd.request);

    // A missed read window delays the next sector without dropping it.
    command({8,0,0,1,2,0});
    feed(1);
    wait_phase(0xc8);
    tick(260000);
    for (unsigned i = 0; i < 2048; ++i) CHECK(read_reg(8) == payload(i));
    feed(2);
    tick(290000);
    CHECK(phase() == 0x88);
    wait_phase(0xc8, 5500000);
    for (unsigned i = 0; i < 2048; ++i) CHECK(read_reg(8) == payload(i));
    finish();

    command({8,0,0,0,0,0}); // 256 sectors, abort mid-sector
    wait_request();
    cd.sector_valid = 1;
    tick(43);
    write_reg(4, 2);
    cd.sector_valid = 0;
    CHECK(!cd.request && !cd.sector_ready && !cd.irq);
    write_reg(0, 0x81);
    CHECK(phase() == 0);
    write_reg(4, 0);
    command({0,0,0,0,0,0});
    finish();
}

void adpcm_latch(unsigned value, uint8_t control) {
    write_reg(8, value & 255);
    write_reg(9, value >> 8);
    write_reg(13, control);
    if (control == 3) write_reg(13, 2); // select the address on the falling write hold
    if (control == 12) write_reg(13, 8); // release hold before clearing address select
    write_reg(13, 0);
}

void adpcm() {
    write_reg(11, 1);
    CHECK(read_reg(11) & 1);
    tick(530);
    CHECK(!(read_reg(11) & 1));
    mask(0x20);
    adpcm_latch(0xff00, 3);
    command({8,0,0,4,1,0});
    write_reg(11, 2);
    feed(4);
    wait_phase(0xd8, 160000); // 4096 memory slots at 576 kHz
    CHECK((read_reg(11) & 3) == 2 && cd.irq);
    CHECK(read_reg(12) & 4); // the drive can finish before RAM accepts the low half
    tick(75);
    CHECK(!(read_reg(12) & 4));
    write_reg(11, 0);
    finish();
    adpcm_latch(0xff00, 12);
    read_reg(10); // dummy read
    CHECK(read_reg(12) & 0x80);
    tick(114);
    CHECK(!(read_reg(12) & 0x80));
    for (unsigned i = 0; i < 2048; ++i) {
        auto got = read_reg(10);
        if (got != payload(i)) std::fprintf(stderr, "ADPCM byte %u read %02x expected %02x\n", i, got, payload(i));
        CHECK(got == payload(i));
        tick(114);
    }

    // Wrap across the top of RAM. Both nibbles must finish before the
    // CPU can queue another byte. Reset preserves the samples.
    adpcm_latch(0xffff, 3);
    write_reg(10, 0x17);
    CHECK(read_reg(12) & 4);
    tick(75);
    CHECK(!(read_reg(12) & 4));
    write_reg(10, 0xf0);
    tick(75);
    write_reg(13, 0x80);
    write_reg(13, 0);
    adpcm_latch(0xffff, 12);
    adpcm_latch(2, 16);
    mask(0x04);
    write_reg(14, 15);
    write_reg(13, 0x60);
    CHECK(!cd.irq);
    cd.ce = 0;
    tick(4000);
    CHECK(cd.audio_l == 0 && cd.audio_r == 0);
    cd.ce = 1;
    for (int i = 0; i < 11000 && !(read_reg(12) & 8); ++i) tick();
    CHECK(read_reg(12) & 8);
    CHECK(!cd.irq);
    for (int value : {96, 576, -432, -288}) {
        tick(670);
        CHECK(static_cast<int16_t>(cd.audio_l) == value && cd.audio_l == cd.audio_r);
        CHECK((read_reg(3) & 12) == 4 && cd.irq);
    }
    mask(8);
    CHECK(!cd.irq);
    tick(672);
    CHECK(cd.irq && (read_reg(3) & 12) == 12);
    CHECK((read_reg(12) & 9) == 9);
    tick(1700);
    CHECK(cd.audio_l == 0 && (read_reg(12) & 9) == 1);
    CHECK(cd.irq);
    adpcm_latch(0, 16);
    CHECK(!cd.irq);
    write_reg(13, 0x60);
    tick(1400);
    CHECK(cd.irq); // zero reaches the end on the first nibble
    write_reg(13, 0);
    tick(1900);

    // High-index predictor and output clamps at half the maximum rate.
    adpcm_latch(0, 3);
    for (int i = 0; i < 12; ++i) {
        write_reg(10, i < 6 ? 0x77 : 0xff);
        tick(75);
    }
    adpcm_latch(0, 12);
    adpcm_latch(12, 16);
    write_reg(14, 14);
    write_reg(13, 0x60);
    for (int i = 0; i < 1400 && !(read_reg(12) & 8); ++i) tick();
    CHECK(cd.audio_l == 0);
    tick(1342);
    CHECK(cd.audio_l == 30 * 16);
    tick(13500);
    CHECK(cd.audio_l == 0x7ff0);
    tick(13500);
    CHECK(cd.audio_l == 0x8000);
    write_reg(13, 0);
    tick(3500);
    CHECK(cd.audio_l == 0);
}

void cdda() {
    mask(0x20);
    // A data sector advances the pickup without a sample provider.
    // The second Q command waits on the next frame when playback ends.
    command({0xd8,0,0,0,0,0,0,0,0,0});
    finish();
    command({0xd9,2,0,0,0,0,0,0,0,0});
    command({0xdd,0,0,0,0,0,0,0,0,0});
    reply({0,0x41,1,1,0,0,0,0,2,0});
    command({0xdd,0,0,0,0,0,0,0,0,0});
    CHECK(phase() == 0x88);
    wait_phase(0xd8, 290000);
    CHECK(cd.irq);
    finish();
    CHECK(!cd.irq && phase() == 0);

    command({0xd8,0,2,0,0,0,0,0,0,0x80}); // cue track 2
    finish();
    CHECK(!cd.request && cd.lba == 9000);
    command({0xdd,0,0,0,0,0,0,0,0,0});
    reply({2,0x41,1,1,1,0x59,0x69,2,1,0x69});
    command({0xd9,2,0,0,0x23,0x28,0,0,0,0}); // inclusive end at the cue sector
    CHECK(phase() == 0x80 && !cd.irq);
    CHECK(cd.lba == 9000 && cd.request && cd.audio_sector);
    const auto start = cycles;
    const uint8_t stereo[] = {0x34, 0x12, 0xfe, 0xff};
    for (unsigned sample = 0; sample < 588; ++sample) {
        for (auto byte : stereo) {
            CHECK(cd.request && cd.audio_sector && cd.lba == 9000);
            CHECK(cd.sector_ready);
            cd.sector_valid = 1;
            cd.sector_data = byte;
            tick();
        }
        cd.sector_valid = 0;
        CHECK(!cd.sector_ready);
        for (int i = 0; i < 500 && !cd.sector_ready && !cd.irq; ++i)
            tick();
        CHECK(cd.audio_l == 0x1234 && cd.audio_r == 0xfffe);
        if (sample == 0) {
            write_reg(5, 0);
            tick(125);
            const uint8_t select = read_reg(3) & 2;
            CHECK((read_reg(3) & 2) == select);
            CHECK(read_reg(5) == (select ? 0x34 : 0xfe));
            CHECK(read_reg(6) == (select ? 0x12 : 0xff));
        }
    }
    CHECK(cycles - start >= 286340 && cycles - start <= 286364);
    CHECK(cd.irq && !cd.request && (read_reg(3) & 0x20));
    finish();
    tick(470);
    CHECK(cd.audio_l == 0x1234 && cd.audio_r == 0xfffe);
    tick(18);
    CHECK(cd.audio_l == 0 && cd.audio_r == 0);
    command({0xd8,1,2,0x02,0x01,0,0,0,0,0x40});
    finish();
    CHECK(!cd.irq && cd.lba == 9001 && cd.request && cd.audio_sector);
    // Change the end point halfway through a stereo pair. A request
    // gap would restart the media provider at the first byte of the LBA.
    cd.sector_valid = 1;
    for (unsigned i = 0; i < 2; ++i) {
        CHECK(cd.sector_ready);
        cd.sector_data = stereo[i];
        tick();
    }
    cd.sector_valid = 0;
    // First deadline is clock 488 after seek. Allow eight clocks for
    // status, two bytes above and 41 clocks for the D9 command.
    tick(487 - 8 - 2 - 41);
    command({0xd9,3,3,0,0,0,0,0,0,0x80});
    for (unsigned i = 0; i < 4295; ++i) {
        CHECK(cd.request && cd.audio_sector && cd.lba == 9001);
        CHECK(cd.sector_ready == (i < 2));
        cd.sector_valid = i < 2;
        if (i < 2) cd.sector_data = stereo[i + 2];
        tick();
        CHECK(cd.audio_l == 0 && cd.audio_r == 0);
    }
    finish();
    CHECK(cd.audio_l == 0x1234 && cd.audio_r == 0xfffe);
    command({0xda,0,0,0,0,0,0,0,0,0});
    finish();
    CHECK(!cd.request);
    command({0xdd,0,0,0,0,0,0,0,0,0});
    reply({3,1,2,1,0,0,1,2,2,1});
    command({0xd9,3,3,0,0,0,0,0,0,0x80});
    finish(2); // a halt is distinct from a start in pause
    CHECK(!cd.request);
    // Cue the last sector of the data track. The drive traverses it
    // silently, then asks for the adjacent first sector of audio.
    command({0xd8,1,0,0,0x23,0x27,0,0,0,0});
    finish();
    CHECK(cd.lba == 8999 && !cd.request);
    tick(286200);
    CHECK(!cd.request && cd.audio_l == 0);
    wait_request();
    CHECK(cd.lba == 9000 && cd.audio_sector);

    // Loop one sector with the short CD fade enabled. The first step
    // drops the sample by 1/256. Cancelling restores exact unity.
    command({0xd8,0,2,0,0,0,0,0,0,0x80});
    finish();
    command({0xd9,1,0,0,0x23,0x28,0,0,0,0});
    CHECK(phase() == 0x80);
    command({0xdd,0,0,0,0,0,0,0,0,0});
    reply({0,1,2,1,0,0,0,2,2,0});
    write_reg(15, 12);
    for (int i = 0; i < 588; ++i) {
        for (auto byte : {0, 0x7f, 0, 0x80}) {
            CHECK(cd.sector_ready);
            cd.sector_valid = 1;
            cd.sector_data = byte;
            tick();
        }
        cd.sector_valid = 0;
        for (int j = 0; j < 500 && !cd.sector_ready; ++j) tick();
        CHECK(!cd.irq && cd.lba == 9000);
        if (i != 587) CHECK(cd.sector_ready);
    }
    CHECK(cd.audio_l == 0x7f00 - 127 && cd.audio_r == 0x8080);
    write_reg(15, 0);
    CHECK(cd.audio_l == 0x7f00 && cd.audio_r == 0x8000);

    // The Q command preempted the loop's bus ownership. During the
    // pickup return there must be no outstanding request.
    CHECK(!cd.sector_ready && phase() == 0);
    command({8,0,0,1,1,0});
    wait_request();
    CHECK(cd.request && !cd.audio_sector && cd.lba == 1);
    track(0,0,false); // eject while the drive is busy
    CHECK(!cd.request && !cd.irq && phase() == 0);
}
void index_positions() {
    track(0, 90000, false);
    track(1, 0, true);
    track(2, 9000, false);
    track(126, 0, false); // INDEX 00 counts down to the track start
    track(127, 8850, false);
    track(126, 2, true); // PRE on a later index
    track(127, 9075, false);
    command({0xd8,0,2,0,0,0,0,0,0,0x80});
    finish();
    command({0xdd,0,0,0,0,0,0,0,0,0});
    reply({2,1,2,0,0,0,6,2,1,0x69});
    command({0xd8,1,0,0,0x23,0x73,0,0,0,0});
    finish();
    command({0xdd,0,0,0,0,0,0,0,0,0});
    reply({0,0x11,2,2,0,1,0,2,3,0});
    // A second snapshot must wait for the pickup, even when the CPU
    // releases the first reply immediately. Stall the media independently.
    const auto reported = cycles;
    command({0xdd,0,0,0,0,0,0,0,0,0});
    CHECK(!(phase() & 0x40));
    wait_phase(0xc8, 290000);
    CHECK(cycles - reported > 280000);
    reply({0,0x11,2,2,0,1,0,2,3,0});
    track(0,0,false);
}
} // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    cd.usa = 0;
    cd.reset = cd.ce = 1;
    cd.sel = cd.we = cd.sector_valid = cd.toc_we = 0;
    tick(3);
    cd.reset = 0;
    tick();
    registers_and_toc();
    subcode_clock();
    read_sectors();
    adpcm();
    cdda();
    index_positions();
    cd.final();
    std::puts("PC Engine CD passed BRAM, SCSI, TOC, READ(6), DMA, ADPCM, CD-DA and IRQ tests");
}
