/* Offline AppContent provider for the configured base-game profile.
 * No package/DLC mounting, downloads, entitlement or license emulation; add-on folders in
 * <user>/addcont are reported as installed (see addon_list). */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "runtime.h"
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#define INVALID_ID ((int32_t)0x805a1000)
#define NOT_LOADED ((int32_t)0x805a1001)
#define PARAMETER ((int32_t)0x80d90002)
#define BUSY ((int32_t)0x80d90003)
static unsigned refs, initialized, configured;
static uint32_t parameters[5];
static unsigned queries, lists;
void runtime_content_configure(const uint32_t values[5]) {
    if (refs || initialized || (values[0]!=1 && values[0]!=3)) {
        fputs("ERROR: invalid or late content profile\n",stderr); exit(1);
    }
    memcpy(parameters,values,sizeof(parameters)); configured=1;
}
static void require_provider(void) {
    if (!configured) { fputs("STOP: AppContent needs --content-profile\n",stderr); exit(21); }
}
/* System modules: every library this eboot imports is provided by the host
 * runtime, so loading one only tracks a reference count. AppContent (0xb4)
 * additionally requires the configured content profile. */
static unsigned module_refs[0x10000];
static ABI int32_t module_load(uint16_t id) {
    if (!id) return INVALID_ID;
    if (id==0xb4) require_provider();
    if (module_refs[id]==UINT32_MAX) { fputs("STOP: module reference overflow\n",stderr); exit(21); }
    ++module_refs[id];
    if (id==0xb4) { refs=module_refs[id]; printf("Runtime: AppContent host provider loaded; references=%u\n",refs); }
    else printf("Runtime: system module 0x%x loaded (host implementation)\n",id);
    return 0;
}
static ABI int32_t module_loaded(uint16_t id) {
    if (!id) return INVALID_ID;
    return module_refs[id] ? 0 : NOT_LOADED;
}
static ABI int32_t module_unload(uint16_t id) {
    int32_t result=module_loaded(id);
    if (result) return result;
    --module_refs[id];
    if (id==0xb4) { refs=module_refs[id]; if (!refs) initialized=0; }
    return 0;
}
/* Internal system modules (ids 0x80000000 and up, libc.prx loads some at start): provided by the
 * host runtime as well; the module's start result is 0. */
static ABI int32_t module_load_internal_with_arg(uint32_t id,int32_t argc,const void *argv,uint64_t flags,int32_t *result) {
    (void)argc; (void)argv; (void)flags;
    printf("Runtime: internal system module 0x%x loaded (host implementation)\n",id);
    if (result) *result=0;
    return 0;
}
/* Download data: as much room as the console's 1 GiB of download data (sceAppContentDownloadData*). */
static ABI int32_t download_space_kb(const void *mount_point,uint64_t *space_kb) {
    (void)mount_point;
    if (!space_kb) return (int32_t)0x80D90002;
    *space_kb=1024*1024; return 0;
}
static void require_loaded(void) {
    require_provider();
    if (!refs) { fputs("STOP: AppContent called before module load\n",stderr); exit(21); }
}
static ABI int32_t content_init(const unsigned char *init,unsigned char *boot) {
    require_loaded();
    if (!init || !boot) return PARAMETER;
    if (initialized) return BUSY;
    /* Only the reserved-zero init profile is implemented. */
    for (unsigned i=0;i<32;++i) if (init[i]) return PARAMETER;
    memset(boot,0,40); initialized=1;
    puts("Runtime: AppContent initialized; offline base-game profile, no mounted add-ons");
    return 0;
}
static void require_initialized(void) {
    require_loaded();
    if (!initialized) { fputs("STOP: AppContent query before initialization\n",stderr); exit(21); }
}
static ABI int32_t param_int(uint32_t id,int32_t *out) {
    require_initialized();
    if (id>4 || !out) return PARAMETER;
    memcpy(out,&parameters[id],4); ++queries;
    printf("Runtime: AppContent parameter %u = %d\n",id,*out);
    return 0;
}
/* SceAppContentAddcontInfo: entitlement label (16 chars + NUL), padding, download status. */
#define LABEL_SIZE 17
#define ADDON_INSTALLED 4u
typedef struct { char label[LABEL_SIZE]; char padding[3]; uint32_t status; } AddonInfo;
/* Add-ons are the folders <user>/addcont/<title id>/<entitlement label> (shadPS4's layout),
 * each reported as installed. No add-on data is mounted: Bloodborne: The Old Hunters
 * (SPEXPANSIONDLC03) needs only the entitlement, its data ships with patch 1.09. Without a list
 * the count is returned, with one at most capacity entries are written. Never touch unused list
 * slots. */
