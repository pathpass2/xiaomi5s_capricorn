/*
 * kmsg-console —— 把内核 err/warn 日志非阻塞地转发到 COM15 (/dev/ttyGS0)
 *
 * 7.4 上不能把 ttyGS0 注册为内核 console（开机打印到 late_initcall 附近必卡死），
 * 因此在用户空间按 loglevel=4 等价级别（emerg..warn）转发内核日志。
 * 6.18 的 cmdline 已含 console=ttyGS0（内核直接输出），启动时自动跳过。
 *
 * 关键：/dev/ttyGS0 以 O_NONBLOCK 打开，输出队列满（USB 已插但 PC 没打开/没读
 * COM15）时 write 立即返回 EAGAIN，直接丢弃该条消息而绝不等待。这样无论
 * USB 插不插、PC 读不读 COM15，开机、运行、关机都不会被串口背压卡住；
 * COM15 正常打开读取时，内核 err/warn 日志照常实时可见。
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#define KMSG_PATH "/dev/kmsg"
#define MAX_LEVEL 4          /* 0=emerg .. 4=warn，与 dmesg -l emerg,...,warn 一致 */
#define LINE_CAP  8192

static const char *tty_path = "/dev/ttyGS0";
static int tty_fd = -1;

static int ensure_tty(void)
{
    if (tty_fd >= 0)
        return 0;
    tty_fd = open(tty_path, O_WRONLY | O_NONBLOCK | O_CLOEXEC);
    return tty_fd >= 0 ? 0 : -1;
}

/* 非阻塞丢弃式写：写不进就丢，绝不等待 PC 端读取 */
static void emit(const char *buf, size_t len)
{
    if (len == 0 || ensure_tty() < 0)
        return;
    ssize_t n = write(tty_fd, buf, len);
    (void)n;   /* EAGAIN / 部分写 / EPIPE 一律丢弃，不重试 */
}

/* 解析 /dev/kmsg 单行 "<lvl>,<seq>,<ts>,<flags>;<text>\n"（无尖括号），只保留正文 */
static void handle_line(char *line, size_t len)
{
    if (len < 4 || line[0] < '0' || line[0] > '9' || line[1] != ',')
        return;
    int level = line[0] - '0';
    if (level > MAX_LEVEL)
        return;
    const char *semi = memchr(line, ';', len);
    if (!semi)
        return;
    const char *text = semi + 1;
    size_t text_len = len - (size_t)(text - line);
    if (text_len == 0 || text_len + 1 > LINE_CAP)
        return;
    /* /dev/kmsg 正文不带换行，补一个 \n 保持与 dmesg 相同的逐行格式 */
    memmove(line, text, text_len);
    line[text_len] = '\n';
    emit(line, text_len + 1);
}

int main(int argc, char **argv)
{
    if (argc > 1 && argv[1][0] == '/')
        tty_path = argv[1];

    int kmsg_fd = open(KMSG_PATH, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (kmsg_fd < 0) {
        perror("open /dev/kmsg");
        return 1;
    }

    char line[LINE_CAP];
    size_t used = 0;
    char buf[4096];
    int skipped = 0;

    for (;;) {
        ssize_t n = read(kmsg_fd, buf, sizeof(buf));
        if (n > 0) {
            for (ssize_t i = 0; i < n; i++) {
                char c = buf[i];
                if (skipped) {
                    if (c == '\n')
                        skipped = 0;
                    continue;
                }
                if (c == '\n') {
                    line[used] = '\0';
                    handle_line(line, used);
                    used = 0;
                } else if (used + 1 < sizeof(line)) {
                    line[used++] = c;
                } else {
                    used = 0;
                    skipped = 1;   /* 超长行丢弃 */
                }
            }
            continue;
        }
        if (n == 0)
            break;

        if (errno == EINTR)
            continue;
        if (errno != EAGAIN && errno != EWOULDBLOCK) {
            perror("read /dev/kmsg");
            break;
        }

        /* 已追平当前日志；等待新消息（段时间隔顺带重试打开 ttyGS0） */
        struct pollfd pfd = { .fd = kmsg_fd, .events = POLLIN };
        int pr = poll(&pfd, 1, 1000);
        if (pr < 0 && errno != EINTR) {
            perror("poll /dev/kmsg");
            break;
        }
        if (pr == 0 && tty_fd < 0)
            ensure_tty();
    }

    if (tty_fd >= 0)
        close(tty_fd);
    close(kmsg_fd);
    return 0;
}
