#ifndef AGENTMETER_QUOTA_MARK_H
#define AGENTMETER_QUOTA_MARK_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
/* Paint a square, upright provider icon into size * size * 4 writable bytes.
 * The top row comes first. Pixels are straight-alpha sRGB, RGBA byte order.
 * Provider uses Source.kind 0 Codex, 1 Claude, 2 Antigravity, 3 paired
 * Antigravity and Claude, 4 Grok. Left is a percentage, -1 unknown, -2 stale.
 * Palettes: 0 brand with monochrome depletion, 1 brand with grayscale,
 * 2 mint, 3 sky, 4 amber, 5 high contrast. dark = 1 on a dark surface.
 * Returns 1 on success, 0 on invalid arguments. Valid sizes are 12...256. */
int am_quota_mark(uint8_t *rgba, int size, int provider, double left, int palette, int dark);
#ifdef __cplusplus
}
#endif
#endif
