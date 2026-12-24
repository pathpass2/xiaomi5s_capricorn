/*
 * mi5s 电源键守护（evdev 直接监听 KEY_POWER）：
 *   - 短按（<3s 松开）：/usr/local/bin/volmenu key enter
 *       （菜单关闭时 = screenctl toggle 息屏/亮屏；菜单打开时 = 确认）
 *   - 长按（>=3s，按住即触发）：systemctl --no-block poweroff
 *
 * hkdm 的 power.toml 不再监听 KEY_POWER，避免重复触发；
 * logind 的 HandlePowerKey/HandlePowerKeyLongPress 均设为 ignore。
 * VT 键表（console-keys.kmap）已把 116 设为 VoidSymbol，不会往 shell 输入字符。
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <dirent.h>
#include <poll.h>
#include <time.h>
#include <linux/input.h>
#include <sys/wait.h>

#define MAXEV 32
#define POWER_LONG_MS 3000

static int fds[MAXEV];
static int nfds = 0;

static long long now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void run_argv(const char *const argv[])
{
    pid_t p = fork();
    if (p == 0) {
        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, 0);
            dup2(dn, 1);
            dup2(dn, 2);
            if (dn > 2)
                close(dn);
        }
        execvp(argv[0], (char *const *)argv);
        _exit(127);
    }
    if (p > 0) {
        int st;
        waitpid(p, &st, 0);
    }
}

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

static void menu_enter(void)
{
    const char *const cmd[] = { "/usr/local/bin/volmenu", "key", "enter", NULL };
    run_argv(cmd);
}

static void power_off(void)
{
    const char *const cmd[] = { "systemctl", "--no-block", "poweroff", NULL };
    run_argv(cmd);
}

int main(void)
{
    int power_down = 0;
    long long power_press = 0;
    int long_fired = 0;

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
        int timeout = 500;
        if (power_down && !long_fired) {
            long long left = POWER_LONG_MS - (now_ms() - power_press);
            if (left < 1)
                left = 1;
            if (left < timeout)
                timeout = (int)left;
        }
        int r = poll(pf, nfds, timeout);
        if (r > 0) {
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
                for (int j = 0; j < cnt; j++) {
                    if (ev[j].type != EV_KEY || ev[j].code != KEY_POWER)
                        continue;
                    if (ev[j].value == 1) {
                        if (!power_down) {
                            power_down = 1;
                            power_press = now_ms();
                            long_fired = 0;
                        }
                    } else if (ev[j].value == 0) {
                        if (power_down) {
                            long long held = now_ms() - power_press;
                            if (!long_fired && held >= POWER_LONG_MS) {
                                long_fired = 1;
                                power_off();
                            } else if (!long_fired) {
                                menu_enter();
                            }
                            power_down = 0;
                            long_fired = 0;
                        }
                    }
                }
            }
        }
        if (power_down && !long_fired && now_ms() - power_press >= POWER_LONG_MS) {
            long_fired = 1;
            power_off();
        }
    }
    return 0;
}
