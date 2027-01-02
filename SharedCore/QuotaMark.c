/* The remaining share is an angle through the actual provider artwork.
 * Use the same pixel rules on all platforms, including unthemed shells. */
#include "include/QuotaMark.h"
#include <math.h>
#include <stddef.h>
#include "QuotaLogoData.inc"

typedef struct { uint8_t r, g, b, a; } Color;

/* Only compile-time artwork is decoded. A split mark is one balance and
 * one angular origin, regardless of which side the boundary falls on. */
static void expand(Color *out, const uint8_t *data, size_t count, int right) {
    size_t n = 0;
    for (size_t i = 0; i + 4 < count; i += 5) {
        const Color c = {data[i+1],data[i+2],data[i+3],data[i+4]};
        for (int k = 0; k < data[i] && n < AM_LOGO_SIDE * AM_LOGO_SIDE; k++, n++)
            if (!right || n % AM_LOGO_SIDE >= AM_LOGO_SIDE / 2) out[n] = c;
    }
}

static Color shade(Color c, int provider, int palette, int dark, int depleted) {
    if (!c.a) return c;
    const int brightness = (54*c.r + 183*c.g + 19*c.b + 128) / 256;
    // Preserve the white cloud inside the two-tone Codex tile.
    const int cloud = provider == 0 && c.r >= 225 && c.g >= 225 && c.b >= 235;
    if (depleted) {
        int value;
        if (palette == 0 || palette == 5) value = (dark != cloud) ? 255 : 0;
        else if (palette == 1) value = brightness;
        else value = cloud ? (dark ? 238 : 255) : (dark ? 112 : 132);
        c.r = c.g = c.b = (uint8_t)value;
    } else if (palette >= 2 && !cloud) {
        static const uint8_t colors[2][4][3] = {
            {{0,118,95}, {23,93,199}, {164,78,0}, {0,86,189}},
            {{71,232,192}, {95,185,255}, {255,182,82}, {255,216,33}}
        };
        const uint8_t *rgb = colors[dark][palette - 2];
        int gain = palette == 5 ? 255 : 184 + 71*brightness/255;
        c.r = (uint8_t)(rgb[0] * gain / 255);
        c.g = (uint8_t)(rgb[1] * gain / 255);
        c.b = (uint8_t)(rgb[2] * gain / 255);
    } else if (palette == 5 && dark && cloud) { c.r = c.g = c.b = 0; }
    return c;
}

/* Stale and missing are typed states. Preserve a muted logo and overlay a
 * high-contrast slash or question badge. No live proportion is inferred. */
static Color status(Color c, double x, double y, int dark, int stale) {
    const uint8_t fg = dark ? 255 : 0, bg = 255 - fg;
    c.r = c.g = c.b = dark ? 158 : 103;
    if (stale) {
        const double distance = fabs(x+y);
        if (distance > .215 || fabs(x-y) > 1.86) return c;
        c.r = c.g = c.b = distance < .108 ? fg : bg;
    } else {
        const double u = (x-.40)/.60, v = (y-.40)/.60;
        if (u*u + v*v > 1.) return c;
        const double d = u*u + (v+.30)*(v+.30);
        const int ink = (d > .022 && d < .18 && (v < -.28 || u > 0.))
            || (fabs(u) < .14 && v > -.12 && v < .23)
            || (u*u + (v-.52)*(v-.52) < .025);
        c.r = c.g = c.b = ink ? bg : fg;
    }
    c.a = 255;
    return c;
}

int am_quota_mark(uint8_t *rgba, int size, int provider, double left, int palette, int dark) {
    if (!rgba || size < 12 || size > 256 || provider < 0 || provider > 4 ||
        palette < 0 || palette > 5 || (dark != 0 && dark != 1) ||
        !isfinite(left) || (left < 0. && left != -1. && left != -2.) || left > 100.) return 0;
    Color source[AM_LOGO_SIDE * AM_LOGO_SIDE] = {0};
    switch (provider) {
    case 0: expand(source,am_art_codex,sizeof am_art_codex,0); break;
    case 1: expand(source,am_art_claude,sizeof am_art_claude,0); break;
    case 2: case 3:
        expand(source,am_art_antigravity,sizeof am_art_antigravity,0);
        if (provider == 3) expand(source,am_art_claude,sizeof am_art_claude,1);
        break;
    case 4: expand(source,am_art_grok,sizeof am_art_grok,0); break;
    }
    const double angle = (100. - left) * .06283185307179586477;
    const double sx = sin(angle), sy = cos(angle);
    // Supersample the two radial edges and the tiny glyphs. Blend in
    // premultiplied space so transparent pixels cannot create a dark rim.
    int steps = (AM_LOGO_SIDE + size - 1) / size;
    if (steps < 2) steps = 2;
    const int n = steps * size;
    for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) {
        int r = 0, g = 0, b = 0, a = 0;
        for (int iy = 0; iy < steps; iy++) for (int ix = 0; ix < steps; ix++) {
            const int tx = 2 * (x*steps + ix) + 1, ty = 2 * (y*steps + iy) + 1;
            const int x0 = (tx * AM_LOGO_SIDE) / (2*n);
            const int y0 = (ty * AM_LOGO_SIDE) / (2*n);
            Color c = source[y0 * AM_LOGO_SIDE + x0];
            if (left < 0.) c = status(c, (double)tx/n - 1., (double)ty/n - 1., dark, left == -2.);
            else {
                // Split the circle at 12 o'clock. Clockwise depletion first
                // intersects the right half, then extends into the left half.
                const int right = tx >= n;
                const int before = sx * (n-ty) >= sy * (tx-n);
                const int used = left == 0. || (left < 100. &&
                    (left >= 50. ? (right && before) : (right || before)));
                c = shade(c,provider,palette,dark,used);
            }
            r += c.a * c.r; g += c.a * c.g; b += c.a * c.b; a += c.a;
        }
        *rgba++ = a ? (uint8_t)((r+a/2)/a) : 0;
        *rgba++ = a ? (uint8_t)((g+a/2)/a) : 0;
        *rgba++ = a ? (uint8_t)((b+a/2)/a) : 0;
        *rgba++ = (uint8_t)((a+steps*steps/2)/(steps*steps));
    }
    return 1;
}
