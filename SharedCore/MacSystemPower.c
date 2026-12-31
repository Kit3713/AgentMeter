// Single read-only system power channel. No fan access, sensor enumeration,
// process identifiers, serial numbers, subprocesses or privileged helpers.
#include "PowerSensor.h"

double am_power_mac_system_value(uint32_t format, uint32_t bytes, float value) {
    // The Apple Silicon channel is a native Float32 in watts. Do not
    // reinterpret any other representation or treat absence as zero.
    if (format != UINT32_C(0x666c7420) || bytes != 4) return -1; // 'flt '
    return value >= 0.01f && value <= 1000.0f ? (double)value : -1;
}

#if defined(__APPLE__) && defined(__arm64__)
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <stddef.h>
#include <string.h>

// SMC user-client ABI, independent of application data. Unsupported firmware,
// denied access, or a different reply layout must leave the measurement missing.
// Use only fixed operations for metadata and value of PSTR, never adapter input.
typedef struct {
    uint32_t channel;
    uint8_t reserved[24];
    uint32_t length;
    uint32_t format;
    uint8_t attributes[4];
    uint8_t result;
    uint8_t status;
    uint8_t operation;
    uint8_t reservedTail[5];
    uint8_t data[32];
} AMSystemMeterPacket;

_Static_assert(sizeof(AMSystemMeterPacket) == 80, "Unexpected SMC layout");
_Static_assert(offsetof(AMSystemMeterPacket,operation) == 42, "Unexpected SMC operation offset");
_Static_assert(offsetof(AMSystemMeterPacket,data) == 48, "Unexpected SMC payload offset");

static bool read_system(io_connect_t connection, bool metadata, AMSystemMeterPacket *reply) {
    AMSystemMeterPacket request = {0};
    request.channel = UINT32_C(0x50535452); // PSTR
    request.operation = metadata ? 9 : 5;
    request.length = metadata ? 0 : 4;
    size_t size = sizeof(*reply);
    kern_return_t status = IOConnectCallStructMethod(connection, 2, &request, sizeof(request),
                                                    reply, &size);
    return status == kIOReturnSuccess && size == sizeof(*reply) && reply->result == 0 &&
        reply->status == 0;
}

double am_mac_system_watts(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AppleSMC"));
    if (!service) return -1;
    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t opened = IOServiceOpen(service,mach_task_self(),0,&connection);
    IOObjectRelease(service);
    if (opened != kIOReturnSuccess || !connection) return -1;
    double watts = -1;
    AMSystemMeterPacket info = {0}, value = {0};
    if (read_system(connection,true,&info) && info.length == sizeof(float) &&
        info.format == UINT32_C(0x666c7420) && read_system(connection,false,&value)) {
        float measured = 0;
        memcpy(&measured, value.data, sizeof(measured));
        watts = am_power_mac_system_value(info.format, info.length, measured);
    }
    IOServiceClose(connection);
    return watts;
}
#elif defined(__APPLE__)
double am_mac_system_watts(void) { return -1; }
#endif
