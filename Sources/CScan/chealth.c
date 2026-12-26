#include "chealth.h"
#include <CoreFoundation/CoreFoundation.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/storage/IOBlockStorageDriver.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/param.h>
#include <time.h>
#include <unistd.h>

// The NVMe SMART plug-in interface ships with macOS but has no public header (layout as in smartmontools)
#define SMART_CLIENT CFUUIDGetConstantUUIDWithBytes(NULL, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, 0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F)
#define SMART_IFACE  CFUUIDGetConstantUUIDWithBytes(NULL, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, 0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6)
typedef struct {
    IUNKNOWN_C_GUTS;
    UInt16 version, revision;
    IOReturn (*SMARTReadData)(void *self, void *log512);
} SmartIface;

static double le128(const uint8_t *p) {
    double v = 0;
    for (int i = 15; i >= 0; i--) v = v * 256 + p[i];
    return v;
}

bool ch_read_ssd(ch_ssd *out) {
    bool ok = false;
    const void *k[] = { CFSTR("NVMe SMART Capable") }, *v[] = { kCFBooleanTrue };
    CFDictionaryRef want = CFDictionaryCreate(NULL, k, v, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFMutableDictionaryRef match = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(match, CFSTR(kIOPropertyMatchKey), want);
    CFRelease(want);
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, match);   // consumes match
    if (!svc) return false;
    IOCFPlugInInterface **plug = NULL;
    SInt32 score;
    if (IOCreatePlugInInterfaceForService(svc, SMART_CLIENT, kIOCFPlugInInterfaceID, &plug, &score) == kIOReturnSuccess && plug) {
        SmartIface **smart = NULL;
        (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(SMART_IFACE), (void **)&smart);
        if (smart) {
            uint8_t b[4096] = {0};
            if ((*smart)->SMARTReadData(smart, b) == kIOReturnSuccess) {
                *out = (ch_ssd){
                    .warning = b[0], .temperature = (b[1] | b[2] << 8) - 273, .spare = b[3], .spare_min = b[4], .percent_used = b[5],
                    .bytes_read = le128(b + 32) * 512000, .bytes_written = le128(b + 48) * 512000,
                    .power_on_hours = le128(b + 128), .unsafe_shutdowns = le128(b + 144), .media_errors = le128(b + 160),
                };
                ok = true;
            }
            (*smart)->Release(smart);
        }
        IODestroyPlugInInterface(plug);
    }
    IOObjectRelease(svc);
    return ok;
}

static uint64_t num(CFDictionaryRef d, CFStringRef key) {
    int64_t x = 0;
    CFNumberRef n = CFDictionaryGetValue(d, key);
    if (n) CFNumberGetValue(n, kCFNumberSInt64Type, &x);
    return (uint64_t)x;
}

/// Disk images also show up as drives; their traffic already counts on the drive they live on.
static bool is_virtual(io_service_t s) {
    CFDictionaryRef p = IORegistryEntrySearchCFProperty(s, kIOServicePlane, CFSTR("Protocol Characteristics"), NULL,
                                                        kIORegistryIterateRecursively | kIORegistryIterateParents);
    bool virt = false;
    if (p) {
        CFStringRef c = CFDictionaryGetValue(p, CFSTR("Physical Interconnect"));
        virt = c && CFEqual(c, CFSTR("Virtual Interface"));
        CFRelease(p);
    }
    return virt;
}

bool ch_disk_counters(uint64_t *r, uint64_t *w) {
    io_iterator_t it;
    *r = *w = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOBlockStorageDriverClass), &it)) return false;
    bool any = false;
    for (io_service_t s; (s = IOIteratorNext(it)); IOObjectRelease(s)) {
        if (is_virtual(s)) continue;
        CFDictionaryRef d = IORegistryEntryCreateCFProperty(s, CFSTR(kIOBlockStorageDriverStatisticsKey), NULL, 0);
        if (!d) continue;
        *r += num(d, CFSTR(kIOBlockStorageDriverStatisticsBytesReadKey));
        *w += num(d, CFSTR(kIOBlockStorageDriverStatisticsBytesWrittenKey));
        any = true;
        CFRelease(d);
    }
    IOObjectRelease(it);
    return any;
}

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (double)t.tv_sec + (double)t.tv_nsec / 1e9; }

void ch_disk_speed(const char *dir, uint64_t size, double *write_bps, double *read_bps) {
    const size_t block = 8 << 20;
    char path[MAXPATHLEN];
    *write_bps = *read_bps = -1;
    snprintf(path, sizeof path, "%s/macclean-speed.XXXXXX", dir);
    int fd = mkstemp(path);
    if (fd < 0) return;
    unlink(path);                    // disappears by itself whatever happens
    fcntl(fd, F_NOCACHE, 1);
    void *buf = NULL;
    if (!posix_memalign(&buf, 16384, block)) {
        arc4random_buf(buf, block);  // incompressible
        double t = now();
        uint64_t done = 0;
        while (done < size && write(fd, buf, block) == (ssize_t)block) done += block;
        fcntl(fd, F_FULLFSYNC);
        if (done >= size) {
            *write_bps = (double)done / (now() - t);
            lseek(fd, 0, SEEK_SET);
            t = now();
            uint64_t got = 0;
            for (ssize_t n; got < done && (n = read(fd, buf, block)) > 0;) got += (uint64_t)n;
            if (got >= done) *read_bps = (double)got / (now() - t);
        }
        free(buf);
    }
    close(fd);
}
