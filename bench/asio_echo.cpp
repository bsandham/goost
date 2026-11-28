// The Boost.Asio side of the benchmark: the same echo server, written the
// way Asio programs are written — one session object per connection held by
// a shared_ptr, completion handlers as lambdas, and one io_context per
// thread with SO_REUSEPORT.
//
//   asio_echo [port] [threads]
#include <boost/asio.hpp>
#include <sys/socket.h>

#include <array>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <thread>
#include <vector>

namespace asio = boost::asio;
using asio::ip::tcp;

static std::atomic<unsigned long long> g_accepted{0};
static std::atomic<unsigned long long> g_requests{0};
static std::atomic<unsigned long long> g_bytes{0};

struct Session : std::enable_shared_from_this<Session> {
    explicit Session(tcp::socket s) : socket(std::move(s)) {
        boost::system::error_code ec;
        socket.set_option(tcp::no_delay(true), ec);
    }

    void start() { do_read(); }

    void do_read() {
        auto self = shared_from_this();
        socket.async_read_some(asio::buffer(buf), [this, self](boost::system::error_code ec, size_t n) {
            if (ec) { close(); return; }
            g_requests.fetch_add(1, std::memory_order_relaxed);
            g_bytes.fetch_add(n, std::memory_order_relaxed);
            do_write(n);
        });
    }

    void do_write(size_t n) {
        auto self = shared_from_this();
        asio::async_write(socket, asio::buffer(buf, n), [this, self](boost::system::error_code ec, size_t) {
            if (ec) { close(); return; }
            do_read();
        });
    }

    void close() {
        boost::system::error_code ec;
        socket.close(ec);
    }

    tcp::socket socket;
    std::array<char, 32768> buf;
};

struct Server {
    Server(asio::io_context &ctx, unsigned short port) : acceptor(ctx) {
        tcp::endpoint ep(tcp::v4(), port);
        acceptor.open(ep.protocol());
        acceptor.set_option(asio::socket_base::reuse_address(true));
#ifdef SO_REUSEPORT
        {
            int one = 1;
            ::setsockopt(acceptor.native_handle(), SOL_SOCKET, SO_REUSEPORT, &one, sizeof one);
        }
#endif
        acceptor.bind(ep);
        acceptor.listen(1024);
        do_accept();
    }

    void do_accept() {
        acceptor.async_accept([this](boost::system::error_code ec, tcp::socket s) {
            if (!ec) {
                g_accepted.fetch_add(1, std::memory_order_relaxed);
                std::make_shared<Session>(std::move(s))->start();
            }
            do_accept();
        });
    }

    tcp::acceptor acceptor;
};

int main(int argc, char **argv) {
    unsigned short port = argc > 1 ? (unsigned short)atoi(argv[1]) : 9200;
    int threads = argc > 2 ? atoi(argv[2]) : 1;

    std::vector<std::unique_ptr<asio::io_context>> ctxs;
    std::vector<std::thread> ts;
    for (int i = 0; i < threads; i++) ctxs.push_back(std::make_unique<asio::io_context>());
    std::vector<std::unique_ptr<Server>> servers;
    for (int i = 0; i < threads; i++) servers.push_back(std::make_unique<Server>(*ctxs[i], port));
    for (int i = 1; i < threads; i++) {
        asio::io_context *c = ctxs[i].get();
        ts.emplace_back([c] { c->run(); });
    }
    ctxs[0]->run();
    for (auto &t : ts) t.join();
    printf("accepted=%llu requests=%llu bytes=%llu\n",
           g_accepted.load(), g_requests.load(), g_bytes.load());
    return 0;
}
