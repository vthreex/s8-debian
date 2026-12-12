#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

/* Minimal DRM & Panfrost UAPI structs (no libdrm header dependency) */
struct drm_version {
    int version_major;
    int version_minor;
    int version_patchlevel;
    size_t name_len;
    char *name;
    size_t date_len;
    char *date;
    size_t desc_len;
    char *desc;
};

struct drm_panfrost_get_param {
    uint32_t param;
    uint32_t pad;
    uint64_t value;
};

#define DRM_IOCTL_VERSION            _IOWR('d', 0x00, struct drm_version)
#define DRM_IOCTL_PANFROST_GET_PARAM _IOWR('d', 0x40 + 0x04, struct drm_panfrost_get_param)

#define DRM_PANFROST_PARAM_GPU_PROD_ID      0
#define DRM_PANFROST_PARAM_GPU_REVISION     1
#define DRM_PANFROST_PARAM_SHADER_PRESENT   2
#define DRM_PANFROST_PARAM_TILER_PRESENT    3
#define DRM_PANFROST_PARAM_L2_PRESENT       4
#define DRM_PANFROST_PARAM_STACK_PRESENT    5
#define DRM_PANFROST_PARAM_AS_PRESENT       6
#define DRM_PANFROST_PARAM_JS_PRESENT       7
#define DRM_PANFROST_PARAM_L2_FEATURES      8
#define DRM_PANFROST_PARAM_CORE_FEATURES    9
#define DRM_PANFROST_PARAM_MEM_FEATURES     11
#define DRM_PANFROST_PARAM_MMU_FEATURES     12

static uint64_t pf_param(int fd, uint32_t p)
{
    struct drm_panfrost_get_param arg = { .param = p };
    if (ioctl(fd, DRM_IOCTL_PANFROST_GET_PARAM, &arg) < 0)
        return ~0ULL;
    return arg.value;
}

static int popcount64(uint64_t x)
{
    int c = 0;
    while (x) { c += (x & 1); x >>= 1; }
    return c;
}

static void probe_node(const char *path)
{
    int fd = open(path, O_RDWR | O_CLOEXEC);
    if (fd < 0)
        return;

    char name[64] = {0}, date[64] = {0}, desc[128] = {0};
    struct drm_version ver = {
        .name_len = sizeof(name) - 1, .name = name,
        .date_len = sizeof(date) - 1, .date = date,
        .desc_len = sizeof(desc) - 1, .desc = desc,
    };

    if (ioctl(fd, DRM_IOCTL_VERSION, &ver) == 0) {
        printf("[%s] driver=%s v%d.%d.%d (%s)\n",
               path, name, ver.version_major, ver.version_minor, ver.version_patchlevel, desc);
        if (strcmp(name, "panfrost") == 0) {
            uint64_t id  = pf_param(fd, DRM_PANFROST_PARAM_GPU_PROD_ID);
            uint64_t rev = pf_param(fd, DRM_PANFROST_PARAM_GPU_REVISION);
            uint64_t sh  = pf_param(fd, DRM_PANFROST_PARAM_SHADER_PRESENT);
            uint64_t l2  = pf_param(fd, DRM_PANFROST_PARAM_L2_PRESENT);
            uint64_t js  = pf_param(fd, DRM_PANFROST_PARAM_JS_PRESENT);
            uint64_t as  = pf_param(fd, DRM_PANFROST_PARAM_AS_PRESENT);
            printf("  -> ARM Mali GPU ID: 0x%04llx (rev r%llup%llu)\n",
                   (unsigned long long)id,
                   (unsigned long long)((rev >> 12) & 0xf),
                   (unsigned long long)((rev >> 4) & 0xff));
            printf("  -> Shader Cores : %d active (mask=0x%llx)\n",
                   popcount64(sh), (unsigned long long)sh);
            printf("  -> L2 Slices    : %d (mask=0x%llx) | Job Slots: 0x%llx | MMU AS: 0x%llx\n",
                   popcount64(l2), (unsigned long long)l2,
                   (unsigned long long)js, (unsigned long long)as);
        }
    }
    close(fd);
}

int main(void)
{
    printf("=== Galaxy S8 (Exynos 8895) DRM / Mali-G71 GPU Probe ===\n");
    probe_node("/dev/dri/card0");
    probe_node("/dev/dri/card1");
    probe_node("/dev/dri/renderD128");
    probe_node("/dev/dri/renderD129");
    return 0;
}
