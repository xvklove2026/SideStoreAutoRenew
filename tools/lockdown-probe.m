#import <Foundation/Foundation.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>
#include <errno.h>
#include <stddef.h>
#include <string.h>
#include <time.h>
#include <stdio.h>
#include <stdint.h>

static int64_t nowMS(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}
static int waitFD(int fd, short events, int64_t deadline) {
    for (;;) {
        int64_t remaining = deadline - nowMS();
        if (remaining <= 0) { errno = ETIMEDOUT; return -1; }
        struct pollfd p = { .fd = fd, .events = events };
        int r = poll(&p, 1, (int)remaining);
        if (r > 0) return 0;
        if (r == 0) { errno = ETIMEDOUT; return -1; }
        if (errno != EINTR) return -1;
    }
}
static int exactIO(int fd, void *buffer, size_t count, BOOL writing) {
    size_t offset = 0; int64_t deadline = nowMS() + 2000;
    while (offset < count) {
        if (waitFD(fd, writing ? POLLOUT : POLLIN, deadline)) return -1;
        ssize_t n = writing ? send(fd, (char *)buffer + offset, count - offset, 0)
                            : recv(fd, (char *)buffer + offset, count - offset, 0);
        if (n > 0) { offset += (size_t)n; continue; }
        if (n == 0) { errno = ECONNRESET; return -1; }
        if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) return -1;
    }
    return 0;
}
static NSString *endpoint(int fd, BOOL peer) {
    struct sockaddr_storage a = {0}; socklen_t n = sizeof(a);
    int r = peer ? getpeername(fd, (struct sockaddr *)&a, &n) : getsockname(fd, (struct sockaddr *)&a, &n);
    if (r) return @"unavailable";
    if (a.ss_family == AF_UNIX) return @"unix";
    if (a.ss_family != AF_INET) return @"other";
    struct sockaddr_in *v = (void *)&a; char text[INET_ADDRSTRLEN];
    if (!inet_ntop(AF_INET, &v->sin_addr, text, sizeof(text))) return @"unavailable";
    return [NSString stringWithFormat:@"%s:%u", text, ntohs(v->sin_port)];
}
static void probeScoped(NSString *label, const char *destination, const char *source, BOOL unixSocket, BOOL loopbackInterface) {
    NSMutableDictionary *result = [@{@"case":label, @"uid":@(getuid())} mutableCopy];
    int fd = -1; NSString *stage = @"socket"; int error = 0;
    do {
        fd = socket(unixSocket ? AF_UNIX : AF_INET, SOCK_STREAM, 0);
        if (fd < 0) break;
        int one = 1;
        stage = @"socket-options";
        if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one))) break;
        int flags = fcntl(fd, F_GETFL, 0);
        if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK)) break;
        if (loopbackInterface) {
            stage = @"bound-interface";
            unsigned int index = if_nametoindex("lo0");
            if (!index) { errno = ENXIO; break; }
            if (setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, sizeof(index))) break;
        }
        if (source) {
            stage = @"bind";
            struct sockaddr_in local = { .sin_len = sizeof(local), .sin_family = AF_INET };
            if (inet_pton(AF_INET, source, &local.sin_addr) != 1) { errno = EINVAL; break; }
            if (bind(fd, (struct sockaddr *)&local, sizeof(local))) break;
        }
        struct sockaddr_storage target = {0}; socklen_t length;
        if (unixSocket) {
            struct sockaddr_un *u = (void *)&target; u->sun_family = AF_UNIX;
            if (strlcpy(u->sun_path, destination, sizeof(u->sun_path)) >= sizeof(u->sun_path)) { errno = ENAMETOOLONG; break; }
            u->sun_len = (uint8_t)(offsetof(struct sockaddr_un, sun_path) + strlen(u->sun_path) + 1);
            length = u->sun_len;
        } else {
            struct sockaddr_in *v = (void *)&target;
            v->sin_len = sizeof(*v); v->sin_family = AF_INET; v->sin_port = htons(62078);
            if (inet_pton(AF_INET, destination, &v->sin_addr) != 1) { errno = EINVAL; break; }
            length = sizeof(*v);
        }
        stage = @"connect";
        int r = connect(fd, (struct sockaddr *)&target, length);
        if (r && errno == EINPROGRESS) {
            if (waitFD(fd, POLLOUT, nowMS() + 1500)) break;
            int e = 0; socklen_t size = sizeof(e);
            if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &size)) break;
            if (e) { errno = e; break; }
        } else if (r) break;
        result[@"local"] = endpoint(fd, NO); result[@"peer"] = endpoint(fd, YES);
        NSData *request = [NSPropertyListSerialization dataWithPropertyList:@{@"Request":@"QueryType", @"Label":@"SRA transport probe"} format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
        uint32_t size = htonl((uint32_t)request.length);
        stage = @"send-header"; if (exactIO(fd, &size, sizeof(size), YES)) break;
        stage = @"send-query"; if (exactIO(fd, (void *)request.bytes, request.length, YES)) break;
        stage = @"read-header"; if (exactIO(fd, &size, sizeof(size), NO)) break;
        size = ntohl(size); result[@"responseBytes"] = @(size);
        if (!size || size > 65536) { errno = EMSGSIZE; break; }
        NSMutableData *reply = [NSMutableData dataWithLength:size];
        stage = @"read-reply"; if (exactIO(fd, reply.mutableBytes, size, NO)) break;
        stage = @"parse-reply";
        id plist = [NSPropertyListSerialization propertyListWithData:reply options:NSPropertyListImmutable format:NULL error:NULL];
        if (![plist isKindOfClass:[NSDictionary class]]) { errno = EPROTO; break; }
        for (NSString *key in @[@"Type", @"Error", @"Request"]) {
            id value = plist[key]; if ([value isKindOfClass:[NSString class]]) result[key] = value;
        }
        result[@"queryTypeOK"] = @([plist[@"Type"] isEqual:@"com.apple.mobile.lockdown"]);
        stage = @"complete";
    } while (0);
    if (![stage isEqual:@"complete"]) error = errno;
    result[@"stage"] = stage; result[@"errno"] = @(error);
    if (fd >= 0) close(fd);
    NSData *json = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:NULL];
    puts([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String); fflush(stdout);
}
static void probe(NSString *label, const char *destination, const char *source, BOOL unixSocket) {
    probeScoped(label, destination, source, unixSocket, NO);
}
int main(void) {
    @autoreleasepool {
        probe(@"loopback-default", "127.0.0.1", NULL, NO);
        probe(@"lockdown-unix", "/var/run/lockdown.sock", NULL, YES);
        struct ifaddrs *interfaces = NULL;
        if (getifaddrs(&interfaces)) return 1;
        NSMutableSet *seen = [NSMutableSet set];
        for (struct ifaddrs *p = interfaces; p; p = p->ifa_next) {
            if (!p->ifa_addr || p->ifa_addr->sa_family != AF_INET || !(p->ifa_flags & IFF_UP)) continue;
            if (strcmp(p->ifa_name, "en0") && strncmp(p->ifa_name, "pdp_ip", 6)) continue;
            char ip[INET_ADDRSTRLEN];
            if (!inet_ntop(AF_INET, &((struct sockaddr_in *)p->ifa_addr)->sin_addr, ip, sizeof(ip))) continue;
            NSString *key = [NSString stringWithUTF8String:ip]; if ([seen containsObject:key]) continue; [seen addObject:key];
            NSString *name = [NSString stringWithUTF8String:p->ifa_name];
            probe([name stringByAppendingString:@"-direct"], ip, NULL, NO);
            probe([name stringByAppendingString:@"-bound-loopback"], "127.0.0.1", ip, NO);
            probe([name stringByAppendingString:@"-bound-alias"], "127.0.0.2", ip, NO);
            probeScoped([name stringByAppendingString:@"-lo0-bound-loopback"], "127.0.0.1", ip, NO, YES);
            probeScoped([name stringByAppendingString:@"-lo0-direct"], ip, NULL, NO, YES);
        }
        freeifaddrs(interfaces);
    }
    return 0;
}
