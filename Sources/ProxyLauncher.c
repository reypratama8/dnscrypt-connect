#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <limits.h>
#include <netinet/in.h>
#include <pwd.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef PROXY_PATH
#define PROXY_PATH "/Applications/DNSCrypt Connect.app/Contents/MacOS/dnscrypt-proxy"
#endif
#ifndef BUNDLED_PROFILE
#define BUNDLED_PROFILE "/Applications/DNSCrypt Connect.app/Contents/Resources/dnscrypt-proxy.toml"
#endif
#ifndef PROFILE_ROOT
#define PROFILE_ROOT "/Library/Application Support/DNSCrypt Connect"
#endif
#ifndef LISTEN_PORT
#define LISTEN_PORT 53
#endif

// dnscrypt-proxy 2.1.21's Darwin -child ABI expects sockets in UDP, TCP order.
enum { UDP_FD = 50, TCP_FD = 51 };

static int open_listener(int type) {
    int fd = socket(AF_INET, type, 0);
    if (fd == -1) return -1;
    struct sockaddr_in local = {
        .sin_len = sizeof(local), .sin_family = AF_INET,
        .sin_port = htons(LISTEN_PORT), .sin_addr = { .s_addr = htonl(INADDR_LOOPBACK) },
    };
    int reuse = 1;
    if ((type == SOCK_STREAM && setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse)) == -1)
        || bind(fd, (struct sockaddr *)&local, sizeof(local)) == -1
        || (type == SOCK_STREAM && listen(fd, SOMAXCONN) == -1)) {
        int error = errno;
        close(fd);
        errno = error;
        return -1;
    }
    return fd;
}

static int install_listener(int type, int target) {
    int fd = open_listener(type);
    if (fd == -1) return -1;
    int result = dup2(fd, target);
    if (fd != target) close(fd);
    return result;
}

static int valid_generation(const char *s) {
    if (strlen(s) != 36) return 0;
    for (size_t i = 0; i < 36; ++i) {
        const char *allowed = (i == 8 || i == 13 || i == 18 || i == 23) ? "-" : "0123456789ABCDEF";
        if (strchr(allowed, s[i]) == NULL) return 0;
    }
    return 1;
}

static int read_profile(const char *location, const char *prefix, char *path, size_t size) {
    char target[80];
    ssize_t length = readlink(location, target, sizeof(target) - 1);
    if (length == -1) return errno == ENOENT ? 0 : -1;
    target[length] = '\0';
    size_t prefix_length = strlen(prefix);
    if (strncmp(target, prefix, prefix_length) != 0 || !valid_generation(target + prefix_length)) {
        errno = EINVAL;
        return -1;
    }
    if (snprintf(path, size, "%s/%s/dnscrypt-proxy.toml", PROFILE_ROOT, target) >= (int)size) {
        errno = ENAMETOOLONG;
        return -1;
    }
    return 1;
}

int main(void) {
    if (geteuid() != 0) {
        fputs("The launcher requires root only to bind the loopback listeners.\n", stderr);
        return 1;
    }
    // Clear inherited descriptors before root is given any application data or path arguments.
    for (int fd = 3, limit = getdtablesize(); fd < limit; ++fd) close(fd);
    if (install_listener(SOCK_DGRAM, UDP_FD) == -1 || install_listener(SOCK_STREAM, TCP_FD) == -1) {
        perror("Bind the loopback DNS listeners");
        return 1;
    }
    // Older versions created a root-only symlink. Read its identifier only, never its config as root.
    char legacy[PATH_MAX];
    int fallback = read_profile(PROFILE_ROOT "/current", "profiles/", legacy, sizeof(legacy));
    struct passwd *account = getpwnam("nobody");
    if (account == NULL || account->pw_uid == 0 || account->pw_gid == 0
        || setgroups(0, NULL) == -1 || setgid(account->pw_gid) == -1 || setuid(account->pw_uid) == -1
        || getuid() == 0 || geteuid() == 0) {
        perror("Drop DNS proxy privileges");
        return 1;
    }

    // Resolve profile generations and start the engine only after the irreversible UID drop.
    char profile[PATH_MAX];
    int found = read_profile(PROFILE_ROOT "/settings/current", "settings/generation-", profile, sizeof(profile));
    if (found < 0 || (found == 0 && fallback < 0)) {
        perror("Read active DNS proxy profile");
        return 1;
    }
    const char *config = found ? profile : (fallback > 0 ? legacy : BUNDLED_PROFILE);
    char *const arguments[] = { (char *)PROXY_PATH, "-config", (char *)config, "-child", NULL };
    char *const environment[] = { "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=/var/empty", NULL };
    execve(PROXY_PATH, arguments, environment);
    perror("Start dnscrypt-proxy");
    return 1;
}
