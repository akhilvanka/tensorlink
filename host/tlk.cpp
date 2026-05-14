// same UDP protocol to the Verilator bridge (127.0.0.1) and the real

#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <random>
#include <vector>

#include "protocol.h"

using namespace tlk;
using Clock = std::chrono::steady_clock;

static double secs_since(Clock::time_point t0) {
    return std::chrono::duration<double>(Clock::now() - t0).count();
}

struct Conn {
    int fd = -1;
    sockaddr_in addr{};

    bool open(const char* ip, uint16_t port) {
        fd = socket(AF_INET, SOCK_DGRAM, 0);
        if (fd < 0) return false;
        addr.sin_family = AF_INET;
        addr.sin_port = htons(port);
        return inet_pton(AF_INET, ip, &addr.sin_addr) == 1;
    }
    void send(const std::vector<uint8_t>& p) const {
        sendto(fd, p.data(), p.size(), 0, (const sockaddr*)&addr,
               sizeof(addr));
    }

    ssize_t recv(uint8_t* buf, size_t cap, int ms) const {
        pollfd pf{fd, POLLIN, 0};
        if (poll(&pf, 1, ms) <= 0) return -1;
        return ::recv(fd, buf, cap, 0);
    }
};

static int cmd_info(const Conn& c) {
    uint8_t buf[2048];
    for (int attempt = 0; attempt < 5; attempt++) {
        c.send(make_ping(0xA5A50000 + attempt));
        ssize_t n = c.recv(buf, sizeof(buf), 300);
        Info inf;
        if (n > 0 && parse_info(buf, (size_t)n, inf)) {
            printf("tensorlink board\n");
            printf("  array     %ux%u int8, k<=%u per request\n", inf.n,
                   inf.n, inf.kmax);
            printf("  clock     %.1f MHz (peak %.1f GOPS)\n",
                   inf.clk_hz / 1e6, 2.0 * inf.n * inf.n * inf.clk_hz / 1e9);
            printf("  jobs done %u\n", inf.jobs_done);
            return 0;
        }
    }
    fprintf(stderr, "no reply\n");
    return 1;
}

struct Job {
    int i0, j0, c0, k;
};

static bool run_jobs(const Conn& c, const std::vector<Job>& jobs,
                     const int8_t* A, const int8_t* B, int32_t* C, int N,
                     int K, int window, uint64_t* datagrams = nullptr) {
    struct InFlight {
        size_t job;
        Clock::time_point sent;
        int tries;
    };
    std::map<uint32_t, InFlight> wnd;
    size_t next = 0, done = 0;
    uint32_t seq = 1;
    uint8_t buf[2048];
    int32_t tile[kN * kN];
    uint64_t sent_count = 0;
    const int kTimeoutMs = 100, kMaxTries = 50;

    auto send_job = [&](uint32_t s, size_t ji, int tries) {
        const Job& j = jobs[ji];
        c.send(make_request(s, j.k, &A[j.i0 * K + j.c0], K,
                            &B[j.c0 * N + j.j0], N));
        wnd[s] = {ji, Clock::now(), tries};
        sent_count++;
    };

    while (done < jobs.size()) {
        while (next < jobs.size() && wnd.size() < (size_t)window)
            send_job(seq++, next++, 1);

        ssize_t n = c.recv(buf, sizeof(buf), 5);
        if (n > 0) {
            uint32_t rs;
            if (parse_response(buf, (size_t)n, rs, tile)) {
                auto it = wnd.find(rs);
                if (it != wnd.end()) {
                    const Job& j = jobs[it->second.job];
                    for (int i = 0; i < kN; i++)
                        for (int jj = 0; jj < kN; jj++)
                            C[(j.i0 + i) * N + (j.j0 + jj)] +=
                                tile[i * kN + jj];
                    wnd.erase(it);
                    done++;
                }
            }
        }

        auto now = Clock::now();
        for (auto it = wnd.begin(); it != wnd.end();) {
            auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                          now - it->second.sent)
                          .count();
            if (ms > kTimeoutMs) {
                if (it->second.tries >= kMaxTries) {
                    fprintf(stderr, "job %zu: no reply after %d tries\n",
                            it->second.job, kMaxTries);
                    return false;
                }
                size_t ji = it->second.job;
                int tries = it->second.tries + 1;
                it = wnd.erase(it);
                send_job(seq++, ji, tries);
            } else
                ++it;
        }
    }
    if (datagrams) *datagrams = sent_count;
    return true;
}

static std::vector<Job> tile_jobs(int M, int N, int K) {
    std::vector<Job> jobs;
    for (int i0 = 0; i0 < M; i0 += kN)
        for (int j0 = 0; j0 < N; j0 += kN)
            for (int c0 = 0; c0 < K; c0 += kKMax)
                jobs.push_back({i0, j0, c0, std::min(kKMax, K - c0)});
    return jobs;
}

