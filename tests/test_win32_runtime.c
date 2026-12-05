/* Windows runtime self-test: verifies TLS TEB-slot patching, <1 TiB low mappings,
 * aliased PS4 direct memory (VirtualAlloc2 + MapViewOfFile3), Win64 fibers, and
 * SysV-ABI guest threads on Windows. */
#include "runtime.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32

/* Minimal symbols expected by libbbgpu.a (normally in probe.c). */
volatile int runtime_restarting = 0;
void runtime_restart(void) { _exit(75); }
void bb_fault_wait(const char *what) { (void)what; }

/* ---- 1. Test inline TEB TLS patching (mov rax, fs:[0] -> mov rax, gs:[0x1480 + slot*8]) ---- */
static void test_tls_patch(void) {
    /* Guest function: mov rax, fs:[0]; ret */
    unsigned char *code = runtime_low_map(65536, PROT_READ | PROT_WRITE);
    assert(code != NULL);
    assert((uintptr_t)code < (UINT64_C(1) << 40));

    static const unsigned char snippet[10] = {
        0x64, 0x48, 0x8b, 0x04, 0x25, 0x00, 0x00, 0x00, 0x00, /* mov rax, fs:[0] */
        0xc3                                                  /* ret */
    };
    memcpy(code, snippet, sizeof(snippet));
    bb_win_patch_guest_tls(code, sizeof(snippet));
    assert(code[0] == 0x65); /* rewritten to gs: */

    DWORD old = 0;
    assert(VirtualProtect(code, 4096, PAGE_EXECUTE_READ, &old) != 0);
    FlushInstructionCache(GetCurrentProcess(), code, sizeof(snippet));

    runtime_thread_attach_main();
    typedef void *(ABI *ReadTlsFn)(void);
    void *tcb = ((ReadTlsFn)code)();
    assert(tcb != NULL);
    /* tcb[0] is tcb_self in FreeBSD variant II TCB layout. */
    assert(*(void **)tcb == tcb);
    printf("[PASS] Windows inline TEB TLS patching (gs:[%#x], tcb=%p)\n",
           bb_win_tls_teb_offset(), tcb);
}

/* ---- 2. Test aliased PS4 direct memory via VirtualAlloc2 + MapViewOfFile3 ---- */
static void test_direct_memory_aliasing(void) {
    typedef int32_t (ABI *AllocDirectFn)(int64_t, int64_t, uint64_t, uint64_t, int32_t, int64_t *);
    typedef int32_t (ABI *MapDirectFn)(void **, uint64_t, int32_t, int32_t, int64_t, uint64_t);
    typedef int32_t (ABI *UnmapFn)(void *, uint64_t);

    AllocDirectFn alloc_dmem = (AllocDirectFn)runtime_memory_resolve("rTXw65xmLIA#p#J");
    MapDirectFn map_dmem = (MapDirectFn)runtime_memory_resolve("L-Q3LEjIbgA#p#J");
    UnmapFn unmap_mem = (UnmapFn)runtime_memory_resolve("cQke9UuBQOk#p#J");
    assert(alloc_dmem && map_dmem && unmap_mem);

    int64_t phys = -1;
    uint64_t len = 128 * 1024; /* 128 KiB (64 KiB aligned) */
    assert(alloc_dmem(0, 512 * 1024 * 1024, len, 64 * 1024, 0, &phys) == 0);
    assert(phys >= 0);

    void *addr1 = NULL, *addr2 = NULL;
    assert(map_dmem(&addr1, len, 0x3, 0, phys, 64 * 1024) == 0);
    assert(map_dmem(&addr2, len, 0x3, 0, phys, 64 * 1024) == 0);
    assert(addr1 != NULL && addr2 != NULL && addr1 != addr2);
    assert((uintptr_t)addr1 < (UINT64_C(1) << 40));
    assert((uintptr_t)addr2 < (UINT64_C(1) << 40));

    /* Write through alias 1, verify visible through alias 2! */
    volatile uint64_t *p1 = (volatile uint64_t *)addr1;
    volatile uint64_t *p2 = (volatile uint64_t *)addr2;
    p1[0] = 0xDEADBEEFCAFEBABEull;
    p1[1024] = 0x123456789ABCDEF0ull;
    assert(p2[0] == 0xDEADBEEFCAFEBABEull);
    assert(p2[1024] == 0x123456789ABCDEF0ull);

    assert(unmap_mem(addr1, len) == 0);
    assert(unmap_mem(addr2, len) == 0);
    printf("[PASS] PS4 direct memory aliasing (addr1=%p, addr2=%p, phys=%#llx)\n",
           addr1, addr2, (unsigned long long)phys);
}

