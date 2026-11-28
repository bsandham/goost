// The load generator for the Beast comparison: HTTP/1.1 and WebSocket
// clients with no Beast in them, so one generator measures both servers.
//
//   httpgen http    <host> <port> <conns> <pipeline> <seconds>
//   httpgen http1   <host> <port> <count>                 latency percentiles
//   httpgen ws      <host> <port> <conns> <size> <pipeline> <seconds>
//   httpgen ws1     <host> <port> <count>                 latency percentiles
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <string>
#include <thread>
#include <vector>

static double now_s() {
    using namespace std::chrono;
    return duration<double>(steady_clock::now().time_since_epoch()).count();
}

[[noreturn]] static void die(const char* what) {
    std::fprintf(stderr, "httpgen: %s\n", what);
    std::exit(1);
}

static int connect_to(const char* host, int port) {
    int fd = ::socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) die("socket");
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_port = htons((unsigned short)port);
    inet_pton(AF_INET, host, &a.sin_addr);
    if (::connect(fd, (sockaddr*)&a, sizeof(a)) != 0) die("connect");
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    return fd;
}

static void send_all(int fd, const char* p, size_t n) {
    while (n > 0) {
        ssize_t w = ::send(fd, p, n, MSG_NOSIGNAL);
        if (w <= 0) die("send");
        p += w;
        n -= (size_t)w;
    }
}

// A connection's read buffer: keeps what arrived past the last complete
// message.
struct In {
    char buf[65536];
    size_t at = 0;  // consumed up to here
    size_t n = 0;   // valid bytes

    void compact() {
        if (at == 0) return;
        std::memmove(buf, buf + at, n - at);
        n -= at;
        at = 0;
    }
    bool fill(int fd) {
        compact();
        if (n == sizeof(buf)) die("buffer full");
        ssize_t r = ::recv(fd, buf + n, sizeof(buf) - n, 0);
        if (r <= 0) return false;
        n += (size_t)r;
        return true;
    }
};

static const char* REQ = "GET /x HTTP/1.1\r\nHost: bench\r\n\r\n";

// One complete HTTP response starting at buf+at? Returns its length, or 0
// when it is not all there yet.
static size_t http_response_len(const In& in) {
    const char* p = in.buf + in.at;
    size_t avail = in.n - in.at;
    size_t head_end = 0;
    for (size_t i = 0; i + 3 < avail; i++) {
        if (p[i] == '\r' && p[i + 1] == '\n' && p[i + 2] == '\r' && p[i + 3] == '\n') {
            head_end = i + 4;
            break;
        }
    }
    if (head_end == 0) return 0;
    size_t clen = 0, i = 0;
    while (i + 1 < head_end) {
        size_t eol = i;
        while (eol + 1 < head_end && !(p[eol] == '\r' && p[eol + 1] == '\n')) eol++;
        size_t colon = i;
        while (colon < eol && p[colon] != ':') colon++;
        if (colon < eol) {
            size_t k = colon + 1;
            while (k < eol && (p[k] == ' ' || p[k] == '\t')) k++;
            if (eol - k == 14 && strncasecmp(p + i, "content-length", 14) == 0) {
                clen = 0;
                for (; k < eol; k++) {
                    if (p[k] >= '0' && p[k] <= '9') clen = clen * 10 + (size_t)(p[k] - '0');
                }
            }
        }
        i = eol + 2;
    }
    if (avail < head_end + clen) return 0;
    return head_end + clen;
}

static void percentiles(std::vector<double>& v, const char* tag) {
    if (v.empty()) return;
    std::sort(v.begin(), v.end());
    size_t n = v.size();
    std::printf("mode=%s n=%zu p50=%.1f p99=%.1f p999=%.1f max=%.1f\n", tag, n, v[n / 2] * 1e6,
                v[n * 99 / 100] * 1e6, v[n * 999 / 1000] * 1e6, v[n - 1] * 1e6);
}

// ---- http ----------------------------------------------------------------

