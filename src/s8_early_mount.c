#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>

static void do_mnt(const char *src, const char *tgt, const char *fstype, unsigned long flags) {
    mkdir(tgt, 0755);
    if (mount(src, tgt, fstype, flags, NULL) != 0 && errno != EBUSY) {
        fprintf(stderr, "early-mount: %s -> %s (%s) failed: %s\n", src, tgt, fstype, strerror(errno));
    }
}

int main(void) {
    do_mnt("proc", "/proc", "proc", 0);
    do_mnt("sysfs", "/sys", "sysfs", 0);
    do_mnt("devtmpfs", "/dev", "devtmpfs", 0);
    do_mnt("devpts", "/dev/pts", "devpts", 0);
    do_mnt("tmpfs", "/run", "tmpfs", 0);
    do_mnt("tmpfs", "/tmp", "tmpfs", 0);
    do_mnt("pstore", "/sys/fs/pstore", "pstore", 0);
    return 0;
}
