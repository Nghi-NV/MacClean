#include "cscan.h"
#include <errno.h>
#include <fcntl.h>
#include <fnmatch.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/param.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <unistd.h>

#define CHUNK 65536u
#define MAXCHUNK 4096u          // 268M folders
#define BUFSZ (256 << 10)
#define PATHCAP 4096
#define F_ONPATH 0x100u         // an ancestor of a path group
#define F_REMOVED 0x200u
#define LINKKEY (1ull << 63)

typedef struct {
    const char *name;
    _Atomic int64_t size;
    uint32_t parent, sib;
    _Atomic uint32_t child;
    uint8_t group, prio;
    _Atomic uint16_t flags;
} Node;

/// Blocks shared by several files (APFS clones, hard links). Charged once, to the lowest `tie`,
/// so repeated scans attribute them to the same folder.
typedef struct { uint64_t key, tie; int64_t bytes; uint32_t dir, settled; } Shared;

typedef struct { uint32_t *v; size_t n, cap; } Stack;
typedef struct { char *path; uint8_t id, prio; } PathGroup;
typedef struct { char *glob, *marker; uint8_t id, inside; } NameGroup;
typedef struct Block { struct Block *next; char data[]; } Block;

struct cs_scan {
    char *root;
    dev_t dev;
    bool skip;
    Node *_Atomic chunks[MAXCHUNK];
    _Atomic uint32_t next;
    pthread_mutex_t mu;
    pthread_cond_t cv;
    Stack q[2];
    size_t pending;             // queued + being read
    int threads;
    atomic_bool cancel;
    PathGroup pg[256]; int npg;
    NameGroup ng[32]; int nng;
    _Atomic int64_t gsize[256], gpending[256];
    atomic_bool gseen[256];
    _Atomic int64_t bytes, files, dirs, denied;
    Block *blocks;
    pthread_mutex_t tmu;        // guards the table
    Shared *table; size_t tcap, tused;
    struct Worker *workers; int nworkers;
    atomic_bool ready;
};

typedef struct Worker {
    cs_scan *s;
    pthread_t th;
    char *buf, *arena;
    size_t left;
    uint32_t idx, idxend;
    Shared *sh; size_t nsh, csh;
    uint32_t *kids; size_t ckids;
    Block *blocks;
} Worker;

typedef struct { const char *name; uint32_t err, type, mnt, links, refs; dev_t dev; uint64_t id, clone; int64_t alloc; } Item;

static void *xrealloc(void *p, size_t n) { p = realloc(p, n); if (!p) abort(); return p; }
static inline Node *at(cs_scan *s, uint32_t i) { return &atomic_load_explicit(&s->chunks[i / CHUNK], memory_order_acquire)[i % CHUNK]; }

static uint32_t new_node(Worker *w, uint32_t parent, const char *name) {
    cs_scan *s = w->s;
    if (w->idx == w->idxend) {
        w->idx = atomic_fetch_add(&s->next, 256);
        w->idxend = w->idx + 256;
        uint32_t c = w->idx / CHUNK;
        if (c >= MAXCHUNK) abort();
        if (!atomic_load(&s->chunks[c])) {
            Node *fresh = calloc(CHUNK, sizeof(Node)), *none = NULL;
            if (!fresh) abort();
            if (!atomic_compare_exchange_strong(&s->chunks[c], &none, fresh)) free(fresh);
        }
    }
    size_t n = strlen(name) + 1;
    if (w->left < n) {
        size_t cap = n > 65536 ? n : 65536;
        Block *b = xrealloc(NULL, sizeof(Block) + cap);
        b->next = w->blocks; w->blocks = b;
        w->arena = b->data; w->left = cap;
    }
    memcpy(w->arena, name, n);
    uint32_t i = w->idx++;
    Node *d = at(s, i);
    d->name = w->arena; d->parent = parent; d->sib = CS_NONE; d->prio = 1;
    atomic_store(&d->child, CS_NONE);
    w->arena += n; w->left -= n;
    return i;
}

