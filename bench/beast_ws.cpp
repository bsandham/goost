// The Boost.Beast WebSocket side of the benchmark: the same echo server as
// examples/ws_echo.goose, written with websocket::stream.
//
//   beast_ws [port] [threads]
#include <boost/asio.hpp>
#include <boost/beast/core.hpp>
#include <boost/beast/websocket.hpp>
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
namespace websocket = beast::websocket;
using asio::ip::tcp;

static std::atomic<unsigned long long> g_accepted{0};
static std::atomic<unsigned long long> g_frames{0};
static std::atomic<unsigned long long> g_bytes{0};

struct Session : std::enable_shared_from_this<Session> {
    explicit Session(tcp::socket&& socket) : ws(std::move(socket)) {
        boost::system::error_code ec;
        ws.next_layer().socket().set_option(tcp::no_delay(true), ec);
        ws.set_option(websocket::stream_base::timeout::suggested(beast::role_type::server));
        ws.set_option(websocket::stream_base::decorator([](websocket::response_type& res) {
            res.set(boost::beast::http::field::server, "beast_ws");
        }));
    }

    void start() {
        auto self = shared_from_this();
        ws.async_accept([this, self](beast::error_code ec) {
            if (ec) { return; }
            read();
        });
    }

    void read() {
        auto self = shared_from_this();
        ws.async_read(buffer, [this, self](beast::error_code ec, size_t n) {
            if (ec) { return; }
            g_frames.fetch_add(1, std::memory_order_relaxed);
            g_bytes.fetch_add(n, std::memory_order_relaxed);
            auto out = std::make_shared<std::string>(beast::buffers_to_string(buffer.data()));
            buffer.consume(buffer.size());
            ws.text(ws.got_text());
            ws.async_write(asio::buffer(*out), [this, self, out](beast::error_code ec, size_t) {
                if (ec) { return; }
                read();
            });
        });
    }

    websocket::stream<beast::tcp_stream> ws;
    beast::flat_buffer buffer;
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
    unsigned short port = argc > 1 ? (unsigned short)atoi(argv[1]) : 8090;
    int threads = argc > 2 ? atoi(argv[2]) : 1;
    bool share = threads > 1;
    std::vector<std::thread> ts;
    for (int i = 0; i < threads; i++) ts.emplace_back(serve, port, share);
    for (auto& t : ts) t.join();
    std::printf("beast ws port=%u accepted=%llu frames=%llu\n", port, g_accepted.load(),
                g_frames.load());
    return 0;
}
