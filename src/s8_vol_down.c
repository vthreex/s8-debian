#include <fcntl.h>
#include <linux/input.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

/* Exit 0 if KEY_VOLUMEDOWN (114) is currently pressed on any /dev/input/eventN, else 1 */
int main(void)
{
    unsigned char keys[(KEY_MAX + 7) / 8];
    char path[64];

    for (int i = 0; i < 16; i++) {
        snprintf(path, sizeof(path), "/dev/input/event%d", i);
        int fd = open(path, O_RDONLY | O_NONBLOCK);
        if (fd < 0)
            continue;
        memset(keys, 0, sizeof(keys));
        if (ioctl(fd, EVIOCGKEY(sizeof(keys)), keys) >= 0) {
            if (keys[KEY_VOLUMEDOWN / 8] & (1 << (KEY_VOLUMEDOWN % 8))) {
                close(fd);
                return 0;
            }
        }
        close(fd);
    }
    return 1;
}
