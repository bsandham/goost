// Load generator for the Goost vs Boost.Asio echo benchmarks.
//
// Deliberately plain C++ sockets and threads, with no Asio in it: one
// generator measures both servers, so the numbers compare the servers and
// not their matching client libraries.
//
//   loadgen pingpong <host> <port> <conns> <threads> <seconds>
//   loadgen latency  <host> <port> <iters>
//   loadgen stream   <host> <port> <conns> <chunk_kb> <seconds>
//   loadgen churn    <host> <port> <conns> <threads> <seconds>
//
// Every mode prints one line of key=value results.
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <functional>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

static void die(const char *what) {
    perror(what);
    exit(1);
}

static int connect_to(const char *host, int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) die("socket");
    sockaddr_in sa{};
    sa.sin_family = AF_INET;
    sa.sin_port = htons((uint16_t)port);
    if (inet_pton(AF_INET, host, &sa.sin_addr) != 1) { fprintf(stderr, "bad host\n"); exit(1); }
    if (connect(fd, (sockaddr *)&sa, sizeof sa) != 0) die("connect");
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    return fd;
}

static bool write_all(int fd, const char *p, size_t n) {
    while (n) {
        ssize_t w = send(fd, p, n, MSG_NOSIGNAL);
        if (w > 0) { p += w; n -= (size_t)w; continue; }
        if (w < 0 && errno == EINTR) continue;
        return false;
    }
    return true;
}

static bool read_all(int fd, char *p, size_t n) {
    while (n) {
        ssize_t r = recv(fd, p, n, 0);
        if (r > 0) { p += r; n -= (size_t)r; continue; }
        if (r < 0 && errno == EINTR) continue;
        return false;
    }
    return true;
}

