/*
 * serial-tcsetattr-now —— 只给 ttyGS0 串口 bash 用的 LD_PRELOAD 小垫片
 *
 * 背景：COM15 打开 readline（bash -i）后，退出时 readline 调用
 *   tcsetattr(fd, TCSADRAIN, &term_orig)
 * 要求 ttyGS0 输出排空。PC 没读 COM15 时 g_serial 的 bulk-IN 永远不排空，
 * 该调用会在内核里死等（甚至 SIGKILL 都清不掉），导致关机卡十几秒以上。
 *
 * 1) 对 /dev/ttyGS0 把 TCSADRAIN / TCSAFLUSH 降级为 TCSANOW：termios 立即生效、
 *    不等待输出排空，readline 编辑/历史功能完全不变；其他 tty（如 tty1）不动。
 * 2) 对 /dev/ttyGS0 的 write 临时加 O_NONBLOCK，输出队列满（USB 插着但 PC
 *    没读 COM15）时丢弃未读输出并返回原长度，绝不阻塞在内核 write 队列。
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

static int is_gs0(int fd)
{
    if (!isatty(fd))
        return 0;
    const char *name = ttyname(fd);
    return name && strcmp(name, "/dev/ttyGS0") == 0;
}

int tcsetattr(int fd, int optional_actions, const struct termios *termios_p)
{
    static int (*real_fn)(int, int, const struct termios *);
    if (!real_fn)
        real_fn = dlsym(RTLD_NEXT, "tcsetattr");
    if ((optional_actions == TCSADRAIN || optional_actions == TCSAFLUSH) && is_gs0(fd))
        optional_actions = TCSANOW;
    return real_fn(fd, optional_actions, termios_p);
}

ssize_t write(int fd, const void *buf, size_t count)
{
    static ssize_t (*real_fn)(int, const void *, size_t);
    if (!real_fn)
        real_fn = dlsym(RTLD_NEXT, "write");
    if (count == 0 || !is_gs0(fd))
        return real_fn(fd, buf, count);

    int fl = fcntl(fd, F_GETFL, 0);
    if (fl >= 0 && !(fl & O_NONBLOCK) && fcntl(fd, F_SETFL, fl | O_NONBLOCK) == 0) {
        ssize_t r = real_fn(fd, buf, count);
        int saved = errno;
        fcntl(fd, F_SETFL, fl);
        if (r < 0 && (saved == EAGAIN || saved == EWOULDBLOCK)) {
            errno = 0;
            return (ssize_t)count;   /* 串口队列满：丢弃，不阻塞 */
        }
        errno = saved;
        return r;
    }

    ssize_t r = real_fn(fd, buf, count);
    if (r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
        errno = 0;
        return (ssize_t)count;
    }
    return r;
}
