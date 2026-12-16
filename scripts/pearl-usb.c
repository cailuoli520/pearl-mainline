// SPDX-License-Identifier: GPL-2.0-only
/* Pearl dual ACM: the log port is output-only; systemd manages the login port. */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <termios.h>
#include <unistd.h>

#define CONFIGFS "/sys/kernel/config"
#define GADGET CONFIGFS "/usb_gadget/pearl"
#define LOG_PORT "/dev/ttyGS0"
#define CAPACITY (2U * 1024 * 1024)

/* The same tmpfs follows /run into Arch. Keep the cursor across the handoff. */
struct history {
    uint64_t next_seq, end, sent;
    char data[CAPACITY];
};

static int attribute(const char *path, const char *value)
{
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0)
        return -1;
    size_t len = strlen(value);
    ssize_t n = write(fd, value, len);
    close(fd);
    return n == (ssize_t)len ? 0 : -1;
}

static int get_value(const char *path, char *value, size_t size)
{
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return -1;
    ssize_t n = read(fd, value, size - 1);
    close(fd);
    if (n < 0)
        return -1;
    value[n] = 0;
    value[strcspn(value, "\n")] = 0;
    return 0;
}

static int directory(const char *path)
{
    return mkdir(path, 0755) == 0 || errno == EEXIST ? 0 : -1;
}

static int add_acm(const char *name, const char *number)
{
    char function[160], config[160], port[192], actual[16];
    snprintf(function, sizeof(function), GADGET "/functions/acm.%s", name);
    snprintf(config, sizeof(config), GADGET "/configs/c.1/acm.%s", name);
    snprintf(port, sizeof(port), "%s/port_num", function);
    if (directory(function) || get_value(port, actual, sizeof(actual)) ||
        strcmp(actual, number))
        return -1;
    if (symlink(function, config) == 0)
        return 0;
    struct stat a, b;
    return errno == EEXIST && !stat(function, &a) && !stat(config, &b) &&
           a.st_dev == b.st_dev && a.st_ino == b.st_ino ? 0 : -1;
}

static int bind_gadget(char *udc, size_t size)
{
    if (access(CONFIGFS "/usb_gadget", F_OK) &&
        mount("configfs", CONFIGFS, "configfs", MS_NOSUID | MS_NOEXEC, NULL) &&
        errno != EBUSY)
        return -1;
    if (directory(GADGET) || get_value(GADGET "/UDC", udc, size))
        return -1;
    if (*udc)
        return 0; /* Keep the early binding and USB enumeration intact. */

    if (attribute(GADGET "/idVendor", "0x1d6b") ||
        attribute(GADGET "/idProduct", "0x0104") ||
        attribute(GADGET "/bDeviceClass", "0xef") ||
        attribute(GADGET "/bDeviceSubClass", "0x02") ||
        attribute(GADGET "/bDeviceProtocol", "0x01") ||
        directory(GADGET "/strings/0x409") ||
        attribute(GADGET "/strings/0x409/manufacturer", "Xiaomi") ||
        attribute(GADGET "/strings/0x409/product", "Pearl kernel log and login") ||
        directory(GADGET "/configs/c.1") ||
        directory(GADGET "/configs/c.1/strings/0x409") ||
        attribute(GADGET "/configs/c.1/strings/0x409/configuration", "Kernel log + login") ||
        add_acm("log", "0") || add_acm("login", "1"))
        return -1;

    /* TCPM controls the USB role. Never unbind another gadget or source VBUS. */
    DIR *dir = opendir("/sys/class/udc");
    if (!dir)
        return -1;
    struct dirent *entry;
    int rc = -1;
    while ((entry = readdir(dir))) {
        if (entry->d_name[0] == '.' || strlen(entry->d_name) >= size)
            continue;
        if (!attribute(GADGET "/UDC", entry->d_name)) {
            strcpy(udc, entry->d_name);
            rc = 0;
            break;
        }
    }
    closedir(dir);
    return rc;
}

/* /dev/kmsg has one cursor per open. A new reader starts at the oldest
 * retained record, including printk messages written before userspace. */
