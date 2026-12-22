/*
 * 音量下键切换 buffyboard 虚拟键盘（sm7150 无 hkdm，直接监听 evdev）。
 * 同时 poll 所有 /dev/input/event*，任意设备收到 KEY_VOLUMEDOWN 按下沿
 * (EV_KEY, code=114, value=1) 则切换 buffyboard.service。
 * 修复旧 shell 版本用阻塞 dd 读 event0 导致卡死、其他设备按键永远收不到的问题。
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <dirent.h>
#include <poll.h>
#include <linux/input.h>
#include <sys/wait.h>

#define MAXEV 32
static int fds[MAXEV];
static int nfds = 0;

static void rescan(void)
{
    DIR *d = opendir("/dev/input");
    if (!d)
        return;
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (strncmp(de->d_name, "event", 5) != 0)
            continue;
        char path[96];
        snprintf(path, sizeof(path), "/dev/input/%s", de->d_name);
        int dup = 0;
        for (int i = 0; i < nfds; i++) {
            char lk[64], tgt[256];
            snprintf(lk, sizeof(lk), "/proc/self/fd/%d", fds[i]);
            ssize_t n = readlink(lk, tgt, sizeof(tgt) - 1);
            if (n > 0) {
                tgt[n] = 0;
                if (strcmp(tgt, path) == 0) {
                    dup = 1;
                    break;
                }
            }
        }
        if (dup)
            continue;
        if (nfds >= MAXEV)
            break;
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd >= 0)
            fds[nfds++] = fd;
    }
    closedir(d);
}

static void toggle_keyboard(void)
{
    int active = (system("systemctl is-active --quiet buffyboard.service") == 0);
    pid_t p = fork();
    if (p == 0) {
        execlp("systemctl", "systemctl", active ? "stop" : "start",
               "buffyboard.service", (char *)NULL);
        _exit(127);
    }
    if (p > 0) {
        int st;
        waitpid(p, &st, 0);
    }
    /* 等待按键释放并丢弃缓冲，避免长按/重复事件连续切换 */
    usleep(300000);
    struct input_event ev[64];
    for (int i = 0; i < nfds; i++)
        while (read(fds[i], ev, sizeof(ev)) > 0)
            ;
}

int main(void)
{
    for (;;) {
        rescan();
        if (nfds == 0) {
            usleep(500000);
            continue;
        }
        struct pollfd pf[MAXEV];
        for (int i = 0; i < nfds; i++) {
            pf[i].fd = fds[i];
            pf[i].events = POLLIN;
            pf[i].revents = 0;
        }
        int r = poll(pf, nfds, 500);
        if (r <= 0)
            continue;
        int hit = 0;
        for (int i = 0; i < nfds; i++) {
            if (!(pf[i].revents & (POLLIN | POLLERR | POLLHUP)))
                continue;
            struct input_event ev[64];
            ssize_t n = read(fds[i], ev, sizeof(ev));
            if (n <= 0) {
                if (n < 0 || (pf[i].revents & (POLLERR | POLLHUP))) {
                    close(fds[i]);
                    fds[i] = fds[--nfds];
                    i--;
                }
                continue;
            }
            int cnt = (int)(n / sizeof(struct input_event));
            for (int j = 0; j < cnt; j++)
                if (ev[j].type == EV_KEY && ev[j].code == KEY_VOLUMEDOWN && ev[j].value == 1)
                    hit = 1;
        }
        if (hit)
            toggle_keyboard();
    }
    return 0;
}
