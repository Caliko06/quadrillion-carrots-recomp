// Fast O(1) dlsym lookup for lib_burst_generated.bundle (2,755 exported MD5-hash symbols).
// Unity calls dlsym() repeatedly during startup (f=8), spending ~100-170 ms inside dyld3::MachOFile::trieWalk.
// Walking LC_SYMTAB once on dlopen() into an 8192-slot open-addressing hash table cuts lookup from ~50 us to ~15 ns.
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>

#define BURST_SYM_CAP 8192u
#define BURST_SYM_MASK (BURST_SYM_CAP - 1u)

typedef struct {
    const char *name;   // points into Mach-O __LINKEDIT string table (skipping leading '_')
    uint64_t hash;
    void *addr;
} BurstSymSlot;

static struct {
    BurstSymSlot tab[BURST_SYM_CAP];
    void *handles[4];
    int nhandles;
    _Atomic int ready;
    _Atomic uint64_t hits, misses;
    unsigned count;
    double index_ms;
    pthread_mutex_t lock;
} burstsym = { .lock = PTHREAD_MUTEX_INITIALIZER };

static inline uint64_t burstsym_hash(const char *s) {
    uint64_t h = 14695981039346656037ull;
    while (*s) { h ^= (unsigned char)*s++; h *= 1099511628211ull; }
    return h ? h : 1;
}

static inline int burstsym_is_hex32(const char *s) {
    for (int i = 0; i < 32; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return 0;
    }
    return s[32] == 0;
}

static void burstsym_index_image(const struct mach_header_64 *mh, intptr_t slide) {
    const uint8_t *p = (const uint8_t *)(mh + 1);
    const struct symtab_command *symtab = NULL;
    const struct segment_command_64 *linkedit = NULL, *text = NULL;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmd == LC_SYMTAB) symtab = (const struct symtab_command *)lc;
        else if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (!strcmp(seg->segname, "__LINKEDIT")) linkedit = seg;
            else if (!strcmp(seg->segname, "__TEXT")) text = seg;
        }
        p += lc->cmdsize;
    }
    if (!symtab || !linkedit || !text) return;
    uintptr_t linkedit_base = (uintptr_t)slide + linkedit->vmaddr - linkedit->fileoff;
    const struct nlist_64 *syms = (const struct nlist_64 *)(linkedit_base + symtab->symoff);
    const char *strs = (const char *)(linkedit_base + symtab->stroff);
    unsigned added = 0;
    for (uint32_t i = 0; i < symtab->nsyms; i++) {
        const struct nlist_64 *s = &syms[i];
        if (!(s->n_type & N_EXT)) continue;
        if ((s->n_type & N_TYPE) != N_SECT) continue;
        if (s->n_un.n_strx >= symtab->strsize) continue;
        const char *name = strs + s->n_un.n_strx;
        if (name[0] == '_') name++;
        if (!name[0]) continue;
        uint64_t h = burstsym_hash(name);
        uint32_t idx = (uint32_t)(h & BURST_SYM_MASK);
        while (burstsym.tab[idx].name) {
            if (burstsym.tab[idx].hash == h && !strcmp(burstsym.tab[idx].name, name)) break;
            idx = (idx + 1u) & BURST_SYM_MASK;
        }
        if (!burstsym.tab[idx].name) {
            burstsym.tab[idx].name = name;
            burstsym.tab[idx].hash = h;
            burstsym.tab[idx].addr = (void *)(s->n_value + (uintptr_t)slide);
            added++;
        }
    }
    burstsym.count = added;
    atomic_store_explicit(&burstsym.ready, 1, memory_order_release);
}

static void burstsym_try_index(void *h) {
    pthread_mutex_lock(&burstsym.lock);
    int seen = 0;
    for (int i = 0; i < burstsym.nhandles; i++) if (burstsym.handles[i] == h) seen = 1;
    if (!seen && burstsym.nhandles < 4) burstsym.handles[burstsym.nhandles++] = h;
    if (!atomic_load_explicit(&burstsym.ready, memory_order_relaxed)) {
        double t0 = CACurrentMediaTime();
        uint32_t n = _dyld_image_count();
        for (uint32_t i = 0; i < n; i++) {
            const char *name = _dyld_get_image_name(i);
            if (name && strstr(name, "lib_burst_generated")) {
                burstsym_index_image((const struct mach_header_64 *)_dyld_get_image_header(i), _dyld_get_image_vmaddr_slide(i));
                burstsym.index_ms = (CACurrentMediaTime() - t0) * 1e3;
                break;
            }
        }
    }
    pthread_mutex_unlock(&burstsym.lock);
}

static void *burst_dlopen(const char *path, int mode) {
    void *h = dlopen(path, mode);
    if (h && path && strstr(path, "lib_burst_generated")) burstsym_try_index(h);
    return h;
}

static void *burst_dlsym(void *handle, const char *sym) {
    if (sym && atomic_load_explicit(&burstsym.ready, memory_order_acquire)) {
        int match = 0;
        for (int i = 0; i < burstsym.nhandles; i++) if (burstsym.handles[i] == handle) { match = 1; break; }
        if (match || (handle == RTLD_DEFAULT && burstsym_is_hex32(sym))) {
            uint64_t h = burstsym_hash(sym);
            uint32_t idx = (uint32_t)(h & BURST_SYM_MASK);
            while (burstsym.tab[idx].name) {
                if (burstsym.tab[idx].hash == h && !strcmp(burstsym.tab[idx].name, sym)) {
                    atomic_fetch_add_explicit(&burstsym.hits, 1, memory_order_relaxed);
                    return burstsym.tab[idx].addr;
                }
                idx = (idx + 1u) & BURST_SYM_MASK;
            }
            atomic_fetch_add_explicit(&burstsym.misses, 1, memory_order_relaxed);
            if (match) return NULL;   // symbol does not exist in lib_burst_generated; skip slow trieWalk!
        }
    }
    return dlsym(handle, sym);
}

static void burstsym_install(void) {
    box_on_exit(^{
        if (burstsym.count || burstsym.hits)
            fprintf(stderr, "macplayer: burstsym indexed %u symbols in %.2f ms; dlsym hits %llu, misses %llu\n",
                    burstsym.count, burstsym.index_ms,
                    (unsigned long long)atomic_load(&burstsym.hits),
                    (unsigned long long)atomic_load(&burstsym.misses));
    });
}

__attribute__((used, section("__DATA,__interpose")))
static const struct { void *replacement, *original; } burst_dlopen_interpose = { (void *)burst_dlopen, (void *)dlopen };
__attribute__((used, section("__DATA,__interpose")))
static const struct { void *replacement, *original; } burst_dlsym_interpose = { (void *)burst_dlsym, (void *)dlsym };
