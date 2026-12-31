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
#endif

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
