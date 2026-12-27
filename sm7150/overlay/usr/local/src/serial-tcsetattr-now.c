/*
 * serial-tcsetattr-now —— 只给 ttyGS0 串口 bash 用的 LD_PRELOAD 小垫片
 *
 * 背景：COM15 打开 readline（bash -i）后，退出时 readline 调用
 *   tcsetattr(fd, TCSADRAIN, &term_orig)
 * 要求 ttyGS0 输出排空。PC 没读 COM15 时 g_serial 的 bulk-IN 永远不排空，
 * 该调用会在内核里死等（甚至 SIGKILL 都清不掉），导致关机卡十几秒以上。
 *
 * 对 /dev/ttyGS0 把 TCSADRAIN / TCSAFLUSH 降级为 TCSANOW：termios 立即生效、
 * 不等待输出排空，readline 编辑/历史功能完全不变；其他 tty（如 tty1）不动。
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

int tcsetattr(int fd, int optional_actions, const struct termios *termios_p)
{
    static int (*real_fn)(int, int, const struct termios *);
    if (!real_fn)
        real_fn = dlsym(RTLD_NEXT, "tcsetattr");
    if ((optional_actions == TCSADRAIN || optional_actions == TCSAFLUSH) && isatty(fd)) {
        const char *name = ttyname(fd);
        if (name && strcmp(name, "/dev/ttyGS0") == 0)
            optional_actions = TCSANOW;
    }
    return real_fn(fd, optional_actions, termios_p);
}