static void charge(cs_scan *s, uint32_t i, int64_t b) {
    atomic_fetch_add_explicit(&s->bytes, b, memory_order_relaxed);
    atomic_fetch_add_explicit(&s->gsize[at(s, i)->group], b, memory_order_relaxed);
    for (; i != CS_NONE; i = at(s, i)->parent) atomic_fetch_add_explicit(&at(s, i)->size, b, memory_order_relaxed);
}

// MARK: - Directory reading

static int bulk(int fd, char *buf) {
    struct attrlist al = { .bitmapcount = ATTR_BIT_MAP_COUNT };
    al.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_FILEID;
    al.dirattr = ATTR_DIR_MOUNTSTATUS;
    al.fileattr = ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE;
    al.forkattr = ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT;
    int n;
    do n = getattrlistbulk(fd, &al, buf, BUFSZ, FSOPT_ATTR_CMN_EXTENDED); while (n < 0 && errno == EINTR);
    return n;
}

#define TAKE(set, bit, dst) if ((set) & (bit)) { memcpy(&(dst), p, sizeof(dst)); p += sizeof(dst); }
static char *parse(char *e, Item *it) {
    uint32_t len;
    attribute_set_t r;
    memcpy(&len, e, 4);
    char *p = e + 4;
    memcpy(&r, p, sizeof r); p += sizeof r;
    *it = (Item){ .name = "", .links = 1 };
    TAKE(r.commonattr, ATTR_CMN_ERROR, it->err)
    if (r.commonattr & ATTR_CMN_NAME) {
        attrreference_t a;
        memcpy(&a, p, sizeof a);
        it->name = p + a.attr_dataoffset; p += sizeof a;
    }
    TAKE(r.commonattr, ATTR_CMN_DEVID, it->dev)
    TAKE(r.commonattr, ATTR_CMN_OBJTYPE, it->type)
    TAKE(r.commonattr, ATTR_CMN_FILEID, it->id)
    TAKE(r.dirattr, ATTR_DIR_MOUNTSTATUS, it->mnt)
    TAKE(r.fileattr, ATTR_FILE_LINKCOUNT, it->links)
    TAKE(r.fileattr, ATTR_FILE_ALLOCSIZE, it->alloc)
    TAKE(r.forkattr, ATTR_CMNEXT_CLONEID, it->clone)
    TAKE(r.forkattr, ATTR_CMNEXT_CLONE_REFCNT, it->refs)
    return e + len;
}

/// Fills the sharing key if the file's blocks are shared; `dirid` is the folder's inode.
static bool shared_key(const Item *it, int fd, uint64_t *dirid, uint64_t *key, uint64_t *tie) {
    if (it->alloc <= 0) return false;
    if (it->links > 1) {
        struct stat st;
        if (!*dirid && fstat(fd, &st) == 0) *dirid = st.st_ino;
        *key = it->id | LINKKEY; *tie = *dirid;
        return true;
    }
    if (it->refs > 1 && it->clone) { *key = it->clone & ~LINKKEY; *tie = it->id; return true; }
    return false;
}

static void classify(Worker *w, int fd, Node *d, Node *k, const char *path, size_t plen) {
    cs_scan *s = w->s;
    k->group = d->group; k->prio = d->prio;
    if (atomic_load(&d->flags) & F_ONPATH) {
        size_t base = plen == 1 ? 0 : plen, n = strlen(k->name);
        k->prio = d->group ? d->prio : 1;
        for (int g = 0; g < s->npg; g++) {
            const char *t = s->pg[g].path;
            if (strncmp(t, path, base) || t[base] != '/' || strncmp(t + base + 1, k->name, n)) continue;
            char end = t[base + 1 + n];
            if (end == 0) { k->group = s->pg[g].id; k->prio = s->pg[g].prio; }
            else if (end == '/') { atomic_fetch_or(&k->flags, F_ONPATH); if (s->pg[g].prio == 0) k->prio = 0; }
        }
    }
    for (int g = 0; g < s->nng; g++) {
        if (k->group != s->ng[g].inside || fnmatch(s->ng[g].glob, k->name, FNM_CASEFOLD)) continue;
        if (s->ng[g].marker) {
            char rel[1200];
            snprintf(rel, sizeof rel, "%s/%s", k->name, s->ng[g].marker);
            if (faccessat(fd, rel, F_OK, AT_SYMLINK_NOFOLLOW)) continue;
        }
        k->group = s->ng[g].id;
        break;
    }
    if (s->skip && !strcmp(d->name, "Library") && (!strcmp(k->name, "Containers") || !strcmp(k->name, "Group Containers")))
        atomic_fetch_or(&k->flags, CS_LOCKED);
}

