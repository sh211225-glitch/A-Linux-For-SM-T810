/*
 * LD_PRELOAD helper for labwc/wlroots on the SM-T810 (Exynos 5433).
 *
 * labwc runs on the panfrost render node (Mali-T760) and scans out through
 * exynos-drm.  wlroots' linux-dmabuf check imports each client buffer into the
 * exynos-drm node to validate it, but exynos-drm rejects the non-contiguous
 * shmem buffers that panfrost allocates ("buffer chunks must be mapped
 * contiguously").  The check fails and wlroots sends Wayland protocol error 7
 * ("importing the supplied dmabufs failed") to every GL client (glmark2,
 * weston clients, Qt/GTK GL apps, ...).
 *
 * The real import into the panfrost renderer still works.  Only the failed
 * sanity-check call from labwc/libwlroots against an exynos-drm node is made
 * to return a dummy handle; closing that dummy handle is ignored.  Mesa and the
 * panfrost/EGL libraries are not touched.  A DESTROY_DUMB ioctl refused with
 * EACCES on a render node is retried as GEM_CLOSE, as Mesa kmsro does.
 *
 * Build: gcc -shared -fPIC -O2 -o t810-dmabuf-shim.so t810-dmabuf-shim.c -ldl
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>

/* Minimal libdrm/linux DRM definitions so this compiles without libdrm-dev. */
#define DRM_IOCTL_BASE 'd'
#define DRM_IOW(nr, type) _IOW(DRM_IOCTL_BASE, nr, type)
#define DRM_IOWR(nr, type) _IOWR(DRM_IOCTL_BASE, nr, type)
struct drm_gem_close {
    uint32_t handle;
    uint32_t pad;
};
struct drm_mode_destroy_dumb {
    uint32_t handle;
};
#define DRM_IOCTL_GEM_CLOSE DRM_IOW(0x09, struct drm_gem_close)
#define DRM_IOCTL_MODE_DESTROY_DUMB DRM_IOWR(0xB4, struct drm_mode_destroy_dumb)

#define FAKE_HANDLE 0x7ffffff0u

static int on_exynos(int fd)
{
    struct stat st;
    char path[96], link[128];
    ssize_t n;

    if (fstat(fd, &st) || !S_ISCHR(st.st_mode) || major(st.st_rdev) != 226)
        return 0;
    snprintf(path, sizeof path, "/sys/dev/char/%u:%u/device/driver",
             major(st.st_rdev), minor(st.st_rdev));
    n = readlink(path, link, sizeof link - 1);
    if (n <= 0)
        return 0;
    link[n] = 0;
    return strstr(link, "exynos-drm") != NULL;
}

static int allowed_caller(void *ret)
{
    Dl_info info;

    if (!dladdr(ret, &info) || !info.dli_fname)
        return 0;
    if (strstr(info.dli_fname, "libwlroots") != NULL)
        return 1;
    return strstr(info.dli_fname, ".so") == NULL;
}

int drmPrimeFDToHandle(int fd, int prime_fd, uint32_t *handle)
{
    static int (*real)(int, int, uint32_t *);
    int ret;

    if (!real)
        real = (int (*)(int, int, uint32_t *))dlsym(RTLD_NEXT, "drmPrimeFDToHandle");
    ret = real(fd, prime_fd, handle);
    if (ret && allowed_caller(__builtin_return_address(0)) && on_exynos(fd)) {
        *handle = FAKE_HANDLE;
        return 0;
    }
    return ret;
}

int drmCloseBufferHandle(int fd, uint32_t handle)
{
    static int (*real)(int, uint32_t);

    if (handle == FAKE_HANDLE)
        return 0;
    if (!real)
        real = (int (*)(int, uint32_t))dlsym(RTLD_NEXT, "drmCloseBufferHandle");
    return real(fd, handle);
}

static int render_node(int fd)
{
    struct stat st;

    return !fstat(fd, &st) && S_ISCHR(st.st_mode) && major(st.st_rdev) == 226 &&
           minor(st.st_rdev) >= 128;
}

int drmIoctl(int fd, unsigned long request, void *arg)
{
    static int (*real)(int, unsigned long, void *);
    static int told;
    int ret;

    if (!real)
        real = (int (*)(int, unsigned long, void *))dlsym(RTLD_NEXT, "drmIoctl");
    ret = real(fd, request, arg);
    if (ret && errno == EACCES && request == DRM_IOCTL_MODE_DESTROY_DUMB && render_node(fd)) {
        struct drm_gem_close close_args = {
            .handle = ((struct drm_mode_destroy_dumb *)arg)->handle,
        };
        ret = real(fd, DRM_IOCTL_GEM_CLOSE, &close_args);
        if (!told) {
            told = 1;
            fprintf(stderr, "t810-dmabuf-shim: DESTROY_DUMB refused on a render node, "
                    "closed with GEM_CLOSE instead (%s)\n", ret ? "failed" : "ok");
        }
    }
    return ret;
}

__attribute__((constructor)) static void drop_preload(void)
{
    unsetenv("LD_PRELOAD");
}
