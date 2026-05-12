#pragma once

#include <cstdint>
#include <cstring>
#include <vector>

namespace tlk {

constexpr uint32_t kMagicReq  = 0x544C4B51;
constexpr uint32_t kMagicResp = 0x544C4B52;
constexpr uint32_t kMagicPing = 0x544C4B50;
constexpr uint32_t kMagicInfo = 0x544C4B49;

constexpr int kN = 16;
constexpr int kKMax = 32;
constexpr uint16_t kPort = 5005;
constexpr size_t kRespLen = 12 + kN * kN * 4;

inline void put16(std::vector<uint8_t>& v, uint16_t x) {
    v.push_back(x >> 8);
    v.push_back(x & 0xFF);
}
inline void put32(std::vector<uint8_t>& v, uint32_t x) {
    v.push_back(x >> 24);
    v.push_back(x >> 16);
    v.push_back(x >> 8);
    v.push_back(x & 0xFF);
}
inline uint16_t get16(const uint8_t* p) { return (uint16_t)(p[0] << 8 | p[1]); }
inline uint32_t get32(const uint8_t* p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 |
           p[3];
}

inline std::vector<uint8_t> make_request(uint32_t seq, int k, const int8_t* A,
                                         int lda, const int8_t* B, int ldb) {
    std::vector<uint8_t> p;
    p.reserve(12 + 32 * k);
    put32(p, kMagicReq);
    put32(p, seq);
    put16(p, 0);
    put16(p, (uint16_t)k);
    for (int i = 0; i < kN; i++)
        for (int c = 0; c < k; c++) p.push_back((uint8_t)A[i * lda + c]);
    for (int r = 0; r < k; r++)
        for (int j = 0; j < kN; j++) p.push_back((uint8_t)B[r * ldb + j]);
    return p;
}

inline std::vector<uint8_t> make_ping(uint32_t seq) {
    std::vector<uint8_t> p;
    put32(p, kMagicPing);
    put32(p, seq);
    return p;
}

struct Info {
    uint32_t seq, clk_hz, jobs_done;
    uint16_t n, kmax;
};

inline bool parse_info(const uint8_t* p, size_t len, Info& out) {
    if (len != 20 || get32(p) != kMagicInfo) return false;
    out.seq = get32(p + 4);
    out.n = get16(p + 8);
    out.kmax = get16(p + 10);
    out.clk_hz = get32(p + 12);
    out.jobs_done = get32(p + 16);
    return true;
}

inline bool parse_response(const uint8_t* p, size_t len, uint32_t& seq,
                           int32_t* C) {
    if (len != kRespLen || get32(p) != kMagicResp) return false;
    seq = get32(p + 4);
    for (int i = 0; i < kN * kN; i++) C[i] = (int32_t)get32(p + 12 + 4 * i);
    return true;
}

}
