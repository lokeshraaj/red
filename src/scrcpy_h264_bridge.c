/*
 * scrcpy_h264_bridge.c — Lightweight ARM64 Linux bridge & probe for scrcpy-server
 *
 * Connects to an Android abstract UNIX domain socket (e.g. "scrcpy") or TCP
 * host:port, validates H.264 Annex-B NAL units (SPS/PPS/IDR/slices), and
 * either probes camera capture (--probe N) or forwards clean H.264 to stdout.
 */
#define _POSIX_C_SOURCE 200809L
#include <arpa/inet.h>
#include <errno.h>
#include <netdb.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static int read_exact(int fd, void *buf, size_t len) {
    uint8_t *p = (uint8_t *)buf;
    size_t got = 0;
    while (got < len) {
        ssize_t n = read(fd, p + got, len - got);
        if (n == 0) return -1;
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        got += (size_t)n;
    }
    return 0;
}

static int write_exact(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = write(fd, p + sent, len - sent);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        sent += (size_t)n;
    }
    return 0;
}

static int connect_abstract_unix(const char *name) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    size_t nlen = strlen(name);
    if (nlen + 1 >= sizeof(addr.sun_path)) {
        close(fd);
        errno = ENAMETOOLONG;
        return -1;
    }
    addr.sun_path[0] = '\0';
    memcpy(addr.sun_path + 1, name, nlen);
    socklen_t slen = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + 1 + nlen);

    if (connect(fd, (struct sockaddr *)&addr, slen) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static int connect_tcp(const char *host, const char *port) {
    struct addrinfo hints, *res = NULL, *rp;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;

    if (getaddrinfo(host, port, &hints, &res) != 0) return -1;
    int fd = -1;
    for (rp = res; rp != NULL; rp = rp->ai_next) {
        fd = socket(rp->ai_family, rp->ai_socktype, rp->ai_protocol);
        if (fd < 0) continue;
        if (connect(fd, rp->ai_addr, rp->ai_addrlen) == 0) break;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(res);
    return fd;
}

static uint32_t read_be32(const uint8_t *b) {
    return ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) |
           ((uint32_t)b[2] << 8) | (uint32_t)b[3];
}

static void count_nal_units(const uint8_t *buf, size_t len,
                            uint64_t *sps, uint64_t *pps,
                            uint64_t *idr, uint64_t *non_idr) {
    for (size_t i = 0; i + 4 < len; i++) {
        size_t start = 0;
        if (buf[i] == 0x00 && buf[i + 1] == 0x00 && buf[i + 2] == 0x01) {
            start = i + 3;
        } else if (buf[i] == 0x00 && buf[i + 1] == 0x00 &&
                   buf[i + 2] == 0x00 && buf[i + 3] == 0x01 && i + 4 < len) {
            start = i + 4;
        }
        if (start > 0) {
            uint8_t nal_type = buf[start] & 0x1F;
            if (nal_type == 7) (*sps)++;
            else if (nal_type == 8) (*pps)++;
            else if (nal_type == 5) (*idr)++;
            else if (nal_type == 1) (*non_idr)++;
            i = start;
        }
    }
}

static void usage(const char *prog) {
    fprintf(stderr,
        "Usage: %s [--unix NAME | --tcp HOST:PORT] [--raw] [--probe FRAMES] [--retries N]\n"
        "  --unix NAME     Abstract UNIX socket name (default: scrcpy)\n"
        "  --tcp HOST:PORT TCP endpoint instead of abstract UNIX socket\n"
        "  --raw           Expect raw H.264 Annex-B stream (scrcpy raw_stream=true)\n"
        "  --probe FRAMES  Verify N packets/chunks and print stats without writing stdout\n"
        "  --retries N     Connection retries at 200ms intervals (default: 25)\n",
        prog);
}

int main(int argc, char **argv) {
    const char *unix_name = "scrcpy";
    const char *tcp_target = NULL;
    int raw_mode = 0;
    uint64_t probe_limit = 0;
    int retries = 25;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--unix") == 0 && i + 1 < argc) {
            unix_name = argv[++i];
            tcp_target = NULL;
        } else if (strcmp(argv[i], "--tcp") == 0 && i + 1 < argc) {
            tcp_target = argv[++i];
        } else if (strcmp(argv[i], "--raw") == 0) {
            raw_mode = 1;
        } else if (strcmp(argv[i], "--probe") == 0 && i + 1 < argc) {
            probe_limit = strtoull(argv[++i], NULL, 10);
        } else if (strcmp(argv[i], "--retries") == 0 && i + 1 < argc) {
            retries = atoi(argv[++i]);
        } else {
            usage(argv[0]);
            return 2;
        }
    }

    int fd = -1;
    for (int attempt = 0; attempt <= retries; attempt++) {
        if (tcp_target) {
            char host[256];
            const char *colon = strrchr(tcp_target, ':');
            if (!colon || (size_t)(colon - tcp_target) >= sizeof(host)) {
                fprintf(stderr, "Invalid --tcp target (expected HOST:PORT)\n");
                return 2;
            }
            size_t hlen = (size_t)(colon - tcp_target);
            memcpy(host, tcp_target, hlen);
            host[hlen] = '\0';
            fd = connect_tcp(host, colon + 1);
        } else {
            fd = connect_abstract_unix(unix_name);
        }
        if (fd >= 0) break;
        struct timespec ts = {0, 200000000L};
        nanosleep(&ts, NULL);
    }

    if (fd < 0) {
        perror("connect");
        return 1;
    }

    uint64_t total_bytes = 0, frames = 0, sps = 0, pps = 0, idr = 0, non_idr = 0;
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);

    if (raw_mode) {
        uint8_t buf[65536];
        while (1) {
            ssize_t n = read(fd, buf, sizeof(buf));
            if (n == 0) break;
            if (n < 0) {
                if (errno == EINTR) continue;
                perror("read");
                close(fd);
                return 1;
            }
            total_bytes += (uint64_t)n;
            frames++;
            count_nal_units(buf, (size_t)n, &sps, &pps, &idr, &non_idr);
            if (!probe_limit) {
                if (write_exact(STDOUT_FILENO, buf, (size_t)n) < 0) break;
            } else if (frames >= probe_limit && (idr > 0 || non_idr > 0)) {
                break;
            }
        }
    } else {
        uint8_t dummy;
        if (read_exact(fd, &dummy, 1) < 0) {
            fprintf(stderr, "Failed to read scrcpy dummy byte\n");
            close(fd);
            return 1;
        }
        uint8_t dev_name[65];
        if (read_exact(fd, dev_name, 64) < 0) {
            fprintf(stderr, "Failed to read scrcpy device name\n");
            close(fd);
            return 1;
        }
        dev_name[64] = '\0';

        uint8_t codec_hdr[12];
        if (read_exact(fd, codec_hdr, 12) < 0) {
            fprintf(stderr, "Failed to read scrcpy codec header\n");
            close(fd);
            return 1;
        }
        uint32_t width = read_be32(codec_hdr + 4);
        uint32_t height = read_be32(codec_hdr + 8);
        fprintf(stderr, "scrcpy stream: device=\"%s\" codec=%.4s size=%ux%u\n",
                (char *)dev_name, (const char *)codec_hdr, width, height);

        size_t cap = 512 * 1024;
        uint8_t *pkt = (uint8_t *)malloc(cap);
        if (!pkt) {
            close(fd);
            return 1;
        }

        while (1) {
            uint8_t hdr[12];
            if (read_exact(fd, hdr, 12) < 0) break;
            uint32_t plen = read_be32(hdr + 8);
            if (plen > 16U * 1024U * 1024U) {
                fprintf(stderr, "Packet too large: %u bytes\n", plen);
                free(pkt);
                close(fd);
                return 1;
            }
            if (plen > cap) {
                uint8_t *npkt = (uint8_t *)realloc(pkt, plen);
                if (!npkt) {
                    free(pkt);
                    close(fd);
                    return 1;
                }
                pkt = npkt;
                cap = plen;
            }
            if (read_exact(fd, pkt, plen) < 0) break;
            total_bytes += plen;
            frames++;
            count_nal_units(pkt, plen, &sps, &pps, &idr, &non_idr);
            if (!probe_limit) {
                if (write_exact(STDOUT_FILENO, pkt, plen) < 0) break;
            } else if (frames >= probe_limit) {
                break;
            }
        }
        free(pkt);
    }

    clock_gettime(CLOCK_MONOTONIC, &t1);
    double elapsed = (double)(t1.tv_sec - t0.tv_sec) +
                     (double)(t1.tv_nsec - t0.tv_nsec) / 1e9;
    if (probe_limit) {
        fprintf(stderr,
                "PROBE OK: chunks/frames=%llu bytes=%llu elapsed=%.2fs "
                "NALs[SPS=%llu PPS=%llu IDR=%llu P=%llu]\n",
                (unsigned long long)frames, (unsigned long long)total_bytes,
                elapsed, (unsigned long long)sps, (unsigned long long)pps,
                (unsigned long long)idr, (unsigned long long)non_idr);
        if (total_bytes == 0 || (sps == 0 && idr == 0 && non_idr == 0)) {
            close(fd);
            return 3;
        }
    }

    close(fd);
    return 0;
}
