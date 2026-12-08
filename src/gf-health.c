#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

/* A single byte request, a single ASCII status response. No remote mutation. */
enum { INVALID = 11, UNREACHABLE = 12, LOCAL_ERROR = 13 };
static const char *const states[] = {
    "HEALTHY", "DEGRADED", "UPSTREAM_DOWN", "READY", "NOT_READY"
};

static int64_t now_ms(void)
{
    struct timespec t;
    if (clock_gettime(CLOCK_BOOTTIME, &t) != 0) return -1;
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static int address(struct sockaddr_in *a, const char *ip, unsigned port)
{
    memset(a, 0, sizeof(*a));
    a->sin_family = AF_INET;
    a->sin_port = htons((uint16_t)port);
    return inet_pton(AF_INET, ip, &a->sin_addr) == 1;
}

static const char *valid_state(const char *s, size_t n)
{
    for (size_t i = 0; i < sizeof(states)/sizeof(states[0]); ++i)
        if (strlen(states[i]) == n && !memcmp(s, states[i], n)) return states[i];
    return NULL;
}

static const char *cached_state(const char *path)
{
    char buf[96], state[32], extra;
    long long stamp;
    struct stat st;
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return "NOT_READY";
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size >= (off_t)sizeof(buf)) {
        close(fd);
        return "NOT_READY";
    }
    ssize_t n = read(fd, buf, sizeof(buf)-1);
    close(fd);
    if (n <= 0) return "NOT_READY";
    buf[n] = '\0';
    if (sscanf(buf, "%31s %lld %c", state, &stamp, &extra) != 2) return "NOT_READY";
    int64_t now = now_ms();
    if (now < 0 || stamp < 0 || stamp > now || now - stamp > 3000) return "NOT_READY";
    const char *result = valid_state(state, strlen(state));
    return result ? result : "NOT_READY";
}

static int transport_error(int e)
{
    return e == ECONNREFUSED || e == EHOSTUNREACH || e == ENETUNREACH ||
           e == ETIMEDOUT ? UNREACHABLE : LOCAL_ERROR;
}

static int probe(const char *local, const char *peer, unsigned port)
{
    struct sockaddr_in src, dst;
    if (!address(&src, local, 0) || !address(&dst, peer, port)) return LOCAL_ERROR;
    int fd = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return LOCAL_ERROR;
    int rc = LOCAL_ERROR;
    if (bind(fd, (struct sockaddr *)&src, sizeof(src))) goto done;
    if (connect(fd, (struct sockaddr *)&dst, sizeof(dst))) {
        rc = transport_error(errno);
        goto done;
    }
    int64_t start = now_ms();
    if (start < 0) goto done;
    if (send(fd, "P", 1, 0) != 1) {
        rc = transport_error(errno);
        goto done;
    }
    for (;;) {
        int64_t now = now_ms();
        if (now < start) goto done;
        int64_t left = start + 50 - now;
        if (left <= 0) { rc = UNREACHABLE; break; }
        struct pollfd p = { .fd = fd, .events = POLLIN };
        int ready = poll(&p, 1, (int)left);
        if (!ready) { rc = UNREACHABLE; break; }
        if (ready < 0) { if (errno == EINTR) continue; break; }
        if (now_ms() >= start + 50) { rc = UNREACHABLE; break; }
        char buf[32];
        ssize_t n = recv(fd, buf, sizeof(buf), MSG_TRUNC);
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN) continue;
            rc = transport_error(errno);
            break;
        }
        const char *state = n <= (ssize_t)sizeof(buf) ? valid_state(buf, (size_t)n) : NULL;
        if (!state) { rc = INVALID; break; }
        puts(state);
        rc = 0;
        break;
    }
done:
    close(fd);
    return rc;
}

static int serve(const char *local, const char *peer, unsigned port, const char *cache)
{
    struct sockaddr_in src, allowed;
    if (!address(&src, local, port) || !address(&allowed, peer, 0)) return LOCAL_ERROR;
    int fd = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return LOCAL_ERROR;
    if (bind(fd, (struct sockaddr *)&src, sizeof(src))) { close(fd); return LOCAL_ERROR; }
    for (;;) {
        struct sockaddr_in sender;
        socklen_t len = sizeof(sender);
        char request[2];
        ssize_t n = recvfrom(fd, request, sizeof(request), MSG_TRUNC,
                             (struct sockaddr *)&sender, &len);
        if (n < 0) { if (errno == EINTR) continue; break; }
        if (n != 1 || request[0] != 'P' || len != sizeof(sender) ||
            sender.sin_family != AF_INET || sender.sin_addr.s_addr != allowed.sin_addr.s_addr) continue;
        const char *state = cached_state(cache);
        (void)sendto(fd, state, strlen(state), MSG_DONTWAIT, (struct sockaddr *)&sender, len);
    }
    close(fd);
    return LOCAL_ERROR;
}

int main(int argc, char **argv)
{
    if (argc != 5 && argc != 6) return LOCAL_ERROR;
    char *end;
    unsigned long port = strtoul(argv[4], &end, 10);
    if (!*argv[4] || *end || !port || port > 65535) return LOCAL_ERROR;
    if (argc == 5 && !strcmp(argv[1], "probe"))
        return probe(argv[2], argv[3], (unsigned)port);
    if (argc == 6 && !strcmp(argv[1], "serve"))
        return serve(argv[2], argv[3], (unsigned)port, argv[5]);
    return LOCAL_ERROR;
}
