// Verilator harness for tensorlink_top.

#include <verilated.h>
#include "Vtensorlink_top.h"

#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <map>
#include <random>
#include <vector>

static const uint8_t kBoardMac[6] = {0x02, 0x54, 0x4C, 0x4B, 0xA7, 0x01};
static const uint8_t kHostMac[6]  = {0x02, 0x54, 0x4C, 0x4B, 0xA7, 0x02};
static const uint32_t kBoardIp   = 0xC0A8014D;
static const uint32_t kHostIp    = 0xC0A8010A;
static const uint16_t kBoardPort = 5005;

static uint32_t crc32_buf(const uint8_t* p, size_t n) {
    uint32_t c = 0xFFFFFFFFu;
    for (size_t i = 0; i < n; i++) {
        c ^= p[i];
        for (int b = 0; b < 8; b++)
            c = (c >> 1) ^ ((c & 1) ? 0xEDB88320u : 0);
    }
    return ~c;
}

static void put16(std::vector<uint8_t>& v, uint16_t x) {
    v.push_back(x >> 8);
    v.push_back(x & 0xFF);
}
static void put32(std::vector<uint8_t>& v, uint32_t x) {
    v.push_back(x >> 24);
    v.push_back(x >> 16);
    v.push_back(x >> 8);
    v.push_back(x & 0xFF);
}

static uint16_t ip_checksum(const uint8_t* h, size_t n) {
    uint32_t s = 0;
    for (size_t i = 0; i < n; i += 2) s += (h[i] << 8) | h[i + 1];
    while (s >> 16) s = (s & 0xFFFF) + (s >> 16);
    return ~s & 0xFFFF;
}

static std::vector<uint8_t> mk_udp_frame(const std::vector<uint8_t>& payload,
                                         uint16_t sport,
                                         uint16_t dport = kBoardPort,
                                         uint32_t dip = kBoardIp) {
    std::vector<uint8_t> f;
    f.insert(f.end(), kBoardMac, kBoardMac + 6);
    f.insert(f.end(), kHostMac, kHostMac + 6);
    put16(f, 0x0800);
    size_t iphdr = f.size();
    f.push_back(0x45);
    f.push_back(0x00);
    put16(f, 20 + 8 + payload.size());
    put16(f, 0x0000);
    put16(f, 0x4000);
    f.push_back(64);
    f.push_back(17);
    put16(f, 0);
    put32(f, kHostIp);
    put32(f, dip);
    uint16_t cs = ip_checksum(&f[iphdr], 20);
    f[iphdr + 10] = cs >> 8;
    f[iphdr + 11] = cs & 0xFF;
    put16(f, sport);
    put16(f, dport);
    put16(f, 8 + payload.size());
    put16(f, 0);
    f.insert(f.end(), payload.begin(), payload.end());
    while (f.size() < 60) f.push_back(0);
    return f;
}

static std::vector<uint8_t> mk_arp_request() {
    std::vector<uint8_t> f;
    for (int i = 0; i < 6; i++) f.push_back(0xFF);
    f.insert(f.end(), kHostMac, kHostMac + 6);
    put16(f, 0x0806);
    put16(f, 0x0001);
    put16(f, 0x0800);
    f.push_back(6);
    f.push_back(4);
    put16(f, 0x0001);
    f.insert(f.end(), kHostMac, kHostMac + 6);
    put32(f, kHostIp);
    for (int i = 0; i < 6; i++) f.push_back(0x00);
    put32(f, kBoardIp);
    while (f.size() < 60) f.push_back(0);
    return f;
}

struct Sim {
    Vtensorlink_top top;
    std::deque<std::pair<uint8_t, bool>> rxq;
    std::vector<uint8_t> txdibits;
    bool txen_prev = false;
    std::deque<std::vector<uint8_t>> frames;
    uint64_t bad_fcs = 0;
    uint64_t cycles = 0;

    Sim() {
        top.clk50 = 0;
        top.rstn = 0;
        top.rmii_crs_dv = 0;
        top.rmii_rxd = 0;
        for (int i = 0; i < 8; i++) tick();
        top.rstn = 1;
        for (int i = 0; i < 8; i++) tick();
    }

    void tick() {
        top.clk50 = 0;
        top.eval();
        if (!rxq.empty()) {
            top.rmii_rxd = rxq.front().first;
            top.rmii_crs_dv = rxq.front().second;
            rxq.pop_front();
        } else {
            top.rmii_rxd = 0;
            top.rmii_crs_dv = 0;
        }
        top.clk50 = 1;
        top.eval();
        if (top.rmii_txen) {
            txdibits.push_back(top.rmii_txd & 3);
        } else if (txen_prev) {
            end_tx_frame();
        }
        txen_prev = top.rmii_txen;
        cycles++;
    }

