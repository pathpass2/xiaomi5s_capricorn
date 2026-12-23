# tty1-6 物理控制台统一用 C.UTF-8：避免 ifconfig/nmcli 等输出中文在
# VGA 16x32 控制台字体里缺字变成乱码/问号；SSH/pts 会话仍保留
# /etc/default/locale 里的中文（zh_CN.UTF-8）。
case "$(tty 2>/dev/null)" in
  /dev/tty[1-6])
    export LANG=C.UTF-8
    export LC_ALL=C.UTF-8
    ;;
esac