static void deny(cs_scan *s, Node *d) { atomic_fetch_or(&d->flags, CS_DENIED); atomic_fetch_add(&s->denied, 1); }

static void read_dir(Worker *w, uint32_t di) {
    cs_scan *s = w->s;
    Node *d = at(s, di);
    char path[PATHCAP];
    int plen = cs_path(s, di, path, PATHCAP);
    int fd = plen < 0 ? -1 : open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) { if (plen < 0 || errno != ENOENT) deny(s, d); return; }

    int64_t sum = 0, files = 0;
    uint64_t dirid = 0;
    size_t nk = 0;
    uint32_t head = CS_NONE;
    for (int n; (n = bulk(fd, w->buf)) != 0;) {
        if (n < 0) { deny(s, d); break; }
        char *e = w->buf;
        for (int i = 0; i < n; i++) {
            Item it;
            e = parse(e, &it);
            if (it.err) continue;
            if (it.type == VDIR) {
                if (it.dev != s->dev || (it.mnt & (DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER))) continue;
                uint32_t ki = new_node(w, di, it.name);
                Node *k = at(s, ki);
                classify(w, fd, d, k, path, (size_t)plen);
                k->sib = head; head = ki;
                if (atomic_load(&k->flags) & CS_LOCKED) continue;
                if (k->prio == CS_ON_DEMAND && k->group != d->group) continue;
                if (nk == w->ckids) w->kids = xrealloc(w->kids, (w->ckids = w->ckids ? w->ckids * 2 : 256) * sizeof(uint32_t));
                w->kids[nk++] = ki;
                atomic_store_explicit(&s->gseen[k->group], true, memory_order_relaxed);
                atomic_fetch_add_explicit(&s->gpending[k->group], 1, memory_order_relaxed);
            } else {
                Shared sh = { .bytes = it.alloc, .dir = di };
                files++;
                if (shared_key(&it, fd, &dirid, &sh.key, &sh.tie)) {
                    if (w->nsh == w->csh) w->sh = xrealloc(w->sh, (w->csh = w->csh ? w->csh * 2 : 1024) * sizeof(Shared));
                    w->sh[w->nsh++] = sh;
                } else sum += it.alloc;
            }
        }
    }
    close(fd);
    atomic_store_explicit(&d->child, head, memory_order_release);
    atomic_fetch_add_explicit(&s->files, files, memory_order_relaxed);
    atomic_fetch_add_explicit(&s->dirs, 1, memory_order_relaxed);
    if (sum) charge(s, di, sum);
    if (nk) {
        pthread_mutex_lock(&s->mu);
        for (size_t i = 0; i < nk; i++) {
            Stack *q = &s->q[at(s, w->kids[i])->prio != 0];
            if (q->n == q->cap) q->v = xrealloc(q->v, (q->cap = q->cap ? q->cap * 2 : 4096) * sizeof(uint32_t));
            q->v[q->n++] = w->kids[i];
        }
        s->pending += nk;
        pthread_cond_broadcast(&s->cv);
        pthread_mutex_unlock(&s->mu);
    }
}

