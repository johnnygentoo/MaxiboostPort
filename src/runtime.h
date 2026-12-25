#ifndef BB_RUNTIME_H
#define BB_RUNTIME_H
#include <time.h>
#include <stdint.h>
#include <stdio.h>
#include <stddef.h>
#include <string.h>
#include <setjmp.h>
#ifdef _WIN32
#include "win32_compat.h"
extern __thread jmp_buf *runtime_fault_recover;
void runtime_restart(void);
#else
#include <sys/stat.h>
static inline int bb_mkdir(const char *path, int mode) { return mkdir(path, (mode_t)mode); }
static inline char *bb_strcasestr(const char *hay, const char *needle) { return strcasestr(hay, needle); }
static inline long bb_localtime_gmtoff(time_t t, struct tm *out) {
    struct tm local;
    localtime_r(&t, &local);
    if (out) *out = local;
    return local.tm_gmtoff;
}
/* Recovery point for speculative guest memory reads on this thread (probe.c fault handler). */
extern __thread sigjmp_buf *runtime_fault_recover;
/* Restarts the game (in-game settings menu, render resolution change). */
void runtime_restart(void);
#endif
#define ABI __attribute__((sysv_abi))
typedef void (ABI *GuestCallback)(void);
void runtime_start(uint64_t capabilities);
uintptr_t runtime_resolve(const char *name, int is_data);
void runtime_report(void);
void runtime_finalize(void *dso);
uintptr_t runtime_mutex_resolve(const char *name);
void runtime_mutex_report(void);
uintptr_t runtime_memory_resolve(const char *name);
void runtime_memory_report(void);
int runtime_memory_is_mapped(uintptr_t address, uint64_t size);
/* The CPU is about to write the range outside guest code (a file read): tells the GPU side. */
void runtime_memory_note_write(uintptr_t address, uint64_t size);
void runtime_memory_note_cpu_write(uintptr_t address, uint64_t size);
void runtime_memory_prepare_cpu_write(uintptr_t address, uint64_t size);
/* bbport (frame stats): a guest thread was blocked `ns` in the runtime (0 cond, 1 mutex, 2 sema, 3 sleep). */
void runtime_wait_note(int kind, uint64_t ns);
void runtime_wait_report(double frames);
void runtime_guest_call_sites(uint64_t out[3]);
/* bbport: times the game's heap asked for more memory (posix_mmap): a sign it leaks. */
uint64_t runtime_heap_growths(void);
static inline uint64_t runtime_wait_clock(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t); return (uint64_t)t.tv_sec*1000000000+(uint64_t)t.tv_nsec; }
const char *runtime_import_name(const char *name);
uintptr_t runtime_rwlock_resolve(const char *name);
void runtime_rwlock_report(void);
void runtime_set_libc_tls(const void *data, uint64_t filesz, uint64_t memsz);
void runtime_set_module_tls(uint64_t module, const void *data, uint64_t filesz, uint64_t memsz);
void runtime_set_procparam(void *param);
/* gzport: where the linker put libc.prx (its load address differs per game; NULL without it). */
void runtime_set_libc_module(const unsigned char *base, uint64_t size);
extern const unsigned char *runtime_libc_module;
extern uint64_t runtime_libc_module_size;
/* libc.prx's malloc_stats (link_modules.py binds it by NID; NULL without it). */
void runtime_set_libc_malloc_stats(const unsigned char *function);
extern const unsigned char *runtime_libc_malloc_stats;
void **runtime_application_heap_api(void);
uintptr_t runtime_thread_resolve(const char *name);
void runtime_thread_report(void);
void runtime_set_main_tls(const void *data, uint64_t filesz, uint64_t memsz, uint64_t align);
void runtime_thread_attach_main(void);
int32_t *runtime_errno(void);
uintptr_t runtime_sema_resolve(const char *name);
void runtime_sema_report(void);
uintptr_t runtime_eventflag_resolve(const char *name);
uintptr_t runtime_fiber_resolve(const char *name);
uintptr_t runtime_process_resolve(const char *name);
uintptr_t runtime_usbd_resolve(const char *name);
int runtime_neo_mode(void);
/* BB_IMPORT_TRACE (runtime_trace.c): a logging thunk for a traced import, else target. */
uintptr_t runtime_trace_wrap(const char *symbol, uintptr_t target);
void runtime_trace_set_image(const unsigned char *image);
/* BB_GUEST_COUNT: how often given game instructions run (runtime_count.c). */
void runtime_count_install(unsigned char *image);
/* Couch co-op (runtime_pad.c): users logged in (ids[4], -1 after the last) and new logins. */
int runtime_users_logged_in(int32_t ids[4]);
int runtime_users_next_login(void);
uintptr_t runtime_process_resolve_data(const char *name);
void runtime_process_load_unwind(const char *path, const unsigned char *image);
void runtime_guest_backtrace(FILE *out);
void runtime_fiber_report(void);
uintptr_t runtime_ngs2_resolve(const char *name);
uintptr_t runtime_font_resolve(const char *name);
void runtime_font_report(void);
void runtime_ngs2_report(void);
void runtime_eventflag_report(void);
unsigned runtime_sema_waiters(uint32_t id);
uintptr_t runtime_time_resolve(const char *name);
void runtime_content_configure(const uint32_t values[5]);
uintptr_t runtime_content_resolve(const char *name);
void runtime_content_report(void);
typedef struct { const char *name; void *function; } RuntimeExport;
#define RUNTIME_LOOKUP(table, nid) runtime_lookup(table, sizeof(table)/sizeof(*(table)), nid)
const char *runtime_symbol(const char *nid);
/* Whether a scoped import ("NID#lib#module") is the one named by scoped: the NIDs are compared,
 * the library and module letters differ from one executable to another. */