static void http_conn(const char* host, int port, int pipeline, double end,
                      std::atomic<unsigned long long>& trips, std::atomic<unsigned long long>& errors) {
    int fd = connect_to(host, port);
    In in;
    std::string batch;
    for (int i = 0; i < pipeline; i++) batch += REQ;
    unsigned long long done = 0;
    while (now_s() < end) {
        send_all(fd, batch.data(), batch.size());
        int got = 0;
        while (got < pipeline) {
            size_t len = http_response_len(in);
            if (len == 0) {
                if (!in.fill(fd)) { errors.fetch_add(1); ::close(fd); return; }
                continue;
            }
            in.at += len;
            got++;
        }
        done += (unsigned long long)pipeline;
    }
    trips.fetch_add(done);
    ::close(fd);
}

static void http1_latency(const char* host, int port, int count) {
    int fd = connect_to(host, port);
    In in;
    std::vector<double> lat;
    lat.reserve((size_t)count);
    for (int i = 0; i < count; i++) {
        double t0 = now_s();
        send_all(fd, REQ, strlen(REQ));
        for (;;) {
            size_t len = http_response_len(in);
            if (len > 0) { in.at += len; break; }
            if (!in.fill(fd)) die("recv");
        }
        lat.push_back(now_s() - t0);
    }
    ::close(fd);
    percentiles(lat, "http1");
}

// ---- websocket -----------------------------------------------------------

static const char* WS_HEAD =
    "GET /ws HTTP/1.1\r\nHost: bench\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n";

static int ws_connect(const char* host, int port, In& in) {
    int fd = connect_to(host, port);
    send_all(fd, WS_HEAD, strlen(WS_HEAD));
    // Read the 101 and keep any bytes that came with it.
    for (;;) {
        for (size_t i = 0; i + 3 < in.n; i++) {
            if (std::memcmp(in.buf + i, "\r\n\r\n", 4) == 0) {
                if (std::memcmp(in.buf, "HTTP/1.1 101", 12) != 0) die("handshake");
                in.at = i + 4;
                return fd;
            }
        }
        if (!in.fill(fd)) die("handshake recv");
    }
}

static void ws_frame(std::string& out, unsigned char op, const char* payload, size_t n, uint32_t mask,
                     bool masked) {
    unsigned char h[14];
    size_t at = 0;
    h[at++] = (unsigned char)(0x80 | (op & 0x0f));
    unsigned char mb = masked ? 0x80 : 0;
    if (n < 126) {
        h[at++] = (unsigned char)(mb | n);
    } else if (n <= 0xffff) {
        h[at++] = (unsigned char)(mb | 126);
        h[at++] = (unsigned char)(n >> 8);
        h[at++] = (unsigned char)(n & 0xff);
    } else {
        h[at++] = (unsigned char)(mb | 127);
        for (int sh = 56; sh >= 0; sh -= 8) h[at++] = (unsigned char)((n >> sh) & 0xff);
    }
    if (masked) {
        h[at++] = (unsigned char)(mask & 0xff);
        h[at++] = (unsigned char)((mask >> 8) & 0xff);
        h[at++] = (unsigned char)((mask >> 16) & 0xff);
        h[at++] = (unsigned char)((mask >> 24) & 0xff);
    }
    out.append((char*)h, at);
    size_t base = out.size();
    out.append(payload, n);
    if (masked) {
        for (size_t i = 0; i < n; i++) out[base + i] = (char)(out[base + i] ^ (char)(mask >> ((i & 3) * 8)));
    }
}

// Length of one complete server frame at buf+at, 0 when incomplete.
static size_t ws_frame_len(const In& in) {
    const unsigned char* p = (const unsigned char*)in.buf + in.at;
    size_t avail = in.n - in.at;
    if (avail < 2) return 0;
    size_t len = p[1] & 0x7f;
    size_t head = 2;
    if (len == 126) {
        if (avail < 4) return 0;
        len = (size_t)p[2] * 256 + p[3];
        head = 4;
    } else if (len == 127) {
        if (avail < 10) return 0;
        len = 0;
        for (size_t i = 2; i < 10; i++) len = len * 256 + p[i];
        head = 10;
    }
    if (p[1] & 0x80) head += 4;  // servers must not mask, but tolerate it
    if (avail < head + len) return 0;
    return head + len;
}