static void *work(void *arg) {
    Worker *w = arg;
    cs_scan *s = w->s;
    uint32_t batch[16];
    size_t n = 0;
    pthread_setname_np("cscan");
    pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);   // full speed on an idle Mac, gives way to the user's apps otherwise
    for (;;) {
        pthread_mutex_lock(&s->mu);
        s->pending -= n;
        n = 0;
        if (!s->pending) pthread_cond_broadcast(&s->cv);
        Stack *q;
        for (;;) {
            q = s->q[0].n || !s->q[1].n ? &s->q[0] : &s->q[1];
            if (q->n || !s->pending || atomic_load(&s->cancel)) break;
            pthread_cond_wait(&s->cv, &s->mu);
        }
        if (!q->n || atomic_load(&s->cancel)) { pthread_mutex_unlock(&s->mu); return NULL; }
        size_t take = q->n / (size_t)(s->threads * 2) + 1;
        if (take > 16) take = 16;
        while (n < take) batch[n++] = q->v[--q->n];
        pthread_mutex_unlock(&s->mu);
        for (size_t i = 0; i < n; i++) {
            if (atomic_load_explicit(&s->cancel, memory_order_relaxed)) break;
            read_dir(w, batch[i]);
            atomic_fetch_sub(&s->gpending[at(s, batch[i])->group], 1);
        }
    }
}

// MARK: - Shared blocks

static Shared *slot(cs_scan *s, uint64_t key) {
    size_t i = (key * 11400714819323198485ull) >> 20 & (s->tcap - 1);
    while (s->table[i].key && s->table[i].key != key) i = (i + 1) & (s->tcap - 1);
    return &s->table[i];
}

/// Charges the shared blocks seen since the last call. Callers guarantee no folder is being read.
static void settle(cs_scan *s) {
    size_t fresh = 0;
    for (int i = 0; i < s->nworkers; i++) fresh += s->workers[i].nsh;
    pthread_mutex_lock(&s->tmu);
    Shared *old = s->table;
    size_t ocap = s->tcap;
    s->tcap = 1024;
    while (s->tcap < (s->tused + fresh) * 2) s->tcap *= 2;
    s->table = calloc(s->tcap, sizeof(Shared));   // untouched pages cost nothing
    if (!s->table) abort();
    for (size_t i = 0; i < ocap; i++) {
        if (!old[i].key) continue;
        // Its owner was dropped: whichever copy is read next pays for the blocks
        if (old[i].dir == CS_NONE || atomic_load(&at(s, old[i].dir)->flags) & F_REMOVED) s->tused--;
        else *slot(s, old[i].key) = old[i];
    }
    free(old);
    for (int i = 0; i < s->nworkers; i++) {
        Worker *w = &s->workers[i];
        for (size_t j = 0; j < w->nsh; j++) {
            Shared *x = &w->sh[j], *t = slot(s, x->key);
            if (!t->key) s->tused++;
            if (!t->key || (!t->settled && x->tie < t->tie)) *t = *x;
        }
        w->nsh = 0;
    }
    for (size_t i = 0; i < s->tcap; i++) {
        Shared *t = &s->table[i];
        if (t->key && !t->settled) { t->settled = 1; charge(s, t->dir, t->bytes); }
    }
    pthread_mutex_unlock(&s->tmu);
    atomic_store(&s->ready, true);
}

// MARK: - API

cs_scan *cs_new(const char *root, bool skip) {
    struct stat st;
    if (lstat(root, &st) || !S_ISDIR(st.st_mode)) return NULL;
    cs_scan *s = calloc(1, sizeof *s);
    if (!s) abort();
    s->root = strdup(root); s->dev = st.st_dev; s->skip = skip;
    pthread_mutex_init(&s->mu, NULL);
    pthread_cond_init(&s->cv, NULL);
    pthread_mutex_init(&s->tmu, NULL);
    Worker w = { .s = s };
    uint32_t r = new_node(&w, CS_NONE, s->root);
    atomic_store(&at(s, r)->flags, F_ONPATH);
    s->blocks = w.blocks;
    return s;
}

void cs_add_path_group(cs_scan *s, uint8_t id, const char *path, uint8_t prio) {
    if (s->npg < 256) s->pg[s->npg++] = (PathGroup){ strdup(path), id, prio > 2 ? 2 : prio };
}
void cs_add_name_group(cs_scan *s, uint8_t id, uint8_t inside, const char *glob, const char *marker) {
    if (s->nng < 32) s->ng[s->nng++] = (NameGroup){ strdup(glob), marker ? strdup(marker) : NULL, id, inside };
}