/* ---- 3. Test Win64 fibers (sceFiberInitialize / Run / ReturnToThread) ---- */
typedef int32_t (ABI *FiberInitFn)(void *, const char *, void (ABI *)(uint64_t, uint64_t),
                                   uint64_t, void *, uint64_t, const void *);
typedef int32_t (ABI *FiberRunFn)(void *, uint64_t, uint64_t *);
typedef int32_t (ABI *FiberRetFn)(uint64_t, uint64_t *);
typedef int32_t (ABI *FiberFiniFn)(void *);

static FiberRetFn g_fiber_ret;
static int g_fiber_step = 0;

static ABI void test_fiber_entry(uint64_t init_arg, uint64_t run_arg) {
    assert(init_arg == 0xAA);
    assert(run_arg == 0x11);
    g_fiber_step = 1;
    uint64_t next_arg = 0;
    assert(g_fiber_ret(0x22, &next_arg) == 0);
    assert(next_arg == 0x33);
    g_fiber_step = 2;
    assert(g_fiber_ret(0x44, NULL) == 0);
}

static void test_fibers(void) {
    FiberInitFn init = (FiberInitFn)runtime_fiber_resolve("hVYD7Ou2pCQ#p#o");
    FiberRunFn run = (FiberRunFn)runtime_fiber_resolve("a0LLrZWac0M#p#o");
    g_fiber_ret = (FiberRetFn)runtime_fiber_resolve("B0ZX2hx9DMw#p#o");
    FiberFiniFn fini = (FiberFiniFn)runtime_fiber_resolve("JeNX5F-NzQU#p#o");
    assert(init && run && g_fiber_ret && fini);

    _Alignas(16) unsigned char fiber_obj[256];
    memset(fiber_obj, 0, sizeof(fiber_obj));
    assert(init(fiber_obj, "win_test_fiber", test_fiber_entry, 0xAA, NULL, 0, NULL) == 0);

    uint64_t out1 = 0, out2 = 0;
    assert(run(fiber_obj, 0x11, &out1) == 0);
    assert(g_fiber_step == 1 && out1 == 0x22);
    assert(run(fiber_obj, 0x33, &out2) == 0);
    assert(g_fiber_step == 2 && out2 == 0x44);
    assert(fini(fiber_obj) == 0);
    printf("[PASS] PS4 fibers on Windows x64 (Run / ReturnToThread / resume)\n");
}

/* ---- 4. Test SysV-ABI guest threads on Windows ---- */
static ABI void *guest_thread_fn(void *arg) {
    uint64_t val = (uint64_t)(uintptr_t)arg;
    /* Verify stack pointer is below 1 TiB! */
    volatile int local = 0;
    assert((uintptr_t)&local < (UINT64_C(1) << 40));
    return (void *)(uintptr_t)(val + 42);
}

static void test_guest_threads(void) {
    typedef int32_t (ABI *CreateFn)(void **, void **, void *(ABI *)(void *), void *, const char *);
    typedef int32_t (ABI *JoinFn)(void *, void **);
    CreateFn create = (CreateFn)runtime_thread_resolve("OxhIB8LB-PQ#I#J");
    JoinFn join = (JoinFn)runtime_thread_resolve("h9CcP3J0oVM#I#J");
    assert(create && join);

    void *thr = NULL;
    assert(create(&thr, NULL, guest_thread_fn, (void *)(uintptr_t)100, "win_guest_thr") == 0);
    void *ret = NULL;
    assert(join(thr, &ret) == 0);
    assert((uint64_t)(uintptr_t)ret == 142);
    printf("[PASS] PS4 guest thread on <1 TiB stack + SysV ABI (ret=%llu)\n",
           (unsigned long long)(uintptr_t)ret);
}

int main(void) {
    runtime_start(1);
    test_tls_patch();
    test_direct_memory_aliasing();
    test_fibers();
    test_guest_threads();
    puts("ALL WINDOWS RUNTIME SELF-TESTS PASSED!");
    return 0;
}
#else
int main(void) { return 0; }
#endif
