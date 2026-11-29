// The Boost.Beast HTTP side of the benchmark: the same keep-alive server as
// examples/http_server.goose, written the way Beast programs are written —
// a session object per connection in a shared_ptr, completion handlers as
// lambdas, and one io_context per thread with SO_REUSEPORT.
//
//   beast_http [port] [threads]
#include <boost/asio.hpp>
#include <boost/beast/core.hpp>
#include <boost/beast/http.hpp>
#include <sys/socket.h>

#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <string>
#include <thread>
#include <vector>

namespace asio = boost::asio;
namespace beast = boost::beast;
namespace http = beast::http;
using asio::ip::tcp;

static std::atomic<unsigned long long> g_accepted{0};
static std::atomic<unsigned long long> g_requests{0};
static std::atomic<unsigned long long> g_bytes{0};

struct Session : std::enable_shared_from_this<Session> {
    explicit Session(tcp::socket&& socket) : stream(std::move(socket)) {
        boost::system::error_code ec;
        stream.socket().set_option(tcp::no_delay(true), ec);
    }

    void start() { read(); }

    void read() {
        auto self = shared_from_this();
        // Reading straight into a message: Beast builds the parser, copies
        // the head into the message and grows the body string.
        http::async_read(stream, buffer, req,
                         [this, self](beast::error_code ec, size_t) {
                             if (ec) { return; }
                             g_requests.fetch_add(1, std::memory_order_relaxed);
                             g_bytes.fetch_add(req.body().size(), std::memory_order_relaxed);
                             // Echo the target, as the Goost server does.
                             auto res = std::make_shared<http::response<http::string_body>>(
                                 http::status::ok, req.version());
                             res->set(http::field::content_type, "text/plain");
                             res->body() = std::string(req.target());
                             res->keep_alive(req.keep_alive());
                             res->prepare_payload();
                             http::async_write(stream, *res,
                                               [this, self, res](beast::error_code ec, size_t) {
                                                   if (ec || !res->keep_alive()) { return; }
                                                   read();
                                               });
                         });
    }

    beast::tcp_stream stream;
    beast::flat_buffer buffer;
    http::request<http::string_body> req;
};

struct Server {
    explicit Server(asio::io_context& ctx, unsigned short port, bool share)
        : acceptor(ctx, tcp::endpoint(asio::ip::make_address("127.0.0.1"), port)) {
        boost::system::error_code ec;
        acceptor.set_option(asio::socket_base::reuse_address(true), ec);
        if (share) {
            int one = 1;
            setsockopt(acceptor.native_handle(), SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one));
        }
        accept();
    }

    void accept() {
        acceptor.async_accept([this](beast::error_code ec, tcp::socket socket) {
            if (!ec) {
                g_accepted.fetch_add(1, std::memory_order_relaxed);
                std::make_shared<Session>(std::move(socket))->start();
            }
            accept();
        });
    }

    tcp::acceptor acceptor;
};

static void serve(unsigned short port, bool share) {
    asio::io_context ctx(1);
    Server server(ctx, port, share);
    ctx.run();
}

int main(int argc, char** argv) {
    unsigned short port = argc > 1 ? (unsigned short)atoi(argv[1]) : 8080;
    int threads = argc > 2 ? atoi(argv[2]) : 1;
    bool share = threads > 1;
    std::vector<std::thread> ts;
    for (int i = 0; i < threads; i++) ts.emplace_back(serve, port, share);
    for (auto& t : ts) t.join();
    std::printf("beast http port=%u accepted=%llu requests=%llu\n", port, g_accepted.load(),
                g_requests.load());
    return 0;
}
