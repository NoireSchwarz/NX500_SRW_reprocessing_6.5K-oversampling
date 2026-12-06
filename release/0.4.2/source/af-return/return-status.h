/* SPDX-License-Identifier: AGPL-3.0-only */
#ifndef NXL_POWER_RETURN_STATUS_H
#define NXL_POWER_RETURN_STATUS_H

#include <stddef.h>
#include <string.h>
#include "return-status-sample.h"

static inline int complete_return_status(const char *phase, const unsigned char *raw, size_t bytes)
{
    /* The middle status check also fences the preceding operation. */
    if (strcmp(phase, "native-before.txt") && strcmp(phase, "native-retired.txt")) return 0;
    /* Include the final CRLF. A recognizable prefix alone is insufficient. */
    return bytes == sizeof return_status_sample && !memcmp(raw, return_status_sample, bytes);
}

#endif
