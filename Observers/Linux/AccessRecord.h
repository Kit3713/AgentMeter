#ifndef AGENTMETER_LINUX_ACCESS_RECORD_H
#define AGENTMETER_LINUX_ACCESS_RECORD_H

#include "AccessProbe.h"
#include <fcntl.h>
#include <sys/types.h>
#include <sys/fanotify.h>
#include <sys/vfs.h>

/* Private decoder, shared with the negative controls. The expected file
 * handle comes from name_to_handle_at, never from a notification. The
 * lifetime check belongs to the caller, on both sides of observation. */
AMProbeState am_linux_access_record(int32_t pid, const fsid_t *fsid,
                                    const struct file_handle *handle,
                                    const unsigned char *data, size_t length);
#endif
