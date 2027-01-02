/* Build-time only. Every pixel in the packaged atlases comes from the same
 * C renderer as AgentMeter's apps. Output order is part of package.py. */
#include "QuotaMark.h"
#include <stdint.h>
#include <stdio.h>

int main(void) {
    uint8_t pixels[80 * 80 * 4];
    for (int palette = 0; palette < 6; palette++) {
        for (int dark = 0; dark < 2; dark++) {
            for (int level = 0; level < 2; level++) {
                for (int provider = 0; provider < 5; provider++) {
                    if (!am_quota_mark(pixels, 80, provider, level * 100.0, palette, dark) ||
                        fwrite(pixels, 1, sizeof pixels, stdout) != sizeof pixels)
                        return 1;
                }
            }
        }
    }
    return fflush(stdout) == 0 ? 0 : 1;
}
