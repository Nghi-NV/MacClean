// Parallel, clone-aware disk usage scanner (getattrlistbulk). Read-only.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include "chealth.h"   // part of this module

#define CS_NONE UINT32_MAX
#define CS_DENIED 1u   // folder could not be opened (permissions)
#define CS_ON_DEMAND 2u
#define CS_LOCKED 2u   // skipped on purpose: needs Full Disk Access

typedef struct cs_scan cs_scan;
typedef struct { int64_t bytes, files, dirs, denied; } cs_stats;
typedef struct { uint32_t node; int64_t own; } cs_spot;
/// `size` is what this entry is charged for; `alloc` is what Finder would show.
typedef void (*cs_file_cb)(void *ctx, const char *name, int64_t size, int64_t alloc);

/// `skip_containers`: don't enter other apps' containers (avoids one privacy prompt per app).
cs_scan *cs_new(const char *root, bool skip_containers);
/// Folder tallied as group `id` (1...255). Priority 0 is scanned first,
/// CS_ON_DEMAND only when cs_rescan is called on it. Innermost folder wins.
void cs_add_path_group(cs_scan *, uint8_t id, const char *path, uint8_t priority);
/// Any folder whose name matches the glob (case-insensitive) while in group `inside` (0 = ungrouped).
/// `marker` (may be NULL) must exist inside it.
void cs_add_name_group(cs_scan *, uint8_t id, uint8_t inside, const char *glob, const char *marker);
void cs_run(cs_scan *, int threads);   // blocking; everything below cs_free may be called meanwhile
void cs_cancel(cs_scan *);
void cs_free(cs_scan *);               // only after cs_run returned

// Safe during a scan (sizes grow; shared blocks are added when it becomes ready)
bool cs_ready(cs_scan *);                    // totals are final
cs_stats cs_get_stats(cs_scan *);
int64_t cs_group_size(cs_scan *, uint8_t id);
bool cs_group_done(cs_scan *, uint8_t id);   // path groups: every folder in it was read
/// Topmost folders of a group, largest first; `own` excludes other groups nested inside.
int cs_group_roots(cs_scan *, uint8_t id, cs_spot *out, int cap);
uint32_t cs_find(cs_scan *, const char *path);   // absolute path under root, or CS_NONE
uint32_t cs_first_child(cs_scan *, uint32_t node);
uint32_t cs_next(cs_scan *, uint32_t node);
const char *cs_name(cs_scan *, uint32_t node);
int64_t cs_size(cs_scan *, uint32_t node);
uint32_t cs_flags(cs_scan *, uint32_t node);
uint8_t cs_group(cs_scan *, uint32_t node);   // innermost group, 0 = none
int cs_path(cs_scan *, uint32_t node, char *buf, int cap);   // length, or -1

// Once ready
void cs_list_files(cs_scan *, uint32_t node, cs_file_cb, void *ctx);
/// Ungrouped folders holding >= min bytes not explained by a subfolder that is itself >= min.
int cs_hotspots(cs_scan *, int64_t min, cs_spot *out, int cap);
int cs_denied(cs_scan *, cs_spot *out, int cap);             // folders that could not be opened
void cs_subtract(cs_scan *, uint32_t node, int64_t bytes);   // file removed from this folder
void cs_remove(cs_scan *, uint32_t node);                    // folder removed

/// Reads one folder again after changes made elsewhere. False if it no longer exists (then it is removed).
/// Not concurrently with cs_run or another cs_rescan.
bool cs_rescan(cs_scan *, uint32_t node, int threads);

int64_t cs_volume_used(const char *mount);   // bytes used by that APFS volume alone, or -1