    void end_tx_frame() {
        std::vector<uint8_t> bytes;
        for (size_t i = 0; i + 3 < txdibits.size(); i += 4)
            bytes.push_back(txdibits[i] | txdibits[i + 1] << 2 |
                            txdibits[i + 2] << 4 | txdibits[i + 3] << 6);
        txdibits.clear();

        size_t s = 0;
        while (s < bytes.size() && bytes[s] == 0x55) s++;
        if (s >= bytes.size() || bytes[s] != 0xD5) return;
        s++;
        if (bytes.size() - s < 64) return;
        size_t n = bytes.size() - s;
        uint32_t want = crc32_buf(&bytes[s], n - 4);
        uint32_t got = bytes[s + n - 4] | bytes[s + n - 3] << 8 |
                       bytes[s + n - 2] << 16 | (uint32_t)bytes[s + n - 1] << 24;
        if (want != got) {
            bad_fcs++;
            return;
        }
        frames.emplace_back(bytes.begin() + s, bytes.end() - 4);
    }

    void inject(std::vector<uint8_t> f, bool corrupt_fcs = false) {
        uint32_t c = crc32_buf(f.data(), f.size());
        f.push_back(c & 0xFF);
        f.push_back((c >> 8) & 0xFF);
        f.push_back((c >> 16) & 0xFF);
        f.push_back((c >> 24) & 0xFF);
        if (corrupt_fcs) f[20] ^= 0x40;
        std::vector<uint8_t> wire;
        for (int i = 0; i < 7; i++) wire.push_back(0x55);
        wire.push_back(0xD5);
        wire.insert(wire.end(), f.begin(), f.end());
        for (uint8_t b : wire)
            for (int d = 0; d < 4; d++)
                rxq.emplace_back((b >> (2 * d)) & 3, true);
        for (int i = 0; i < 60; i++) rxq.emplace_back(0, false);
    }

    bool wait_frame(std::vector<uint8_t>& out, uint64_t budget) {
        for (uint64_t i = 0; i < budget; i++) {
            tick();
            if (!frames.empty()) {
                out = std::move(frames.front());
                frames.pop_front();
                return true;
            }
        }
        return false;
    }
};

static bool udp_payload_of(const std::vector<uint8_t>& f, uint16_t& dport,
                           std::vector<uint8_t>& payload) {
    if (f.size() < 42) return false;
    if ((f[12] << 8 | f[13]) != 0x0800 || f[23] != 17) return false;
    dport = f[36] << 8 | f[37];
    size_t ulen = f[38] << 8 | f[39];
    if (ulen < 8 || 34 + ulen > f.size() + 0) return false;
    payload.assign(f.begin() + 42, f.begin() + 34 + ulen);
    return true;
}

static uint32_t rd32(const std::vector<uint8_t>& v, size_t off) {
    return (uint32_t)v[off] << 24 | v[off + 1] << 16 | v[off + 2] << 8 |
           v[off + 3];
}

static std::vector<uint8_t> mk_gemm_payload(uint32_t seq, int k,
                                            const int8_t A[16][32],
                                            const int8_t B[32][16]) {
    std::vector<uint8_t> p;
    put32(p, 0x544C4B51);
    put32(p, seq);
    put16(p, 0);
    put16(p, k);
    for (int i = 0; i < 16; i++)
        for (int c = 0; c < k; c++) p.push_back((uint8_t)A[i][c]);
    for (int r = 0; r < k; r++)
        for (int j = 0; j < 16; j++) p.push_back((uint8_t)B[r][j]);
    return p;
}

static int g_fails = 0;
static void check(bool ok, const char* what) {
    printf("[%s] %s\n", ok ? "PASS" : "FAIL", what);
    if (!ok) g_fails++;
}

static bool run_gemm(Sim& sim, uint32_t seq, int k, const int8_t A[16][32],
                     const int8_t B[32][16], const char* what) {
    sim.inject(mk_udp_frame(mk_gemm_payload(seq, k, A, B), 40000));
    std::vector<uint8_t> f, p;
    uint16_t dport;
    if (!sim.wait_frame(f, 60000) || !udp_payload_of(f, dport, p) ||
        dport != 40000 || p.size() != 1036 || rd32(p, 0) != 0x544C4B52 ||
        rd32(p, 4) != seq) {
        check(false, what);
        return false;
    }
    int32_t ref[16][16];
    for (int i = 0; i < 16; i++)
        for (int j = 0; j < 16; j++) {
            int32_t s = 0;
            for (int c = 0; c < k; c++) s += (int32_t)A[i][c] * B[c][j];
            ref[i][j] = s;
        }
    for (int i = 0; i < 16; i++)
        for (int j = 0; j < 16; j++)
            if ((int32_t)rd32(p, 12 + 4 * (16 * i + j)) != ref[i][j]) {
                printf("  C[%d][%d] = %d, want %d\n", i, j,
                       (int32_t)rd32(p, 12 + 4 * (16 * i + j)), ref[i][j]);
                check(false, what);
                return false;
            }
    check(true, what);
    return true;
}