static void run_from(cs_scan *s, uint32_t seed, int threads) {
    // Never download iCloud placeholders just to measure them
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    s->threads = threads < 1 ? 1 : threads > 64 ? 64 : threads;
    if (!s->q[0].cap) s->q[0].v = xrealloc(NULL, (s->q[0].cap = 4096) * sizeof(uint32_t));
    s->q[0].v[0] = seed; s->q[0].n = 1;
    s->pending = 1;
    atomic_fetch_add(&s->gpending[at(s, seed)->group], 1);
    Worker w[64] = {0};
    int started = 0;
    s->workers = w; s->nworkers = s->threads;
    for (int i = 0; i < s->threads; i++) {
        w[i].s = s;
        w[i].buf = xrealloc(NULL, BUFSZ);
        if (pthread_create(&w[i].th, NULL, work, &w[i])) { free(w[i].buf); break; }
        started++;
    }
    for (int i = 0; i < started; i++) pthread_join(w[i].th, NULL);
    if (!atomic_load(&s->cancel)) settle(s);
    s->workers = NULL; s->nworkers = 0;
    for (int i = 0; i < started; i++) {
        while (w[i].blocks) { Block *b = w[i].blocks; w[i].blocks = b->next; b->next = s->blocks; s->blocks = b; }
        free(w[i].buf); free(w[i].sh); free(w[i].kids);
    }
}

void cs_run(cs_scan *s, int threads) { run_from(s, 0, threads); }

void cs_cancel(cs_scan *s) {
    pthread_mutex_lock(&s->mu);
    atomic_store(&s->cancel, true);
    pthread_cond_broadcast(&s->cv);
    pthread_mutex_unlock(&s->mu);
}

void cs_free(cs_scan *s) {
    if (!s) return;
    for (uint32_t i = 0; i < MAXCHUNK; i++) free(atomic_load(&s->chunks[i]));
    for (int i = 0; i < 2; i++) free(s->q[i].v);
    for (int i = 0; i < s->npg; i++) free(s->pg[i].path);
    for (int i = 0; i < s->nng; i++) { free(s->ng[i].glob); free(s->ng[i].marker); }
    while (s->blocks) { Block *b = s->blocks; s->blocks = b->next; free(b); }
    pthread_mutex_destroy(&s->mu);
    pthread_cond_destroy(&s->cv);
    pthread_mutex_destroy(&s->tmu);
    free(s->table); free(s->root); free(s);
}

cs_stats cs_get_stats(cs_scan *s) { return (cs_stats){ s->bytes, s->files, s->dirs, s->denied }; }
bool cs_ready(cs_scan *s) { return atomic_load(&s->ready); }
uint8_t cs_group(cs_scan *s, uint32_t n) { return at(s, n)->group; }
int64_t cs_group_size(cs_scan *s, uint8_t id) { return atomic_load(&s->gsize[id]); }
bool cs_group_done(cs_scan *s, uint8_t id) { return atomic_load(&s->gseen[id]) && atomic_load(&s->gpending[id]) == 0; }
uint32_t cs_first_child(cs_scan *s, uint32_t n) { return atomic_load_explicit(&at(s, n)->child, memory_order_acquire); }
uint32_t cs_next(cs_scan *s, uint32_t n) { return at(s, n)->sib; }
const char *cs_name(cs_scan *s, uint32_t n) { return at(s, n)->name; }
int64_t cs_size(cs_scan *s, uint32_t n) { return atomic_load(&at(s, n)->size); }
uint32_t cs_flags(cs_scan *s, uint32_t n) { return atomic_load(&at(s, n)->flags) & (CS_DENIED | CS_LOCKED); }

int cs_path(cs_scan *s, uint32_t n, char *buf, int cap) {
    uint32_t chain[1024];
    int c = 0, len = 0;
    for (; n != CS_NONE; n = at(s, n)->parent) { if (c == 1024) return -1; chain[c++] = n; }
    while (c--) {
        const char *nm = at(s, chain[c])->name;
        int k = (int)strlen(nm);
        if (len + k + 2 > cap) return -1;
        if (len && buf[len - 1] != '/') buf[len++] = '/';
        memcpy(buf + len, nm, (size_t)k); len += k;
    }
    buf[len] = 0;
    return len;
}

