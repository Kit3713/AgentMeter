#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#include "PowerSensor.h"

// Reject missing values, tiny sentinels and out-of-scale laptop readings.
// A negative number throughout the adapter means unavailable.
static double checked_watts(double watts) {
    return watts >= 0.01 && watts <= 1000.0 ? watts : -1.0;
}

static int64_t signed_rate(uint32_t bits) {
    return bits > INT32_MAX ? (int64_t)bits - 4294967296LL : (int64_t)bits;
}

double am_power_windows_watts(uint32_t rate, bool present, bool external,
                              bool charging, bool discharging) {
    // SYSTEM_BATTERY_STATE.Rate is a signed LONG stored in a DWORD, in mW.
    if (!present || external || charging || !discharging) return -1;
    int64_t mw = signed_rate(rate);
    return mw < 0 ? checked_watts(-(double)mw / 1000.0) : -1;
}

double am_power_mac_watts(int64_t mv, int64_t ma, bool present, bool external, bool charging) {
    if (!present || external || charging || mv < 1000 || mv > 100000) return -1;
    // IOPMPowerSource publishes Amperage as a 32-bit OSNumber.
    if (ma > INT32_MAX && ma <= UINT32_MAX) ma = signed_rate((uint32_t)ma);
    if (ma >= -1 || ma < -100000) return -1;
    return checked_watts((double)mv * -(double)ma / 1000000.0);
}

#if defined(__linux__) || defined(__APPLE__)
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define AM_POWER_TEXT 64
#define AM_POWER_SUPPLIES 64

// Only fixed, short attributes are read. Device directories are normally
// sysfs links. A final attribute must itself be a readable regular file.
// Return 0 only for a missing optional field, -1 for malformed or denied.
static int attribute(int dir, dev_t mount, const char *name, char *out) {
    int fd = openat(dir,name,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return errno == ENOENT ? 0 : -1;
    struct stat info;
    ssize_t n = -1;
    if (!fstat(fd,&info) && S_ISREG(info.st_mode) && info.st_dev == mount) {
        do { n = read(fd,out,AM_POWER_TEXT); } while (n < 0 && errno == EINTR);
    }
    close(fd);
    if (n <= 0 || n == AM_POWER_TEXT || memchr(out,0,(size_t)n)) return -1;
    if (out[n-1] == '\n') n--;
    out[n] = 0;
    return n > 0 ? 1 : -1;
}

static int number(int dir, dev_t mount, const char *name, int64_t *value) {
    char text[AM_POWER_TEXT];
    int status = attribute(dir,mount,name,text);
    if (status != 1) return status;
    const char *digits = text[0] == '-' ? text+1 : text;
    if (*digits < '0' || *digits > '9') return -1;
    char *end = NULL;
    errno = 0;
    long long parsed = strtoll(text,&end,10);
    if (errno || !end || *end) return -1;
    *value = parsed;
    return 1;
}

static bool numbered_pack(const char *name) {
    if (strncmp(name,"BAT",3) != 0 || !name[3]) return false;
    for (const char *p = name+3; *p; p++) if (*p < '0' || *p > '9') return false;
    return true;
}

static double supply(int fd, dev_t mount, const char *name) {
    char type[AM_POWER_TEXT], text[AM_POWER_TEXT];
    if (attribute(fd,mount,"type",type) != 1) return -1;
    int scope = attribute(fd,mount,"scope",text);
    if (scope < 0) return -1;
    if (scope && !strcmp(text,"Device")) return 0;
    if (strcmp(type,"Battery")) {
        int64_t online = 0;
        int status = number(fd,mount,"online",&online);
        if (!status && !strcmp(type,"Mains")) return -1;
        return status < 0 || online != 0 ? -1 : 0;
    }
    // ACPI commonly omits scope. Do not mistake a peripheral battery for a
    // system pack if neither its driver nor a standard name identifies it.
    if (scope ? strcmp(text,"System") != 0 : (!numbered_pack(name) && strcmp(name,"battery"))) return -1;
    int64_t present = 1;
    if (number(fd,mount,"present",&present) < 0) return -1;
    if (!present) return 0;
    if (present != 1 || attribute(fd,mount,"status",text) != 1 || strcmp(text,"Discharging")) return -1;
    int64_t power = 0;
    int reported = number(fd,mount,"power_now",&power);
    if (reported < 0) return -1;
    double watts;
    if (reported) {
        watts = (double)power / 1000000.0;
    } else {
        // Some ACPI providers return magnitude, others use a negative
        // current. The driver's explicit Discharging state fixes direction.
        int64_t voltage = 0, current = 0;
        if (number(fd,mount,"voltage_now",&voltage) != 1 ||
            number(fd,mount,"current_now",&current) != 1 ||
            voltage < 1000000 || voltage > 100000000 ||
            current < -100000000 || current > 100000000) return -1;
        watts = (double)current * (double)voltage / 1.0e12;
    }
    if (attribute(fd,mount,"status",text) != 1 || strcmp(text,"Discharging")) return -1;
    return checked_watts(watts < 0 ? -watts : watts);
}

double am_power_supply_watts_at(int directory) {
    struct stat root;
    if (directory < 0 || fstat(directory,&root) || !S_ISDIR(root.st_mode)) return -1;
    int fd = openat(directory,".",O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) return -1;
    DIR *dir = fdopendir(fd);
    if (!dir) { close(fd); return -1; }
    ino_t seen[AM_POWER_SUPPLIES];
    int entries = 0, count = 0, packs = 0;
    bool numbered = true, ok = true;
    double total = 0;
    while (ok) {
        errno = 0;
        struct dirent *item = readdir(dir);
        if (!item) { ok = !errno; break; }
        const char *name = item->d_name;
        if (!strcmp(name,".") || !strcmp(name,"..")) continue;
        if (++entries > AM_POWER_SUPPLIES) { ok = false; break; }
        int device = openat(directory,name,O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (device < 0) { ok = false; break; }
        struct stat info;
        ok = !fstat(device,&info) && info.st_dev == root.st_dev;
        if (ok) {
            bool unique = true;
            for (int i=0;i<count;i++) if (seen[i] == info.st_ino) unique = false;
            if (unique) {
                seen[count++] = info.st_ino;
                double watts = supply(device,root.st_dev,name);
                if (watts < 0) ok = false;
                if (watts > 0) {
                    numbered = numbered && numbered_pack(name);
                    packs++;
                    total += watts;
                }
            }
        }
        close(device);
    }
    closedir(dir);
    // A system composite alongside individual packs may describe the same
    // energy twice. Only combine distinct, numbered discharging packs.
    return ok && (packs == 1 || numbered) ? checked_watts(total) : -1;
}
#endif

#if defined(__APPLE__)
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/pwr_mgt/IOPM.h>

static bool flag(io_object_t device, CFStringRef key, bool expected) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(device,key,kCFAllocatorDefault,0);
    if (!value) return false;
    bool match = value == (expected ? kCFBooleanTrue : kCFBooleanFalse);
    CFRelease(value);
    return match;
}

static bool reading(io_object_t device, CFStringRef key, int64_t *result) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(device,key,kCFAllocatorDefault,0);
    if (!value) return false;
    bool read = CFGetTypeID(value) == CFNumberGetTypeID() &&
        CFNumberGetValue((CFNumberRef)value,kCFNumberSInt64Type,result);
    CFRelease(value);
    return read;
}

