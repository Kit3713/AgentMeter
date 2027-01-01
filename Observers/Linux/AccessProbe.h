#ifndef AGENTMETER_LINUX_ACCESS_PROBE_H
#define AGENTMETER_LINUX_ACCESS_PROBE_H

#include "ReadEvidence.h"

/* A single-use local capability check. No path or target PID interface.
 * The caller supplies a private unlinked temporary file with one test byte.
 * A successful observation describes this process and this file only. */
typedef enum {
    AM_PROBE_UNAVAILABLE,
    AM_PROBE_PARTIAL,
    AM_PROBE_NO_ACCESS,
    AM_PROBE_SELF_ACCESS
} AMProbeState;

typedef struct AMAccessProbe AMAccessProbe;

AMReadRoot am_linux_self(void);
AMAccessProbe *am_linux_probe_begin(int temporary);
AMProbeState am_linux_probe_end(AMAccessProbe *probe, AMReadRoot expected);

#endif
