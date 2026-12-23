// Keep x86_64 Linux builds produced on newer glibc hosts (e.g. Ubuntu 26.04 /
// glibc 2.43) compatible with the Ubuntu 24.04 (glibc 2.39) runtime baseline
// declared in build.py. glibc 2.42/2.43 promoted several libm/libc symbols to
// new default versions while retaining older compat versions in the same DSOs.
#if defined(__linux__) && defined(__x86_64__)
#include <features.h>
#endif

#if defined(__linux__) && defined(__x86_64__) && defined(__GLIBC__)

#include <termios.h>

#define WRAP_1F(fn, ver)                                                       \
    __asm__(".symver __glibc_compat_" #fn ", " #fn "@" ver);                   \
    extern float __glibc_compat_##fn(float);                                   \
    __attribute__((visibility("hidden"))) float __wrap_##fn(float x) {         \
        return __glibc_compat_##fn(x);                                         \
    }

#define WRAP_2F(fn, ver)                                                       \
    __asm__(".symver __glibc_compat_" #fn ", " #fn "@" ver);                   \
    extern float __glibc_compat_##fn(float, float);                            \
    __attribute__((visibility("hidden"))) float __wrap_##fn(float x, float y) {\
        return __glibc_compat_##fn(x, y);                                      \
    }

#define WRAP_2D(fn, ver)                                                       \
    __asm__(".symver __glibc_compat_" #fn ", " #fn "@" ver);                   \
    extern double __glibc_compat_##fn(double, double);                         \
    __attribute__((visibility("hidden"))) double __wrap_##fn(double x,         \
                                                             double y) {       \
        return __glibc_compat_##fn(x, y);                                      \
    }

#define WRAP_IF(fn, ver)                                                       \
    __asm__(".symver __glibc_compat_" #fn ", " #fn "@" ver);                   \
    extern float __glibc_compat_##fn(int, float);                              \
    __attribute__((visibility("hidden"))) float __wrap_##fn(int n, float x) {  \
        return __glibc_compat_##fn(n, x);                                      \
    }

#define WRAP_FIP(fn, ver)                                                      \
    __asm__(".symver __glibc_compat_" #fn ", " #fn "@" ver);                   \
    extern float __glibc_compat_##fn(float, int *);                            \
    __attribute__((visibility("hidden"))) float __wrap_##fn(float x,           \
                                                            int *signp) {      \
        return __glibc_compat_##fn(x, signp);                                  \
    }

#define WRAP_GETSPEED(fn, ver)                                                 \
    __asm__(".symver __glibc_compat_" #fn ", " #fn "@" ver);                   \
    extern speed_t __glibc_compat_##fn(const struct termios *);                \
    __attribute__((visibility("hidden"))) speed_t __wrap_##fn(                 \
        const struct termios *t) {                                             \
        return __glibc_compat_##fn(t);                                         \
    }

#define WRAP_SETSPEED(fn, ver)                                                 \
    __asm__(".symver __glibc_compat_" #fn ", " #fn "@" ver);                   \
    extern int __glibc_compat_##fn(struct termios *, speed_t);                 \
    __attribute__((visibility("hidden"))) int __wrap_##fn(struct termios *t,   \
                                                          speed_t s) {         \
        return __glibc_compat_##fn(t, s);                                      \
    }

WRAP_1F(acosf, "GLIBC_2.2.5")
WRAP_1F(acoshf, "GLIBC_2.2.5")
WRAP_1F(asinf, "GLIBC_2.2.5")
WRAP_2F(atan2f, "GLIBC_2.2.5")
WRAP_1F(atanhf, "GLIBC_2.2.5")
WRAP_1F(coshf, "GLIBC_2.2.5")
WRAP_1F(j0f, "GLIBC_2.2.5")
WRAP_1F(j1f, "GLIBC_2.2.5")
WRAP_IF(jnf, "GLIBC_2.2.5")
WRAP_1F(lgammaf, "GLIBC_2.23")
WRAP_FIP(lgammaf_r, "GLIBC_2.2.5")
WRAP_1F(log10f, "GLIBC_2.2.5")
WRAP_2D(remainder, "GLIBC_2.2.5")
WRAP_2F(remainderf, "GLIBC_2.2.5")
WRAP_1F(sinhf, "GLIBC_2.2.5")
WRAP_1F(sqrtf, "GLIBC_2.2.5")
WRAP_1F(tgammaf, "GLIBC_2.2.5")
WRAP_1F(y0f, "GLIBC_2.2.5")
WRAP_1F(y1f, "GLIBC_2.2.5")
WRAP_IF(ynf, "GLIBC_2.2.5")

WRAP_GETSPEED(cfgetispeed, "GLIBC_2.2.5")
WRAP_GETSPEED(cfgetospeed, "GLIBC_2.2.5")
WRAP_SETSPEED(cfsetispeed, "GLIBC_2.2.5")
WRAP_SETSPEED(cfsetospeed, "GLIBC_2.2.5")
WRAP_SETSPEED(cfsetspeed, "GLIBC_2.2.5")

#else
#error "linux_glibc_compat.c must only be compiled for x86_64 glibc Linux"
#endif
