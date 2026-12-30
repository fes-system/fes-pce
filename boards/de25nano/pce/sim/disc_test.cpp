// SPDX-License-Identifier: GPL-2.0-or-later
#include "Vpce_sd_disc.h"
#include <cstdint>
#include <cstdio>
#include <stdexcept>

static void check(bool result, const char *why) {
    if (!result) throw std::runtime_error(why);
}

int main() {
    Vpce_sd_disc d;
    auto tick = [&]() {
        d.clk = 0; d.eval();
        d.clk = 1; d.eval();
        d.clk = 0; d.eval();
    };
    d.hard_reset = d.reset = d.mixed = 1;
    d.sectors = 100;
    d.request = d.audio_sector = d.sector_ready = d.sd_ack = d.sd_wr = 0;
    tick();
    d.hard_reset = d.reset = 0;
    auto expect = [&](unsigned lba, unsigned blocks) {
        for (int i = 0; i < 10 && !d.sd_rd; ++i) tick();
        check(d.sd_rd && d.sd_lba == lba && d.sd_blk_cnt + 1u == blocks, "SD request");
    };
    auto begin = [&]() {
        d.sd_ack = 1;
        tick();
        check(!d.sd_rd, "request held after ACK");
    };
    auto send = [&](unsigned address, unsigned data) {
        d.sd_wr = 1;
        d.sd_addr = address;
        d.sd_data = data;
        tick();
        d.sd_wr = 0;
    };
    auto end = [&]() {
        d.sd_ack = d.sd_wr = 0;
        tick();
    };
    auto directory = [&](unsigned count, bool indexed = false) {
        expect(0,1);
        begin();
        for (unsigned i = 0; i < 128; ++i) {
            uint32_t entry = i ? ((i & 1u) << 31) | (i-1) : (count << 24) | d.sectors;
            if (indexed && i == 1) entry = 0x02000001;
            if (indexed && i == 2) entry = 0x81000004;
            if (indexed && i == 100) entry = 0x81000001;
            if (indexed && i == 101) entry = 0x82000002;
            if (indexed && i == 102) entry = 3;
            send(i*2,entry);
            send(i*2+1,entry >> 16);
        }
        end();
    };
    directory(100);
    check(!d.mounted && !d.toc_we, "accepted invalid TOC");
    directory(99);
    for (unsigned i = 0; i <= 99; ++i) {
        check(d.toc_we && d.toc_track == i && d.toc_lba == (i ? i-1 : 100), "track order or LBA");
        if (i) check(d.toc_data == (i & 1), "track type");
        tick();
    }
    check(!d.toc_we && d.mounted, "mount");
    d.request = 1;
    d.lba = 7;
    // Ignore both short and duplicated words. No partial data may escape.
    for (int malformed : {1,1024,1025}) {
        expect(57,4);
        begin();
        for (int i = 0; i < malformed; ++i) send(i == 8 && malformed == 1024 ? 7 : i,0xdead);
        end(); tick();
        check(!d.sector_valid, "accepted malformed reply");
    }

    // An outstanding SD request cannot be abandoned by a soft reset.
    expect(57,4);
    d.reset = 1;
    d.request = 0;
    tick();
    d.reset = d.mixed = 0;
    for (int i = 0; i < 8; ++i) {
        tick();
        check(d.sd_rd && d.sd_lba == 57 && !d.mounted, "lost outstanding request");
    }
    begin();
    send(0,0x1234);
    end();
    for (int i = 0; i <= 3; ++i) tick();
    check(d.mounted && !d.sector_valid, "stale sector");
    d.request = 1;
    expect(28,4);
    begin();
    for (int i = 0; i < 1024; ++i) send(i,0x55aa);
    end();
    // The bridge drains the current sector before the CPU reads it.
    // The next SD transfer can finish while the CPU holds the last pair.
    expect(32,4);
    d.sector_ready = 1;
    for (unsigned i = 0; i < 2048; ++i) {
        check(d.sector_valid && d.sector_data == (i & 1 ? 0x55 : 0xaa), "ISO data stream");
        tick();
    }
    d.request = 0;
    for (int i = 0; i < 32; ++i) {
        tick();
        check(d.sd_rd && d.sd_lba == 32 && !d.sector_valid, "lost data read-ahead");
    }
    begin();
    for (unsigned i = 0; i < 1024; ++i) send(i,0x1234);
    end();
    d.lba = 8;
    d.request = 1;
    tick();
    check(d.sector_valid && d.sector_data == 0x34, "missing prefetched data");
    tick();
    check(d.sector_valid && d.sector_data == 0x12, "wrong prefetched data");
    expect(36,4);
    d.request = 0;
    begin();
    end();
    d.lba = 7;
    d.sector_ready = 0;
    // Remount the same LBA as audio. Check streaming and prefetch in parallel.
    d.request = 0;
    d.reset = d.mixed = 1;
    tick();
    d.reset = 0;
    directory(2, true);
    struct Record { unsigned track, lba, flag; };
    for (const Record& r : {Record{0,100,0}, {1,1,0}, {126,1,1}, {127,1,1},
                            {126,2,1}, {127,2,1}, {2,4,1}, {126,0,0}, {127,3,0}}) {
        check(d.toc_we && d.toc_track == r.track && d.toc_lba == r.lba &&
              d.toc_data == r.flag && !d.mounted, "Q transition ordering");
        tick();
    }
    check(!d.toc_we && d.mounted, "indexed mount");
    d.request = d.audio_sector = 1;
    expect(57,5);
    begin();
    for (unsigned i=0; i<1280; ++i) send(i,i);
    end();
    expect(65,5);
    begin();
    for (unsigned i=0; i<2352; ++i) {
        const unsigned byte = (i/2 >> (8*(i&1))) & 255;
        d.sector_ready = 0; tick();
        check(d.sector_valid && d.sector_data == byte, "audio backpressure");
        d.sector_ready = 1;
        if (i < 1280) send(i,0x4abc);
        else if (i == 1280) end();
        else tick();
    }
    check(!d.sector_valid, "audio included padding");
    d.request = 0; tick();
    d.request = 1; d.lba = 8; tick();
    check(d.sector_valid && d.sector_data == 0xbc, "prefetched sector low byte");
    tick();
    check(d.sector_valid && d.sector_data == 0x4a, "prefetched sector high byte");
    expect(73,5);
    d.request = 0; tick();
    begin();
    for (unsigned i=0; i<1280; ++i) send(i,0xcccc);
    end();
    d.lba = 99; d.request = 1;
    expect(793,5);
    begin();
    for (unsigned i=0; i<1280; ++i) send(i,0x1122);
    end();
    for (int i=0; i<20; ++i) {
        tick();
        check(!d.sd_rd, "prefetch past leadout");
    }
    std::puts("SD disc: directory, retries, resets, data and audio prefetch, leadout passed");
}
