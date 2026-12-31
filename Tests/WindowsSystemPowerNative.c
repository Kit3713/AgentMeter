// Optional native smoke check. Query once, with normal user privileges.
// No device identifiers, raw metadata or settings are emitted.
#include "PowerSensor.h"
#include <stdio.h>

int main(void) {
    uint32_t averaging=UINT32_MAX;
    const double watts=am_windows_system_watts(&averaging);
    if (watts<0 && averaging==0) {
        puts("Whole-system input meter unavailable");
        return 0;
    }
    if (!(watts>0 && watts<=250000) || !averaging || averaging>95000) {
        fputs("Invalid whole-system meter result\n",stderr);
        return 1;
    }
    printf("Whole-system input %.3f W over %u ms\n",watts,(unsigned)averaging);
    return 0;
}
