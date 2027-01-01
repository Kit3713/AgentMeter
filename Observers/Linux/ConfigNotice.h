#ifndef AGENTMETER_LINUX_CONFIG_NOTICE_H
#define AGENTMETER_LINUX_CONFIG_NOTICE_H

#include <stddef.h>

typedef struct AMConfigWatch AMConfigWatch;
typedef enum {
    AM_CONFIG_UNAVAILABLE, AM_CONFIG_PARTIAL, AM_CONFIG_NO_NOTICE, AM_CONFIG_NOTICE
} AMConfigStatus;

/* The caller owns an open private directory for the complete authorized
 * observation. No location or name is chosen from a reported event. */
AMConfigWatch *am_config_begin(int directory, int authorized);
AMConfigStatus am_config_end(AMConfigWatch *watch, int authorized);
AMConfigStatus am_config_batch(int watch, const unsigned char *bytes, size_t count);

#endif
