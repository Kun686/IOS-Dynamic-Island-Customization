#pragma once

#import "HUDHelper.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <sys/stat.h>
#include <unistd.h>

// The HUD atomically publishes a decimal PID. Open one regular file and check
// existence with signal zero; the settings process never waits for a child.
static inline IKHUDRunState IKHUDRunStateAtPath(const char *path) {
    if (!path) return IKHUDRunStateUnavailable;
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return errno == ENOENT ? IKHUDRunStateStopped : IKHUDRunStateUnavailable;
    struct stat st;
    char bytes[16];
    ssize_t count = -1;
    if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size < (off_t)sizeof(bytes)) {
        count = read(fd, bytes, sizeof(bytes));
        if (count != st.st_size) count = -1;
    }
    close(fd);
    if (count <= 0) return IKHUDRunStateUnavailable;
    if (bytes[count - 1] == '\n') --count;
    int pid = 0;
    for (ssize_t i = 0; i < count; ++i) {
        int digit = bytes[i] - '0';
        if (digit < 0 || digit > 9 || pid > (INT_MAX - digit) / 10) return IKHUDRunStateUnavailable;
        pid = pid * 10 + digit;
    }
    if (pid <= 1) return IKHUDRunStateUnavailable;
    // A mobile process can see the root HUD but lack permission to signal it.
    if (kill(pid, 0) == 0 || errno == EPERM) return IKHUDRunStateRunning;
    return errno == ESRCH ? IKHUDRunStateStopped : IKHUDRunStateUnavailable;
}
