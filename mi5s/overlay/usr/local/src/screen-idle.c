/*
 * screen-idle —— 屏幕亮着且 30 秒无本地操作时自动息屏（sm7150 / mi5s 共用）
 *
 * 设计要点：
 *  - 只读 poll(/dev/input/event*)，不 EVIOCGRAB、不吞事件：hkdm / kb-toggle /
 *    buffyboard（虚拟键盘经 uinput 注入）照常收到全部按键与触摸事件。
 *  - 只把「按键按下」（EV_KEY, value=1, 非 BTN_TOUCH）算作活动。mi5s 的触摸屏
 *    TD4322A7 在面板重新上电后可能持续上报幻影触摸（BTN_TOUCH=1 / 大量 ABS），
 *    若把触摸事件也算活动，空闲计时永远被清零、30 秒息屏就不会触发。
 *    tty1 控制台本身不靠触摸操作，虚拟键盘也是通过 uinput 发按键事件，不影响。
 *  - /dev/input 用 inotify 监听 eventN 热插拔（虚拟键盘 uinput 节点是按需创建的）。
 *  - 屏幕是否亮：优先看 /run/screenctl.state（sm7150 与 mi5s 的 screenctl 都维护），
 *    无记录按开机默认亮屏处理，再用 DRM dpms 兜底；只用 blank 不可靠
 *    （sm7150 7.4 冷启动屏亮时 blank 也可能是 4）。
 *  - 到点只调用 /usr/local/bin/screenctl off；它已处理面板下电、关光标闪烁、
 *    停虚拟键盘等既有逻辑，不重复造轮子。
 *  - 关机阶段 /run/nologin 存在时不动作，避免干扰关机。
 *
 * 用法：screen-idle [空闲秒数，默认 30] [-v]
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <time.h>
#include <unistd.h>
#include <linux/input.h>

#define IDLE_SEC_DEFAULT 30
#define MAXEV 64
#define STATE_FILE "/run/screenctl.state"
#define BLANK_FILE "/sys/class/graphics/fb0/blank"
#define DPMS_FILE "/sys/class/drm/card0-DSI-1/dpms"
#define NOLOGIN_FILE "/run/nologin"
#define SCREENCTL "/usr/local/bin/screenctl"

struct evdev_fd {
    char name[64];
    int fd;
};

static struct evdev_fd evs[MAXEV];
static int nev = 0;
static int verbose = 0;
static int idle_sec = IDLE_SEC_DEFAULT;
static volatile sig_atomic_t running = 1;

static long long now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static char *read_trim(const char *path)
{
    FILE *f = fopen(path, "r");
    if (!f)
        return NULL;
    char buf[64];
    if (!fgets(buf, sizeof(buf), f)) {
        fclose(f);
        return NULL;
    }
    fclose(f);
    size_t n = strlen(buf);
    while (n && (buf[n - 1] == '\n' || buf[n - 1] == '\r' || buf[n - 1] == ' '))
        buf[--n] = 0;
    return strdup(buf);
}

static int screen_is_on(void)
{
    char *st = read_trim(STATE_FILE);
    if (st) {
        int on = (strcmp(st, "off") != 0);
        if (verbose)
            fprintf(stderr, "screen-idle: state=%s -> %s\n", st, on ? "on" : "off");
        free(st);
        return on;
    }
    char *dp = read_trim(DPMS_FILE);
    if (dp) {
        int on = (strcmp(dp, "On") == 0);
        if (verbose)
            fprintf(stderr, "screen-idle: dpms=%s -> %s\n", dp, on ? "on" : "off");
        free(dp);
        return on;
    }
    char *bl = read_trim(BLANK_FILE);
    int on = !bl || strcmp(bl, "0") == 0;
    free(bl);
    return on;
}

static void spawn_screen_off(void)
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
        execl(SCREENCTL, "screenctl", "off", (char *)NULL);
        _exit(127);
    }
    if (verbose)
        fprintf(stderr, "screen-idle: no input for %ds, screen on -> screenctl off\n", idle_sec);
}

static void close_ev(int i)
{
    close(evs[i].fd);
    evs[i] = evs[--nev];
}

static void rescan(void)
{
    DIR *d = opendir("/dev/input");
    if (!d)
        return;
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (strncmp(de->d_name, "event", 5) != 0 ||
            strlen(de->d_name) >= sizeof(evs[0].name))
            continue;
        int dup = 0;
        for (int i = 0; i < nev; i++) {
            if (strcmp(evs[i].name, de->d_name) == 0) {
                dup = 1;
                break;
            }
        }
        if (dup || nev >= MAXEV)
            continue;
        char path[sizeof("/dev/input/") + sizeof(evs[0].name)];
        snprintf(path, sizeof(path), "/dev/input/%s", de->d_name);
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0)
            continue;
        snprintf(evs[nev].name, sizeof(evs[nev].name), "%s", de->d_name);
        evs[nev].fd = fd;
        nev++;
        if (verbose)
            fprintf(stderr, "screen-idle: watching %s\n", path);
    }
    closedir(d);
}

/* 移除已消失的 eventN（避免 poll 返回 POLLHUP 空转） */
static void prune(void)
{
    for (int i = 0; i < nev; ) {
        char path[sizeof("/dev/input/") + sizeof(evs[0].name)];
        snprintf(path, sizeof(path), "/dev/input/%s", evs[i].name);
        if (access(path, F_OK) != 0) {
            if (verbose)
                fprintf(stderr, "screen-idle: dropped %s\n", path);
            close_ev(i);
        } else {
            i++;
        }
    }
}

