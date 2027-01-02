// Build-time only. The plugin contains data rather than executable helpers.
#include <stdint.h>
#include <stdio.h>
#include "QuotaMark.h"
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

int main(void) {
#ifdef _WIN32
    if (_setmode(_fileno(stdout), _O_BINARY) < 0) return 1;
#endif
    enum { side = 72 };
    uint8_t rgba[side * side * 4];
    for (int palette = 0; palette < 6; ++palette)
        for (int kind = 0; kind < 5; ++kind)
            for (int remaining = -2; remaining <= 100; ++remaining) {
                if (!am_quota_mark(rgba,side,kind,remaining,palette,1)) return 2;
                if (fwrite(rgba,1,sizeof rgba,stdout)!=sizeof rgba) return 3;
            }
    return fflush(stdout)==0 ? 0 : 4;
}
