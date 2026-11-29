// A raw epoll echo server, the floor under both libraries: no sessions, no
// handlers, no allocation — just accept, read, write, re-arm. Whatever the
// two libraries cost above this line is their own bookkeeping.
//
//   raw_echo [port] [threads]
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <thread>
#include <vector>

struct Conn { int fd; char buf[32768]; };

static int listen_on(unsigned short port) {
    int fd = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
#ifdef SO_REUSEPORT
    setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof one);
#endif
    sockaddr_in sa{};
    sa.sin_family = AF_INET;
    sa.sin_port = htons(port);
    sa.sin_addr.s_addr = htonl(0x7f000001);
    if (bind(fd, (sockaddr *)&sa, sizeof sa) != 0) { perror("bind"); exit(1); }
    listen(fd, 1024);
    return fd;
}

static void loop(unsigned short port) {
    int lfd = listen_on(port);
    int ep = epoll_create1(EPOLL_CLOEXEC);
    epoll_event ev{};
    ev.events = EPOLLIN | EPOLLONESHOT;
    ev.data.fd = lfd;
    epoll_ctl(ep, EPOLL_CTL_ADD, lfd, &ev);
    std::vector<Conn> conns;
    epoll_event evs[256];
    for (;;) {
        int n = epoll_wait(ep, evs, 256, -1);
        if (n < 0) { if (errno == EINTR) continue; return; }
        for (int i = 0; i < n; i++) {
            int fd = evs[i].data.fd;
            if (fd == lfd) {
                for (;;) {
                    int c = accept4(lfd, nullptr, nullptr, SOCK_NONBLOCK | SOCK_CLOEXEC);
                    if (c < 0) break;
                    int one = 1;
                    setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
                    if ((size_t)c >= conns.size()) conns.resize((size_t)c + 1);
                    conns[c].fd = c;
                    epoll_event ce{};
                    ce.events = EPOLLIN | EPOLLONESHOT;
                    ce.data.fd = c;
                    epoll_ctl(ep, EPOLL_CTL_ADD, c, &ce);
                }
                ev.events = EPOLLIN | EPOLLONESHOT;
                ev.data.fd = lfd;
                epoll_ctl(ep, EPOLL_CTL_MOD, lfd, &ev);
                continue;
            }
            Conn *c = (size_t)fd < conns.size() && conns[fd].fd == fd ? &conns[fd] : nullptr;
            if (!c) continue;
            ssize_t r = read(fd, c->buf, sizeof c->buf);
            if (r <= 0) {
                if (r < 0 && (errno == EAGAIN || errno == EINTR)) {
                    epoll_ctl(ep, EPOLL_CTL_MOD, fd, &ev);
                    continue;
                }
                close(fd);
                c->fd = -1;
                continue;
            }
            size_t off = 0;
            while (off < (size_t)r) {
                ssize_t w = send(fd, c->buf + off, (size_t)r - off, MSG_NOSIGNAL);
                if (w > 0) { off += (size_t)w; continue; }
                if (w < 0 && (errno == EAGAIN || errno == EINTR)) continue;
                r = 0;
                break;
            }
            if (r == 0) { close(fd); c->fd = -1; continue; }
            ev.events = EPOLLIN | EPOLLONESHOT;
            ev.data.fd = fd;
            epoll_ctl(ep, EPOLL_CTL_MOD, fd, &ev);
        }
    }
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    unsigned short port = argc > 1 ? (unsigned short)atoi(argv[1]) : 9400;
    int threads = argc > 2 ? atoi(argv[2]) : 1;
    std::vector<std::thread> ts;
    for (int i = 1; i < threads; i++) ts.emplace_back(loop, port);
    loop(port);
    for (auto &t : ts) t.join();
    return 0;
}
