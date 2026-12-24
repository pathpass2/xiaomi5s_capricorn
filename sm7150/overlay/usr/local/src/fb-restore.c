/*
 * fb-restore: 强制 fbdev 走一次完整 modeset（FBIOPUT_VSCREENINFO + FB_ACTIVATE_FORCE）。
 *
 * 背景：7.4 上 fbcon 保持绑定，通过 `echo 0 > /sys/class/graphics/fb0/blank`
 * 唤醒（drm_fb_helper_blank -> DPMS ON）时，DRM 原子提交只把 CRTC active 从
 * false 改成 true，msm DPU 的 encoder atomic_enable/mode_set 没有被正确执行，
 * 结果 sysfs 显示 blank=0/dpms=On 但面板实际黑屏，且 fbdev 每次 flush 都报
 *   dpu_encoder_helper_wait_for_irq: encoder is disabled ... ctl_start_irq
 * 写一次 FBIOPUT_VSCREENINFO（activate 带 FB_ACTIVATE_FORCE）会让
 * drm_fb_helper_set_par -> drm_fb_helper_restore_fbdev_mode_unlocked 重新做完整
 * modeset，encoder 被重新使能，画面恢复且不再报错。
 */
#include <fcntl.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <unistd.h>
#include <linux/fb.h>

int main(void)
{
	int fd = open("/dev/fb0", O_RDWR);
	if (fd < 0) {
		perror("open /dev/fb0");
		return 1;
	}
	struct fb_var_screeninfo var;
	if (ioctl(fd, FBIOGET_VSCREENINFO, &var) < 0) {
		perror("FBIOGET_VSCREENINFO");
		close(fd);
		return 1;
	}
	var.activate = FB_ACTIVATE_NOW | FB_ACTIVATE_FORCE;
	if (ioctl(fd, FBIOPUT_VSCREENINFO, &var) < 0) {
		perror("FBIOPUT_VSCREENINFO");
		close(fd);
		return 1;
	}
	close(fd);
	return 0;
}