static ABI int32_t addon_list(uint32_t service,void *list,uint32_t capacity,uint32_t *hits) {
    require_initialized();
    if (service) { fputs("STOP: nonzero AppContent service label unsupported\n",stderr); exit(21); }
    if ((!capacity || !list) && !hits) return PARAMETER;
    int fill=list && capacity;
    uint32_t count=0;
    char root[4096];
    snprintf(root,sizeof(root),"%s/addcont",runtime_file_user_dir());
    DIR *titles=opendir(root);
    for (struct dirent *t; titles && (t=readdir(titles));) {
        if (t->d_name[0]=='.') continue;
#ifdef _WIN32
        char title_path[4096];
        snprintf(title_path,sizeof(title_path),"%s/%s",root,t->d_name);
        DIR *labels=opendir(title_path);
        for (struct dirent *l; labels && (l=readdir(labels));) {
            struct stat entry;
            size_t n=strlen(l->d_name);
            char label_path[4096];
            snprintf(label_path,sizeof(label_path),"%s/%s",title_path,l->d_name);
            if (l->d_name[0]=='.' || n>=LABEL_SIZE || stat(label_path,&entry) ||
                !S_ISDIR(entry.st_mode) || (fill && count>=capacity)) continue;
#else
        int title=openat(dirfd(titles),t->d_name,O_RDONLY|O_DIRECTORY);
        DIR *labels=title>=0 ? fdopendir(title) : NULL;
        if (!labels && title>=0) close(title);
        for (struct dirent *l; labels && (l=readdir(labels));) {
            struct stat entry;
            size_t n=strlen(l->d_name);
            if (l->d_name[0]=='.' || n>=LABEL_SIZE || fstatat(dirfd(labels),l->d_name,&entry,0) ||
                !S_ISDIR(entry.st_mode) || (fill && count>=capacity)) continue;
#endif
            if (fill) {
                AddonInfo info;
                memset(&info,'\0',sizeof(info)); memcpy(info.label,l->d_name,n);
                info.status=ADDON_INSTALLED;
                memcpy((unsigned char *)list+(size_t)count*sizeof(info),&info,sizeof(info));
            }
            ++count;
        }
        if (labels) closedir(labels);
    }
    if (titles) closedir(titles);
    if (hits) *hits=count;
    if (count) printf("Runtime: AppContent add-ons reported installed (%s): %u\n",root,(unsigned)count);
    ++lists; return 0;
}
/* One add-on by its entitlement label: installed when <user>/addcont/<title>/<label> is a folder. */
#define ERR_ADDCONT_NOT_FOUND ((int32_t)0x80D90005)
static ABI int32_t addon_info(uint32_t service_label,const char *label,AddonInfo *info) {
    (void)service_label;
    if (!label || !info) return (int32_t)0x80D90002; /* PARAMETER */
    char root[4096];
    snprintf(root,sizeof(root),"%s/addcont",runtime_file_user_dir());
    DIR *titles=opendir(root);
    int found=0;
    for (struct dirent *t; titles && !found && (t=readdir(titles));) {
        if (t->d_name[0]=='.') continue;
        char path[8192]; struct stat entry;
        snprintf(path,sizeof(path),"%s/%s/%.16s",root,t->d_name,label);
        found=!stat(path,&entry) && S_ISDIR(entry.st_mode);
    }
    if (titles) closedir(titles);
    ++queries;
    if (!found) return ERR_ADDCONT_NOT_FOUND;
    memset(info,0,sizeof(*info)); memcpy(info->label,label,strnlen(label,LABEL_SIZE-1));
    info->status=ADDON_INSTALLED;
    return 0;
}
/* Entitlement keys decrypt add-on data, which dumps carry decrypted (and unlock-key add-ons carry
 * none): an installed add-on's key is 16 zero bytes, a missing one's is not found. MAXIBOOST ON asks
 * it for each listed add-on. */
static ABI int32_t entitlement_key(uint32_t service_label,const char *label,void *key) {
    AddonInfo info;
    if (!label || !key) return (int32_t)0x80D90002; /* PARAMETER */
    memset(key,0,16);
    return addon_info(service_label,label,&info);
}
uintptr_t runtime_content_resolve(const char *name) {
    if (runtime_nid_is(name,"m47juOmH0VE#G#H")) return (uintptr_t)addon_info;        /* sceAppContentGetAddcontInfo */
    if (runtime_nid_is(name,"XTWR0UXvcgs#G#H")) return (uintptr_t)entitlement_key;   /* sceAppContentGetEntitlementKey */
    if (runtime_nid_is(name,"g8cM39EUZ6o#M#N")) return (uintptr_t)module_load;
    if (runtime_nid_is(name,"fMP5NHUOaMk#M#N")) return (uintptr_t)module_loaded;
    if (runtime_nid_is(name,"eR2bZFAAU0Q#M#N")) return (uintptr_t)module_unload;
    if (runtime_nid_is(name,"R9lA82OraNs#c#d")) return (uintptr_t)content_init;
    if (runtime_nid_is(name,"99b82IKXpH4#c#d")) return (uintptr_t)param_int;
    if (runtime_nid_is(name,"xnd8BJzAxmk#c#d")) return (uintptr_t)addon_list;
    if (runtime_nid_is(name,"hHrGoGoNf+s#8#w")) return (uintptr_t)module_load_internal_with_arg; /* sceSysmoduleLoadModuleInternalWithArg */
    if (runtime_nid_is(name,"Gl6w5i0JokY#j#j")) return (uintptr_t)download_space_kb; /* sceAppContentDownloadDataGetAvailableSpaceKb */
    return 0;
}
void runtime_content_report(void) {
    printf("Runtime: AppContent references=%u, initialized=%u, parameter queries=%u, list queries=%u\n",refs,initialized,queries,lists);
}