double am_system_battery_watts(void) {
    CFTypeRef snapshot = IOPSCopyPowerSourcesInfo();
    if (!snapshot) return -1;
    CFStringRef state = IOPSGetProvidingPowerSourceType(snapshot);
    bool battery = state && CFEqual(state,CFSTR(kIOPMBatteryPowerKey));
    CFRelease(snapshot);
    if (!battery) return -1;
    // The high-level IOPS description can omit voltage. Query only these
    // public IOPMPowerSource keys and require one unambiguous installed pack.
    CFMutableDictionaryRef match = IOServiceMatching("IOPMPowerSource");
    io_iterator_t iterator = 0;
    if (!match || IOServiceGetMatchingServices(kIOMainPortDefault,match,&iterator) != KERN_SUCCESS) return -1;
    io_object_t device = IOIteratorNext(iterator);
    io_object_t other = device ? IOIteratorNext(iterator) : 0;
    double watts = -1;
    int64_t mv = 0, ma = 0;
    if (device && !other && IOIteratorIsValid(iterator) &&
        flag(device,CFSTR(kIOPMPSBatteryInstalledKey),true) &&
        flag(device,CFSTR(kIOPMPSExternalConnectedKey),false) &&
        flag(device,CFSTR(kIOPMPSIsChargingKey),false) &&
        reading(device,CFSTR(kIOPMPSVoltageKey),&mv) &&
        reading(device,CFSTR(kIOPMPSAmperageKey),&ma) &&
        flag(device,CFSTR(kIOPMPSExternalConnectedKey),false)) {
        watts = am_power_mac_watts(mv,ma,true,false,false);
    }
    if (other) IOObjectRelease(other);
    if (device) IOObjectRelease(device);
    IOObjectRelease(iterator);
    return watts;
}
#elif defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <powerbase.h>

double am_system_battery_watts(void) {
    SYSTEM_BATTERY_STATE battery = {0};
    if (CallNtPowerInformation(SystemBatteryState,NULL,0,&battery,sizeof battery) != 0) return -1;
    return am_power_windows_watts(battery.Rate,battery.BatteryPresent,battery.AcOnLine,
                                  battery.Charging,battery.Discharging);
}
#elif defined(__linux__)
#include <linux/magic.h>
#include <sys/vfs.h>

double am_system_battery_watts(void) {
    int directory = open("/sys/class/power_supply",O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (directory < 0) return -1;
    struct statfs info;
    double watts = !fstatfs(directory,&info) && info.f_type == SYSFS_MAGIC ?
        am_power_supply_watts_at(directory) : -1;
    close(directory);
    return watts;
}
#else
double am_system_battery_watts(void) { return -1; }
#endif
