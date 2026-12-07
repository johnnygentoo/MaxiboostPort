#ifndef BB_WIN32_COMPAT_H
#define BB_WIN32_COMPAT_H
#ifdef _WIN32

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <ctype.h>
#include <direct.h>
#include <errno.h>
#include <io.h>
#include <malloc.h>
#include <process.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifndef PTHREAD_RECURSIVE_MUTEX_INITIALIZER_NP
#define PTHREAD_RECURSIVE_MUTEX_INITIALIZER_NP PTHREAD_RECURSIVE_MUTEX_INITIALIZER
#endif

static inline int bb_mkdir(const char *path, int mode) {
    (void)mode;
    return _mkdir(path);
}

static inline char *bb_strcasestr(const char *hay, const char *needle) {
    if (!hay || !needle || !*needle) return (char *)hay;
    size_t nlen = strlen(needle);
    for (const char *p = hay; *p; ++p) {
        size_t i = 0;
        while (i < nlen && p[i] &&
               tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) ++i;
        if (i == nlen) return (char *)p;
    }
    return NULL;
}

static inline long bb_localtime_gmtoff(time_t t, struct tm *out) {
    struct tm local = {0};
    localtime_s(&local, &t);
    if (out) *out = local;
    TIME_ZONE_INFORMATION tzi;
    DWORD tz = GetTimeZoneInformation(&tzi);
    long bias_min = tzi.Bias;
    if (tz == TIME_ZONE_ID_DAYLIGHT && local.tm_isdst > 0) bias_min += tzi.DaylightBias;
    else if (tz == TIME_ZONE_ID_STANDARD) bias_min += tzi.StandardBias;
    return -bias_min * 60L;
}

#ifdef near
#undef near
#endif
#ifdef far
#undef far
#endif
#ifdef MemoryBarrier
#undef MemoryBarrier
#endif

#ifndef PROT_NONE
#define PROT_NONE  0x0
#define PROT_READ  0x1
#define PROT_WRITE 0x2
#define PROT_EXEC  0x4
#endif

static inline DWORD bb_win_prot(int prot) {
    if ((prot & (PROT_READ | PROT_WRITE | PROT_EXEC)) == 0) return PAGE_NOACCESS;
    if (prot & PROT_EXEC) {
        if (prot & PROT_WRITE) return PAGE_EXECUTE_READWRITE;
        return PAGE_EXECUTE_READ;
    }
    if (prot & PROT_WRITE) return PAGE_READWRITE;
    return PAGE_READONLY;
}

static inline int bb_win_safe_read(const void *src, void *dst, size_t size) {
    SIZE_T got = 0;
    return ReadProcessMemory(GetCurrentProcess(), src, dst, size, &got) != 0 && got == size;
}

static inline uint32_t bb_win_gettid(void) {
    return (uint32_t)GetCurrentThreadId();
}

static inline int bb_fsync(int fd) {
    return _commit(fd);
}

static inline int64_t bb_pread(int fd, void *buf, size_t count, int64_t offset) {
    HANDLE h = (HANDLE)_get_osfhandle(fd);
    if (h == INVALID_HANDLE_VALUE) { errno = EBADF; return -1; }
    OVERLAPPED ov;
    memset(&ov, 0, sizeof(ov));
    ov.Offset = (DWORD)(offset & 0xFFFFFFFFull);
    ov.OffsetHigh = (DWORD)((uint64_t)offset >> 32);
    DWORD got = 0;
    DWORD to_read = count > 0x7FFFFFFFu ? 0x7FFFFFFFu : (DWORD)count;
    if (!ReadFile(h, buf, to_read, &got, &ov)) {
        DWORD err = GetLastError();
        if (err == ERROR_HANDLE_EOF) return 0;
        errno = EIO;
        return -1;
    }
    return (int64_t)got;
}

static inline int64_t bb_pwrite(int fd, const void *buf, size_t count, int64_t offset) {
    HANDLE h = (HANDLE)_get_osfhandle(fd);
    if (h == INVALID_HANDLE_VALUE) { errno = EBADF; return -1; }
    OVERLAPPED ov;
    memset(&ov, 0, sizeof(ov));
    ov.Offset = (DWORD)(offset & 0xFFFFFFFFull);
    ov.OffsetHigh = (DWORD)((uint64_t)offset >> 32);
    DWORD wrote = 0;
    DWORD to_write = count > 0x7FFFFFFFu ? 0x7FFFFFFFu : (DWORD)count;
    if (!WriteFile(h, buf, to_write, &wrote, &ov)) {
        errno = EIO;
        return -1;
    }
    return (int64_t)wrote;
}

/* Windows x64 TEB->TlsSlots[0..63] lives at gs:[0x1480 + slot * 8].
 * We allocate one inline TLS slot and patch every 9-byte `mov rax, fs:[0]` or
 * `mov rax, gs:[0]` in the guest image to `mov rax, gs:[0x1480 + slot * 8]`. */
uint32_t bb_win_tls_teb_offset(void);
void bb_win_tls_set(void *tcb);
void bb_win_patch_guest_tls(unsigned char *base, uint64_t size);

static inline void bb_win_get_stack_limits(uint64_t *base, uint64_t *limit) {
    __asm__ volatile("movq %%gs:0x08, %0\n\tmovq %%gs:0x10, %1" : "=r"(*base), "=r"(*limit));
}
static inline void bb_win_set_stack_limits(uint64_t base, uint64_t limit) {
    __asm__ volatile("movq %0, %%gs:0x08\n\tmovq %1, %%gs:0x10" :: "r"(base), "r"(limit) : "memory");
}

#endif
#endif
