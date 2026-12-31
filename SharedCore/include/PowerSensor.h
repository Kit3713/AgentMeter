#ifndef AM_POWER_SENSOR_H
#define AM_POWER_SENSOR_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Positive watts from the system battery. A negative result indicates
// unavailability, including when external power is connected.
double am_system_battery_watts(void);

// System load only, never the adapter rating or one component.
#if defined(_WIN32)
double am_windows_system_watts(uint32_t *averaging_ms);
#elif defined(__APPLE__)
double am_mac_system_watts(void);

// Only bounded, same-user lifetime-checked processes supplied by the caller.
// Keep existing CPU, footprint and I/O fields when v6 is unavailable.
typedef struct {
    uint64_t ri_user_time, ri_system_time, ri_phys_footprint;
    uint64_t ri_diskio_bytesread, ri_diskio_byteswritten;
    uint64_t ri_proc_start_abstime, ri_proc_exit_abstime, ri_energy_nj;
} AMMacTaskCounters;
bool am_mac_task_counters(int32_t pid, bool include_energy, AMMacTaskCounters *output);
#endif

// A continuously zero energy counter cannot prove an idle process.
// Subtract integers before conversion. The 1000 W envelope for this task
// also keeps the delta exactly representable by the Qt JSON adapter.
static inline int64_t am_mac_energy_delta(uint64_t prior,uint64_t current,double seconds) {
    if (!prior || current < prior || !(seconds >= 0.1 && seconds <= 95)) return -1;
    const uint64_t diff = current-prior;
    return (double)diff <= 1e12*seconds ? (int64_t)diff : -1;
}

// Apple Silicon's float system-power channel, including strict length/type checks.
double am_power_mac_system_value(uint32_t format, uint32_t bytes, float value);

// Unit and direction checks are independent of each platform's device API.
double am_power_windows_watts(uint32_t rate, bool present, bool external,
                              bool charging, bool discharging);
double am_power_mac_watts(int64_t millivolts, int64_t milliamps, bool present,
                          bool external, bool charging);
#if defined(__linux__) || defined(__APPLE__)
// Read a power_supply directory. The caller owns the descriptor.
double am_power_supply_watts_at(int directory);
#endif

#ifdef __cplusplus
}
#endif
#endif