static void cpu_gemm(const int8_t* A, const int8_t* B, int32_t* C, int M,
                     int N, int K) {
    for (int i = 0; i < M; i++)
        for (int j = 0; j < N; j++) {
            int32_t s = 0;
            for (int k = 0; k < K; k++)
                s += (int32_t)A[i * K + k] * B[k * N + j];
            C[i * N + j] = s;
        }
}

static int cmd_test(const Conn& c) {
    std::mt19937 rng(42);
    int fails = 0;
    const int cases[][3] = {
        {16, 16, 1}, {16, 16, 32}, {32, 32, 33}, {64, 48, 100},
    };
    for (auto& tc : cases) {
        int M = tc[0], N = tc[1], K = tc[2];
        std::vector<int8_t> A(M * K), B(K * N);
        for (auto& x : A) x = (int8_t)rng();
        for (auto& x : B) x = (int8_t)rng();
        std::vector<int32_t> C(M * N, 0), ref(M * N);
        cpu_gemm(A.data(), B.data(), ref.data(), M, N, K);
        bool ok = run_jobs(c, tile_jobs(M, N, K), A.data(), B.data(),
                           C.data(), N, K, 4) &&
                  C == ref;
        printf("[%s] %dx%dx%d\n", ok ? "PASS" : "FAIL", M, N, K);
        if (!ok) fails++;
    }
    return fails ? 1 : 0;
}

static int cmd_bench(const Conn& c, int M, int N, int K) {
    if (M % kN || N % kN) {
        fprintf(stderr, "M and N must be multiples of %d\n", kN);
        return 1;
    }
    std::mt19937 rng(7);
    std::vector<int8_t> A(M * K), B(K * N);
    for (auto& x : A) x = (int8_t)rng();
    for (auto& x : B) x = (int8_t)rng();
    std::vector<int32_t> C(M * N, 0), ref(M * N);

    double ops = 2.0 * M * N * K;
    auto jobs = tile_jobs(M, N, K);

    printf("GEMM %dx%dx%d int8 -> int32, %zu jobs\n", M, N, K, jobs.size());

    auto t0 = Clock::now();
    cpu_gemm(A.data(), B.data(), ref.data(), M, N, K);
    double cpu_s = secs_since(t0);

    t0 = Clock::now();
    uint64_t datagrams = 0;
    if (!run_jobs(c, jobs, A.data(), B.data(), C.data(), N, K, 4, &datagrams))
        return 1;
    double fpga_s = secs_since(t0);

    if (C != ref) {
        printf("RESULT MISMATCH\n");
        return 1;
    }
    printf("results match CPU reference\n\n");

    double req_b = 0;
    for (auto& j : jobs) req_b += 12 + 32 * j.k;
    double wire_b = req_b + (double)jobs.size() * kRespLen +
                    (double)datagrams * 46 + (double)jobs.size() * 46;
    double wire_limit_s = wire_b * 8 / 100e6;

    printf("  cpu  (1 thread)  %8.3f s   %7.3f GOPS\n", cpu_s,
           ops / cpu_s / 1e9);
    printf("  fpga (over udp)  %8.3f s   %7.3f GOPS\n", fpga_s,
           ops / fpga_s / 1e9);
    printf("  wire limit       %8.3f s   %7.3f GOPS  (100 Mbit/s)\n",
           wire_limit_s, ops / wire_limit_s / 1e9);
    printf("  array peak                  %7.1f GOPS  (16x16 @ 50 MHz)\n",
           2.0 * 16 * 16 * 50e6 / 1e9);
    printf("\n%llu datagrams sent (%zu jobs)\n",
           (unsigned long long)datagrams, jobs.size());
    return 0;
}

int main(int argc, char** argv) {
    if (argc < 3) {
        fprintf(stderr,
                "usage: tlk info|test|bench <ip> [port] [M N K]\n"
                "       tlk bench 127.0.0.1 5005 256 256 256\n");
        return 2;
    }
    const char* cmd = argv[1];
    uint16_t port = (argc > 3 && atoi(argv[3]) > 0) ? (uint16_t)atoi(argv[3])
                                                    : kPort;
    Conn c;
    if (!c.open(argv[2], port)) {
        perror("socket");
        return 1;
    }

    if (!strcmp(cmd, "info")) return cmd_info(c);
    if (!strcmp(cmd, "test")) return cmd_test(c);
    if (!strcmp(cmd, "bench")) {
        int M = 128, N = 128, K = 128;
        if (argc >= 7) {
            M = atoi(argv[4]);
            N = atoi(argv[5]);
            K = atoi(argv[6]);
        }
        return cmd_bench(c, M, N, K);
    }
    fprintf(stderr, "unknown command %s\n", cmd);
    return 2;
}
