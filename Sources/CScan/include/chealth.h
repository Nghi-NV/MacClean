// Read-only hardware counters from IOKit.
#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    int percent_used;          // wear: 100 = rated life reached (may go beyond)
    int spare, spare_min;      // remaining spare blocks, %
    int temperature;           // °C
    int warning;               // NVMe critical warning bits, 0 = fine
    double bytes_written, bytes_read;
    double power_on_hours, unsafe_shutdowns, media_errors;
} ch_ssd;
bool ch_read_ssd(ch_ssd *out);

/// Bytes read/written by all internal drives since boot.
bool ch_disk_counters(uint64_t *read, uint64_t *written);

/// Sequential speed in bytes/s with a temporary file in `dir`, bypassing the cache. Negative on failure.
void ch_disk_speed(const char *dir, uint64_t size, double *write, double *read);
