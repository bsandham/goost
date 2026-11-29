/* Goost's native part.
 *
 * The reactor and every socket operation are Goose; only the three things
 * Goose cannot express in terms of its own values live here:
 *
 *   - errno: a thread-local integer in libc, read through a call;
 *   - getaddrinfo: it returns a linked list of struct addrinfo, and Goose
 *     has no pointers, so the addresses are flattened into a caller array
 *     of host-byte-order IPv4 integers;
 *   - SIGPIPE: ignored once at start-up, so a peer that closes first gives
 *     EPIPE instead of killing the process.
 */
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

int gs_goost_errno(void) { return errno; }

int gs_goost_ignore_sigpipe(void) {
    signal(SIGPIPE, SIG_IGN);
    return 0;
}

int gs_goost_set_nonblock(int fd) {
    int fl = fcntl(fd, F_GETFL, 0);
    if (fl < 0) return -1;
    return fcntl(fd, F_SETFL, fl | O_NONBLOCK);
}

/* Resolve host:port to up to maxout IPv4 addresses, host byte order.
 * Returns the count, or -1 on a resolution failure. */
int gs_goost_resolve4(const char *host, int64_t hostlen, int port, uint32_t *out, int maxout) {
    char name[256];
    char service[16];
    if (hostlen <= 0 || hostlen >= (int64_t)sizeof name || maxout <= 0) return -1;
    memcpy(name, host, (size_t)hostlen);
    name[hostlen] = 0;
    snprintf(service, sizeof service, "%d", port);
    struct addrinfo hints;
    memset(&hints, 0, sizeof hints);
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo *res = NULL;
    if (getaddrinfo(name, service, &hints, &res) != 0) return -1;
    int n = 0;
    for (struct addrinfo *ai = res; ai && n < maxout; ai = ai->ai_next) {
        struct sockaddr_in *sin = (struct sockaddr_in *)ai->ai_addr;
        if (!sin || ai->ai_addrlen < (socklen_t)sizeof *sin) continue;
        out[n++] = ntohl(sin->sin_addr.s_addr);
    }
    freeaddrinfo(res);
    return n;
}