static void ws_conn(const char* host, int port, int size, int pipeline, double end,
                    std::atomic<unsigned long long>& trips, std::atomic<unsigned long long>& errors) {
    In in;
    int fd = ws_connect(host, port, in);
    std::string payload((size_t)size, 'x');
    std::mt19937 rng((unsigned)std::random_device{}());
    std::string batch;
    for (int i = 0; i < pipeline; i++) ws_frame(batch, 0x1, payload.data(), payload.size(), rng(), true);
    unsigned long long done = 0;
    while (now_s() < end) {
        send_all(fd, batch.data(), batch.size());
        int got = 0;
        while (got < pipeline) {
            size_t len = ws_frame_len(in);
            if (len == 0) {
                if (!in.fill(fd)) { errors.fetch_add(1); ::close(fd); return; }
                continue;
            }
            in.at += len;
            got++;
        }
        done += (unsigned long long)pipeline;
    }
    trips.fetch_add(done);
    ::close(fd);
}

static void ws1_latency(const char* host, int port, int count) {
    In in;
    int fd = ws_connect(host, port, in);
    std::string payload = "hello";
    std::vector<double> lat;
    lat.reserve((size_t)count);
    std::mt19937 rng(12345);
    for (int i = 0; i < count; i++) {
        std::string f;
        ws_frame(f, 0x1, payload.data(), payload.size(), rng(), true);
        double t0 = now_s();
        send_all(fd, f.data(), f.size());
        for (;;) {
            size_t len = ws_frame_len(in);
            if (len > 0) { in.at += len; break; }
            if (!in.fill(fd)) die("recv");
        }
        lat.push_back(now_s() - t0);
    }
    ::close(fd);
    percentiles(lat, "ws1");
}

// ---- main ----------------------------------------------------------------

int main(int argc, char** argv) {
    if (argc < 4) die("usage: httpgen <http|http1|ws|ws1> <host> <port> ...");
    std::string mode = argv[1];
    const char* host = argv[2];
    int port = atoi(argv[3]);

    if (mode == "http1") {
        http1_latency(host, port, argc > 4 ? atoi(argv[4]) : 50000);
        return 0;
    }
    if (mode == "ws1") {
        ws1_latency(host, port, argc > 4 ? atoi(argv[4]) : 50000);
        return 0;
    }

    bool is_ws = mode == "ws";
    if (argc < (is_ws ? 8 : 7)) die("missing arguments: see the usage comment");
    int conns = atoi(argv[4]);
    int size = is_ws ? atoi(argv[5]) : 0;
    int pipeline = atoi(argv[is_ws ? 6 : 5]);
    double seconds = atof(argv[is_ws ? 7 : 6]);

    std::atomic<unsigned long long> trips{0}, errors{0};
    std::vector<std::thread> ts;
    double t0 = now_s();
    double end = t0 + seconds;
    // One thread per connection: every connection is live for the whole run.
    for (int c = 0; c < conns; c++) {
        ts.emplace_back([&]() {
            for (;;) {
                if (now_s() >= end) return;
                if (is_ws) ws_conn(host, port, size, pipeline, end, trips, errors);
                else http_conn(host, port, pipeline, end, trips, errors);
            }
        });
    }
    for (auto& t : ts) t.join();
    double dt = now_s() - t0;
    unsigned long long n = trips.load();
    std::printf("mode=%s conns=%d pipeline=%d seconds=%.3f trips=%llu rps=%.0f errors=%llu\n",
                mode.c_str(), conns, pipeline, dt, n, n / dt, errors.load());
    return 0;
}