static double now_s() {
    return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

static uint64_t now_ns() {
    timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static void run_threads(int n, std::vector<std::thread> &ts, std::function<void(int)> body) {
    for (int i = 0; i < n; i++) ts.emplace_back(body, i);
    for (auto &t : ts) t.join();
}

// -------------------------------------------------------------------- idle
// Open N connections and hold them, to measure the server's memory per
// connection without any traffic.
static void idle(const char *host, int port, int conns, double seconds) {
    std::vector<int> fds;
    fds.reserve(conns);
    for (int i = 0; i < conns; i++) fds.push_back(connect_to(host, port));
    std::this_thread::sleep_for(std::chrono::duration<double>(seconds));
    for (int fd : fds) close(fd);
    printf("mode=idle conns=%d seconds=%.3f\n", conns, seconds);
}

// ---------------------------------------------------------------- pingpong
static void pingpong(const char *host, int port, int conns, int threads, double seconds) {
    std::atomic<uint64_t> total{0};
    std::atomic<uint64_t> errors{0};
    double t0 = now_s();
    std::vector<std::thread> ts;
    int per = std::max(1, conns / threads);
    run_threads(threads, ts, [&](int) {
        std::vector<int> fds;
        for (int i = 0; i < per; i++) fds.push_back(connect_to(host, port));
        char out[64], in[64];
        memset(out, 'x', sizeof out);
        uint64_t n = 0;
        double end = t0 + seconds;
        while (now_s() < end) {
            for (int fd : fds) {
                if (!write_all(fd, out, sizeof out) || !read_all(fd, in, sizeof in)) {
                    errors++;
                    return;
                }
                n++;
            }
        }
        for (int fd : fds) close(fd);
        total += n;
    });
    double dt = now_s() - t0;
    printf("mode=pingpong conns=%d threads=%d seconds=%.3f roundtrips=%llu rps=%.0f errors=%llu\n",
           conns, threads, dt, (unsigned long long)total.load(), total / dt,
           (unsigned long long)errors.load());
}

// ----------------------------------------------------------------- latency
static void latency(const char *host, int port, int iters) {
    int fd = connect_to(host, port);
    char out[64], in[64];
    memset(out, 'y', sizeof out);
    std::vector<uint32_t> rtt;
    rtt.reserve(iters);
    for (int i = 0; i < iters; i++) {
        uint64_t a = now_ns();
        if (!write_all(fd, out, sizeof out) || !read_all(fd, in, sizeof in)) die("io");
        rtt.push_back((uint32_t)(now_ns() - a));
    }
    close(fd);
    std::sort(rtt.begin(), rtt.end());
    auto at = [&](double q) { return rtt[(size_t)(q * (rtt.size() - 1))]; };
    printf("mode=latency iters=%d p50_us=%.2f p90_us=%.2f p99_us=%.2f p999_us=%.2f max_us=%.2f\n",
           iters, at(0.50) / 1000.0, at(0.90) / 1000.0, at(0.99) / 1000.0,
           at(0.999) / 1000.0, rtt.back() / 1000.0);
}

// ------------------------------------------------------------------ stream
static void stream(const char *host, int port, int conns, int chunk_kb, double seconds) {
    std::atomic<uint64_t> bytes{0};
    std::atomic<uint64_t> errors{0};
    double t0 = now_s();
    std::vector<std::thread> ts;
    run_threads(conns, ts, [&](int) {
        int fd = connect_to(host, port);
        size_t chunk = (size_t)chunk_kb * 1024;
        std::vector<char> out(chunk, 'z'), in(chunk);
        uint64_t n = 0;
        double end = t0 + seconds;
        while (now_s() < end) {
            if (!write_all(fd, out.data(), chunk) || !read_all(fd, in.data(), chunk)) {
                errors++;
                break;
            }
            n += chunk * 2;   // sent and echoed
        }
        close(fd);
        bytes += n;
    });
    double dt = now_s() - t0;
    double mbs = bytes / dt / (1024.0 * 1024.0);
    printf("mode=stream conns=%d chunk_kb=%d seconds=%.3f mib_s=%.1f errors=%llu\n", conns,
           chunk_kb, dt, mbs, (unsigned long long)errors.load());
}

// ------------------------------------------------------------------- churn
static void churn(const char *host, int port, int conns, int threads, double seconds) {
    std::atomic<uint64_t> total{0};
    std::atomic<uint64_t> errors{0};
    double t0 = now_s();
    std::vector<std::thread> ts;
    run_threads(threads, ts, [&](int) {
        char out[32], in[32];
        memset(out, 'c', sizeof out);
        uint64_t n = 0;
        double end = t0 + seconds;
        while (now_s() < end) {
            for (int i = 0; i < conns; i++) {
                int fd = connect_to(host, port);
                if (!write_all(fd, out, sizeof out) || !read_all(fd, in, sizeof in)) errors++;
                close(fd);
                n++;
            }
        }
        total += n;
    });
    double dt = now_s() - t0;
    printf("mode=churn conns_per_batch=%d threads=%d seconds=%.3f connections=%llu conns_s=%.0f errors=%llu\n",
           conns, threads, dt, (unsigned long long)total.load(), total / dt,
           (unsigned long long)errors.load());
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    if (argc < 3) {
        fprintf(stderr,
                "usage: loadgen pingpong|latency|stream|churn <host> <port> ...\n");
        return 2;
    }
    std::string mode = argv[1];
    const char *host = argv[2];
    int port = atoi(argv[3]);
    if (mode == "pingpong" && argc >= 7)
        pingpong(host, port, atoi(argv[4]), atoi(argv[5]), atof(argv[6]));
    else if (mode == "latency" && argc >= 5)
        latency(host, port, atoi(argv[4]));
    else if (mode == "stream" && argc >= 7)
        stream(host, port, atoi(argv[4]), atoi(argv[5]), atof(argv[6]));
    else if (mode == "churn" && argc >= 7)
        churn(host, port, atoi(argv[4]), atoi(argv[5]), atof(argv[6]));
    else if (mode == "idle" && argc >= 6)
        idle(host, port, atoi(argv[4]), atof(argv[5]));
    else {
        fprintf(stderr, "bad arguments\n");
        return 2;
    }
    return 0;
}