static inline int runtime_nid_is(const char *name, const char *scoped) {
    size_t length=strcspn(scoped,"#");
    return !strncmp(name,scoped,length) && (name[length]=='#' || !name[length]);
}
uintptr_t runtime_lookup(const RuntimeExport *table, size_t count, const char *nid);
uintptr_t runtime_kernel_resolve(const char *name);
uintptr_t runtime_file_resolve(const char *name);
uintptr_t runtime_services_resolve(const char *name);
uintptr_t runtime_json_resolve(const char *name);
/* Online play (runtime_net.c, BB_ONLINE=1): the online module answers the network and PSN imports. */
void runtime_net_configure(const char *app0, const char *serial, const char *title, const char *version);
void runtime_net_set_sdk_version(uint32_t sdk_version);
uint64_t runtime_process_time_us(void);
int runtime_net_enabled(void);
int runtime_net_symbol(const char *symbol);
uintptr_t runtime_net_resolve(const char *name);
/* Guest threads for host code (the online module's NP threads); 0 or a positive errno value. */
int32_t runtime_thread_spawn(void **thread, void *(ABI *entry)(void *), void *argument, uint64_t stack, const char *name);
int32_t runtime_thread_join_spawned(void *thread, void **result);
void runtime_file_report(void);
void runtime_file_configure(const char *app0, const char *user);
int runtime_file_mount(const char *guest, const char *host);
void runtime_file_unmount(const char *guest);
int runtime_file_translate(const char *guest, char *out, size_t size);
int64_t runtime_file_open(const char *path, int flags, int mode);
int64_t runtime_file_close(int fd);
int64_t runtime_file_read(int fd, void *buffer, uint64_t size);
int64_t runtime_file_pread(int fd, void *buffer, uint64_t size, int64_t offset);
int64_t runtime_file_write(int fd, const void *buffer, uint64_t size);
int64_t runtime_file_lseek(int fd, int64_t offset, int whence);
int64_t runtime_file_stat(const char *path, void *guest_stat);
int64_t runtime_file_fstat(int fd, void *guest_stat);
int64_t runtime_file_getdents(int fd, char *buffer, uint64_t size, int64_t *base);
void runtime_thread_keys_cleanup(void);
/* Guest-visible errno values are FreeBSD's. */
int32_t runtime_guest_errno(int host_errno);
void *runtime_low_map(size_t size, int prot);
uintptr_t runtime_ajm_resolve(const char *name);
void runtime_ajm_report(void);
uintptr_t runtime_audio_resolve(const char *name);
void runtime_audio_report(void);
uintptr_t runtime_pad_resolve(const char *name);
void runtime_pad_report(void);
uintptr_t runtime_rtc_resolve(const char *name);
const char *runtime_file_user_dir(void);
void runtime_savedata_configure(const char *title);
uintptr_t runtime_savedata_resolve(const char *name);
void runtime_savedata_report(void);
void runtime_thread_attach_host(const char *name);
#endif
