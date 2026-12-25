// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <cstddef>
#include <cstdint>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#ifdef near
#undef near
#endif
#ifdef far
#undef far
#endif
#ifdef MemoryBarrier
#undef MemoryBarrier
#endif

inline std::uint32_t bb_gettid() {
    return static_cast<std::uint32_t>(GetCurrentThreadId());
}

inline bool bb_safe_read(const void* src, void* dst, std::size_t size) {
    SIZE_T got = 0;
    return ReadProcessMemory(GetCurrentProcess(), src, dst, size, &got) != 0 && got == size;
}

inline void* bb_alloc_rwx(std::size_t size) {
    return VirtualAlloc(nullptr, size, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
}

inline bool bb_protect_rwx(void* addr, std::size_t size) {
    DWORD old_prot = 0;
    return VirtualProtect(addr, size, PAGE_EXECUTE_READWRITE, &old_prot) != 0;
}

inline bool bb_protect_rx(void* addr, std::size_t size) {
    DWORD old_prot = 0;
    return VirtualProtect(addr, size, PAGE_EXECUTE_READ, &old_prot) != 0;
}

inline bool bb_protect_rw(void* addr, std::size_t size) {
    DWORD old_prot = 0;
    return VirtualProtect(addr, size, PAGE_READWRITE, &old_prot) != 0;
}

inline bool bb_protect_none(void* addr, std::size_t size) {
    DWORD old_prot = 0;
    return VirtualProtect(addr, size, PAGE_NOACCESS, &old_prot) != 0;
}

struct Dl_info {
    const char* dli_fname;
    void* dli_fbase;
    const char* dli_sname;
    void* dli_saddr;
};

inline int dladdr(const void*, Dl_info* info) {
    if (info) {
        info->dli_fname = nullptr;
        info->dli_fbase = nullptr;
        info->dli_sname = nullptr;
        info->dli_saddr = nullptr;
    }
    return 0;
}
#else
#include <dlfcn.h>
#include <sys/mman.h>
#include <sys/uio.h>
#include <unistd.h>

inline std::uint32_t bb_gettid() {
    return static_cast<std::uint32_t>(gettid());
}

inline bool bb_safe_read(const void* src, void* dst, std::size_t size) {
    struct iovec local { dst, size };
    struct iovec remote { const_cast<void*>(src), size };
    return process_vm_readv(getpid(), &local, 1, &remote, 1, 0) == static_cast<ssize_t>(size);
}

inline void* bb_alloc_rwx(std::size_t size) {
    void* p = mmap(nullptr, size, PROT_READ | PROT_WRITE | PROT_EXEC,
                   MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    return p == MAP_FAILED ? nullptr : p;
}

inline bool bb_protect_rwx(void* addr, std::size_t size) {
    return mprotect(addr, size, PROT_READ | PROT_WRITE | PROT_EXEC) == 0;
}

inline bool bb_protect_rx(void* addr, std::size_t size) {
    return mprotect(addr, size, PROT_READ | PROT_EXEC) == 0;
}

inline bool bb_protect_rw(void* addr, std::size_t size) {
    return mprotect(addr, size, PROT_READ | PROT_WRITE) == 0;
}

inline bool bb_protect_none(void* addr, std::size_t size) {
    return mprotect(addr, size, PROT_NONE) == 0;
}
#endif