static int selftest() {
    Sim sim;
    std::vector<uint8_t> f, p;
    uint16_t dport;

    sim.inject(mk_arp_request());
    bool ok = sim.wait_frame(f, 20000) && f.size() >= 42 &&
              (f[12] << 8 | f[13]) == 0x0806 && f[21] == 2 &&
              !memcmp(&f[22], kBoardMac, 6) && rd32(f, 28) == kBoardIp &&
              !memcmp(&f[32], kHostMac, 6) && rd32(f, 38) == kHostIp &&
              !memcmp(&f[0], kHostMac, 6);
    check(ok, "ARP reply");

    std::vector<uint8_t> ping;
    put32(ping, 0x544C4B50);
    put32(ping, 0x11223344);
    sim.inject(mk_udp_frame(ping, 39000));
    ok = sim.wait_frame(f, 30000) && udp_payload_of(f, dport, p) &&
         dport == 39000 && p.size() == 20 && rd32(p, 0) == 0x544C4B49 &&
         rd32(p, 4) == 0x11223344 && (p[8] << 8 | p[9]) == 16 &&
         (p[10] << 8 | p[11]) == 32 && rd32(p, 12) == 50000000;
    check(ok, "PING -> INFO");

    static int8_t A[16][32], B[32][16];
    for (int i = 0; i < 16; i++)
        for (int c = 0; c < 32; c++) A[i][c] = (int8_t)(i - 2 * c + 3);
    for (int r = 0; r < 32; r++)
        for (int j = 0; j < 16; j++) B[r][j] = (int8_t)(2 * r + j - 20);
    run_gemm(sim, 1, 8, A, B, "GEMM k=8 deterministic");

    std::mt19937 rng(0x7E4501);
    for (int i = 0; i < 16; i++)
        for (int c = 0; c < 32; c++) A[i][c] = (int8_t)rng();
    for (int r = 0; r < 32; r++)
        for (int j = 0; j < 16; j++) B[r][j] = (int8_t)rng();
    run_gemm(sim, 2, 32, A, B, "GEMM k=32 random");

    sim.inject(mk_udp_frame(mk_gemm_payload(3, 8, A, B), 40000), true);
    ok = !sim.wait_frame(f, 30000);
    check(ok, "bad FCS dropped");

    sim.inject(mk_udp_frame(mk_gemm_payload(4, 8, A, B), 40000, 5006));
    ok = !sim.wait_frame(f, 30000);
    check(ok, "wrong port dropped");

    run_gemm(sim, 5, 16, A, B, "GEMM k=16 after drops");

    printf("%s (%llu cycles)\n", g_fails ? "SELFTEST FAILED" : "selftest ok",
           (unsigned long long)sim.cycles);
    return g_fails ? 1 : 0;
}

static int bridge(uint16_t listen_port) {
    int sock = socket(AF_INET, SOCK_DGRAM, 0);
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons(listen_port);
    if (bind(sock, (sockaddr*)&addr, sizeof(addr)) < 0) {
        perror("bind");
        return 1;
    }
    fcntl(sock, F_SETFL, O_NONBLOCK);
    printf("tensorlink sim: board %s listening on udp 127.0.0.1:%u\n",
           "192.168.1.77:5005", listen_port);

    Sim sim;
    std::map<uint16_t, sockaddr_in> peers;
    uint8_t buf[2048];

    for (;;) {
        sockaddr_in src{};
        socklen_t slen = sizeof(src);
        ssize_t n;
        while ((n = recvfrom(sock, buf, sizeof(buf), 0, (sockaddr*)&src,
                             &slen)) > 0) {
            uint16_t sport = ntohs(src.sin_port);
            peers[sport] = src;
            sim.inject(mk_udp_frame({buf, buf + n}, sport));
            slen = sizeof(src);
        }
        for (int i = 0; i < 4096; i++) sim.tick();
        while (!sim.frames.empty()) {
            std::vector<uint8_t> f = std::move(sim.frames.front());
            sim.frames.pop_front();
            uint16_t dport;
            std::vector<uint8_t> payload;
            if (!udp_payload_of(f, dport, payload)) continue;
            auto it = peers.find(dport);
            if (it != peers.end())
                sendto(sock, payload.data(), payload.size(), 0,
                       (sockaddr*)&it->second, sizeof(it->second));
        }
        if (sim.rxq.empty()) usleep(200);
    }
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    bool self = false;
    uint16_t port = kBoardPort;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--selftest")) self = true;
        if (!strcmp(argv[i], "--port") && i + 1 < argc)
            port = (uint16_t)atoi(argv[++i]);
    }
    return self ? selftest() : bridge(port);
}