uint32_t cs_find(cs_scan *s, const char *path) {
    size_t r = strlen(s->root);
    if (strncmp(path, s->root, r)) return CS_NONE;
    const char *p = path + r;
    if (*p && *p != '/' && s->root[r - 1] != '/') return CS_NONE;
    uint32_t n = 0;
    while (*p == '/') p++;
    while (*p) {
        size_t k = strcspn(p, "/");
        uint32_t c = cs_first_child(s, n);
        while (c != CS_NONE && (strncmp(at(s, c)->name, p, k) || at(s, c)->name[k])) c = cs_next(s, c);
        if (c == CS_NONE) return c;
        n = c; p += k;
        while (*p == '/') p++;
    }
    return n;
}

void cs_list_files(cs_scan *s, uint32_t n, cs_file_cb cb, void *ctx) {
    char path[PATHCAP];
    if (cs_path(s, n, path, PATHCAP) < 0) return;
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return;
    char *buf = xrealloc(NULL, BUFSZ);
    uint64_t dirid = 0;
    pthread_mutex_lock(&s->tmu);
    for (int c; (c = bulk(fd, buf)) > 0;) {
        char *e = buf;
        for (int i = 0; i < c; i++) {
            Item it;
            uint64_t key, tie;
            e = parse(e, &it);
            if (it.err || it.type == VDIR) continue;
            int64_t size = it.alloc;
            if (s->table && shared_key(&it, fd, &dirid, &key, &tie)) {
                Shared *t = slot(s, key);
                if (t->key && (t->tie != tie || t->dir != n)) size = 0;   // charged to another copy
            }
            cb(ctx, it.name, size, it.alloc);
        }
    }
    pthread_mutex_unlock(&s->tmu);
    free(buf);
    close(fd);
}

static int by_own(const void *a, const void *b) {
    int64_t x = ((const cs_spot *)a)->own, y = ((const cs_spot *)b)->own;
    return x < y ? 1 : x > y ? -1 : 0;
}

typedef struct { cs_spot *v; int n, cap; } Spots;
static void add_spot(Spots *o, uint32_t node, int64_t own) {
    if (o->n == o->cap) o->v = xrealloc(o->v, (size_t)(o->cap = o->cap ? o->cap * 2 : 64) * sizeof(cs_spot));
    o->v[o->n++] = (cs_spot){ node, own };
}
static int take_spots(Spots *o, cs_spot *out, int cap) {
    if (o->n) qsort(o->v, (size_t)o->n, sizeof *o->v, by_own);
    int n = o->n < cap ? o->n : cap;
    if (n) memcpy(out, o->v, (size_t)n * sizeof *out);
    free(o->v);
    return n;
}

/// Bytes below `n` that belong to other groups; collects the topmost folders of group `id`.
static int64_t foreign(cs_scan *s, uint32_t n, uint8_t id, Spots *o) {
    uint8_t g = at(s, n)->group;
    int64_t other = 0;
    for (uint32_t k = cs_first_child(s, n); k != CS_NONE; k = cs_next(s, k)) {
        int64_t f = foreign(s, k, id, o);
        if (at(s, k)->group == g) { other += f; continue; }
        int64_t size = cs_size(s, k);
        other += size;
        if (at(s, k)->group == id) add_spot(o, k, size - f);
    }
    return other;
}

int cs_group_roots(cs_scan *s, uint8_t id, cs_spot *out, int cap) {
    Spots o = {0};
    foreign(s, 0, id, &o);
    return take_spots(&o, out, cap);
}

/// Returns the bytes below `n` already explained (by groups or by reported spots).
static int64_t spots(cs_scan *s, uint32_t n, int64_t min, Spots *o) {
    Node *d = at(s, n);
    int64_t size = atomic_load(&d->size), known = 0;
    if (d->group) return size;
    for (uint32_t k = cs_first_child(s, n); k != CS_NONE; k = cs_next(s, k)) known += spots(s, k, min, o);
    if (size - known < min) return known;
    add_spot(o, n, size - known);
    return size;
}