static void on_sigterm(int sig)
{
    (void)sig;
    running = 0;
}

int main(int argc, char **argv)
{
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "-v") == 0)
            verbose = 1;
        else {
            int v = atoi(argv[i]);
            if (v > 0)
                idle_sec = v;
        }
    }

    signal(SIGTERM, on_sigterm);
    signal(SIGINT, on_sigterm);
    signal(SIGCHLD, SIG_IGN);

    int ino = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (ino >= 0)
        inotify_add_watch(ino, "/dev/input", IN_CREATE | IN_DELETE | IN_MOVED_TO | IN_MOVED_FROM);
    rescan();

    long long last = now_ms();
    long long last_rescan = last;
    while (running) {
        long long t = now_ms();
        int left = (int)(idle_sec * 1000LL - (t - last));
        if (left < 1)
            left = 1;

        struct pollfd pfds[MAXEV + 1];
        int n = 0;
        int ino_idx = -1;
        if (ino >= 0) {
            pfds[n].fd = ino;
            pfds[n].events = POLLIN;
            pfds[n].revents = 0;
            ino_idx = n++;
        }
        for (int i = 0; i < nev; i++) {
            pfds[n].fd = evs[i].fd;
            pfds[n].events = POLLIN;
            pfds[n].revents = 0;
            n++;
        }

        int r = poll(pfds, n, left);
        if (r < 0) {
            if (errno == EINTR)
                continue;
            usleep(200000);
            continue;
        }

        int activity = 0;
        int need_rescan = 0;
        if (r > 0) {
            for (int i = 0; i < n; i++) {
                if (!pfds[i].revents)
                    continue;
                if (i == ino_idx) {
                    char buf[4096] __attribute__((aligned(8)));
                    while (read(ino, buf, sizeof(buf)) > 0)
                        ;
                    need_rescan = 1;
                    continue;
                }
                int idx = ino_idx >= 0 ? i - 1 : i;
                if (pfds[i].revents & POLLIN) {
                    struct input_event evs_buf[64];
                    ssize_t nr;
                    while ((nr = read(evs[idx].fd, evs_buf, sizeof(evs_buf))) > 0) {
                        int cnt = (int)(nr / (ssize_t)sizeof(struct input_event));
                        for (int k = 0; k < cnt; k++) {
                            if (evs_buf[k].type == EV_KEY && evs_buf[k].value == 1 &&
                                evs_buf[k].code != BTN_TOUCH)
                                activity = 1;
                        }
                    }
                }
                if (pfds[i].revents & (POLLHUP | POLLERR | POLLNVAL))
                    need_rescan = 1;
            }
        }
        if (activity) {
            last = now_ms();
            if (verbose)
                fprintf(stderr, "screen-idle: input activity\n");
        }
        if (need_rescan) {
            prune();
            rescan();
            last_rescan = now_ms();
        } else if (now_ms() - last_rescan > 5000) {
            prune();
            rescan();
            last_rescan = now_ms();
        }

        if (now_ms() - last >= idle_sec * 1000LL) {
            char *nl = read_trim(NOLOGIN_FILE);
            if (!nl) {
                if (screen_is_on())
                    spawn_screen_off();
                last = now_ms();   /* 避免同一轮连续触发 */
            } else {
                free(nl);
                break;
            }
        }
    }
    if (ino >= 0)
        close(ino);
    for (int i = 0; i < nev; i++)
        close(evs[i].fd);
    return 0;
}