static int collect(int fd, struct history *log)
{
    char record[16384];
    for (unsigned int i = 0; i < 64; i++) {
        ssize_t n = read(fd, record, sizeof(record) - 1);
        if (n < 0 && (errno == EPIPE || errno == EINTR))
            continue;
        if (n < 0 && errno == EAGAIN)
            return 0;
        if (n <= 0)
            return -1;
        record[n] = 0;
        char *field = strchr(record, ',');
        if (!field)
            continue;
        uint64_t seq = strtoull(field + 1, NULL, 10);
        if (seq < log->next_seq)
            continue;
        for (ssize_t j = 0; j < n; j++) {
            if (record[j] == '\n')
                log->data[log->end++ % CAPACITY] = '\r';
            log->data[log->end++ % CAPACITY] = record[j];
        }
        log->next_seq = seq + 1;
    }
    return 0;
}

static int open_log_port(void)
{
    int fd = open(LOG_PORT, O_WRONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
    if (fd < 0)
        return -1;
    struct termios tty;
    if (tcgetattr(fd, &tty) == 0) {
        cfmakeraw(&tty);
        tty.c_cflag |= CLOCAL;
        cfsetspeed(&tty, B115200);
        if (!tcsetattr(fd, TCSANOW, &tty))
            return fd;
    }
    close(fd);
    return -1;
}

static uint64_t oldest(const struct history *log)
{
    return log->end > CAPACITY ? log->end - CAPACITY : 0;
}

static int transmit(int fd, struct history *log)
{
    if (log->sent < oldest(log))
        log->sent = oldest(log);
    size_t pos = log->sent % CAPACITY;
    size_t len = CAPACITY - pos;
    if (len > log->end - log->sent)
        len = log->end - log->sent;
    ssize_t n = write(fd, log->data + pos, len);
    if (n > 0)
        log->sent += n;
    else if (n < 0 && errno != EINTR && errno != EAGAIN)
        return -1;
    return 0;
}

#define STATE "/run/pearl-usb.ring"
#define TAKEOVER "/run/pearl-usb.systemd"

static int open_history(int early, struct history **log)
{
    int fd = open(STATE, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0)
        return -1;
    /* Only the systemd service requests ownership. The early process keeps
     * forwarding if the real root fails to mount or its init fails to exec. */
    if (!early) {
        int request = open(TAKEOVER, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (request < 0)
            return -1;
        close(request);
    }
    if (flock(fd, LOCK_EX | (early ? LOCK_NB : 0)) ||
        ftruncate(fd, sizeof(**log)))
        return -1;
    *log = mmap(NULL, sizeof(**log), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (*log == MAP_FAILED)
        return -1;
    return fd; /* Serializes updates to the shared ring and replay cursor. */
}

static int configured(const char *path)
{
    char state[32];
    return !get_value(path, state, sizeof(state)) && !strcmp(state, "configured");
}

int main(int argc, char **argv)
{
    int early = argc == 2 && !strcmp(argv[1], "early");
    if (!early && (argc != 2 || strcmp(argv[1], "system")))
        return 2;

    int kmsg = open("/dev/kmsg", O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    struct history *log;
    int history_fd = kmsg < 0 ? -1 : open_history(early, &log);
    if (history_fd < 0) {
        perror("pearl-usb: opening kernel log or runtime state");
        return 1;
    }

    char udc[128], state[192] = "";
    int port = -1;
    while (!early || access(TAKEOVER, F_OK)) {
        if (collect(kmsg, log) < 0) {
            perror("pearl-usb: reading /dev/kmsg");
            return 1;
        }
        if (!state[0] && !bind_gadget(udc, sizeof(udc)))
            snprintf(state, sizeof(state), "/sys/class/udc/%s/state", udc);

        if (port < 0 && state[0] && configured(state))
            port = open_log_port();

        struct pollfd fds[] = {
            { .fd = kmsg, .events = POLLIN },
            { .fd = port, .events = log->sent < log->end ? POLLOUT : 0 },
        };
        int ready = poll(fds, 2, early ? 100 : (port < 0 ? 500 : -1));
        if (ready < 0) {
            if (errno == EINTR)
                continue;
            return 1;
        }
        short event = fds[1].revents;
        if ((event & (POLLHUP | POLLERR | POLLNVAL)) ||
            ((event & POLLOUT) && transmit(port, log) < 0)) {
            close(port);
            port = -1;
            log->sent = oldest(log);
            state[0] = 0;
        }
    }
    /* gs_close() may wait for USB TX to drain. Let Arch open the port
     * and resume forwarding immediately, even with a slow host. */
    flock(history_fd, LOCK_UN);
    if (port >= 0)
        close(port);
    return 0;
}