int cs_hotspots(cs_scan *s, int64_t min, cs_spot *out, int cap) {
    Spots o = {0};
    spots(s, 0, min, &o);
    return take_spots(&o, out, cap);
}

static void denied(cs_scan *s, uint32_t n, Spots *o) {
    if (cs_flags(s, n) & CS_DENIED) add_spot(o, n, cs_size(s, n));
    for (uint32_t k = cs_first_child(s, n); k != CS_NONE; k = cs_next(s, k)) denied(s, k, o);
}

int cs_denied(cs_scan *s, cs_spot *out, int cap) {
    Spots o = {0};
    denied(s, 0, &o);
    return take_spots(&o, out, cap);
}

void cs_subtract(cs_scan *s, uint32_t n, int64_t b) {
    if (atomic_load(&at(s, n)->flags) & F_REMOVED) return;
    charge(s, n, -b);
}

/// Moves the bytes under `n` that `n`'s own group was not charged for back out of their groups.
static void regroup(cs_scan *s, uint32_t n, uint8_t from) {
    uint8_t g = at(s, n)->group;
    if (g != from) {
        int64_t b = cs_size(s, n);
        atomic_fetch_add(&s->gsize[from], b);
        atomic_fetch_sub(&s->gsize[g], b);
    }
    for (uint32_t k = cs_first_child(s, n); k != CS_NONE; k = cs_next(s, k)) regroup(s, k, g);
}

/// Marks everything below `n` as gone (and `n` itself).
static void drop(cs_scan *s, uint32_t n) {
    uint16_t f = atomic_fetch_or(&at(s, n)->flags, F_REMOVED);
    if (!(f & F_REMOVED) && (f & CS_DENIED)) atomic_fetch_sub(&s->denied, 1);
    for (uint32_t k = cs_first_child(s, n); k != CS_NONE; k = cs_next(s, k)) drop(s, k);
}

void cs_remove(cs_scan *s, uint32_t n) {
    Node *d = at(s, n);
    if (d->parent == CS_NONE || (atomic_load(&d->flags) & F_REMOVED)) return;
    drop(s, n);
    int64_t b = atomic_load(&d->size);
    Node *p = at(s, d->parent);
    regroup(s, n, d->group);
    charge(s, n, -b);
    if (atomic_load(&p->child) == n) { atomic_store(&p->child, d->sib); return; }
    for (uint32_t k = atomic_load(&p->child); k != CS_NONE; k = at(s, k)->sib)
        if (at(s, k)->sib == n) { at(s, k)->sib = d->sib; return; }
}

bool cs_rescan(cs_scan *s, uint32_t n, int threads) {
    char path[PATHCAP];
    struct stat st;
    if (cs_path(s, n, path, PATHCAP) < 0) return false;
    if (lstat(path, &st) || !S_ISDIR(st.st_mode)) { cs_remove(s, n); return false; }
    Node *d = at(s, n);
    int64_t files = atomic_load(&s->files), dirs = atomic_load(&s->dirs);
    drop(s, n);
    regroup(s, n, d->group);
    charge(s, n, -cs_size(s, n));
    pthread_mutex_lock(&s->tmu);       // forget shared blocks owned below n before n is live again
    for (size_t i = 0; i < s->tcap; i++)
        if (s->table[i].key && s->table[i].dir == n) s->table[i].dir = CS_NONE;
    pthread_mutex_unlock(&s->tmu);
    atomic_store(&d->child, CS_NONE);
    atomic_fetch_and(&d->flags, (uint16_t)~(F_REMOVED | CS_DENIED));
    run_from(s, n, threads);
    atomic_store(&s->files, files);    // these describe the last full scan
    atomic_store(&s->dirs, dirs);
    return true;
}

int64_t cs_volume_used(const char *mount) {
    struct attrlist al = { .bitmapcount = ATTR_BIT_MAP_COUNT, .volattr = ATTR_VOL_INFO | ATTR_VOL_SPACEUSED };
    struct { uint32_t len; off_t used; } __attribute__((packed)) r;
    return getattrlist(mount, &al, &r, sizeof r, 0) ? -1 : r.used;
}
