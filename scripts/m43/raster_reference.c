// M43's rasterizer reference (docs/design/text.md §5, §11; ADR-0094).
//
// Renders Go Regular's printable ASCII and Latin-1 glyphs with stb_truetype 1.26, unhinted,
// curves flattened to 1/64 pixel, at eight em sizes and two subpixel shifts, and writes them run-length encoded for
// engine/src/asset/raster.zig's test to compare against. stb_truetype is never in the build:
// fetch stb_truetype.h (public domain or MIT) into a scratch directory beside a copy of this
// file and build it there:
//
//   zig cc -O2 -o raster_reference raster_reference.c -lm
//   ./raster_reference Go-Regular.ttf go-regular.coverage
//
// Layout, little-endian: "FRRC", u32 version 1, u32 count, then per glyph: u32 codepoint,
// u16 em pixels, u8 shift index, u8 zero, i32 left, i32 top, u16 width, u16 height,
// u32 run bytes, then (length 1..255, value) pairs covering width x height, rows top first.
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const int sizes[] = {8, 11, 12, 16, 24, 36, 64, 128};
static const float shifts[2][2] = {{0.0f, 0.0f}, {0.25f, 0.5f}};

static void u32(FILE *f, unsigned v) { fwrite(&v, 4, 1, f); }
static void u16(FILE *f, unsigned short v) { fwrite(&v, 2, 1, f); }

int main(int argc, char **argv) {
  FILE *in = fopen(argv[1], "rb"); fseek(in, 0, SEEK_END); long n = ftell(in); fseek(in, 0, SEEK_SET);
  unsigned char *b = malloc(n); fread(b, 1, n, in); fclose(in);
  stbtt_fontinfo fi; if (!stbtt_InitFont(&fi, b, 0)) return 1;
  FILE *out = fopen(argv[2], "wb");
  fwrite("FRRC", 1, 4, out); u32(out, 1); long count_at = ftell(out); u32(out, 0);
  unsigned count = 0;
  for (int range = 0; range < 2; range++) {
    int lo = range ? 0xA1 : 0x21, hi = range ? 0xFF : 0x7E;
    for (int cp = lo; cp <= hi; cp++) {
      int g = stbtt_FindGlyphIndex(&fi, cp);
      if (!g || stbtt_IsGlyphEmpty(&fi, g)) continue;
      for (int s = 0; s < 8; s++) for (int k = 0; k < 2; k++) {
        float scale = stbtt_ScaleForMappingEmToPixels(&fi, (float)sizes[s]);
        int x0, y0, x1, y1;
        stbtt_GetGlyphBitmapBoxSubpixel(&fi, g, scale, scale, shifts[k][0], shifts[k][1], &x0, &y0, &x1, &y1);
        int w = x1 - x0, h = y1 - y0;
        unsigned char *px = calloc((size_t)w * h + 1, 1);
        // stbtt_MakeGlyphBitmapSubpixel's body, with the flatness raster.zig holds curves to
        // (1/64 pixel) in place of its fixed 0.35, so the two differ by scan conversion alone.
        stbtt_vertex *verts; int nv = stbtt_GetGlyphShape(&fi, g, &verts);
        stbtt__bitmap gbm = {w, h, w, px};
        if (w && h) stbtt_Rasterize(&gbm, 1.0f / 64.0f, verts, nv, scale, scale, shifts[k][0], shifts[k][1], x0, y0, 1, NULL);
        stbtt_FreeShape(&fi, verts);
        unsigned char *runs = malloc((size_t)w * h * 2 + 2); size_t r = 0;
        for (int i = 0; i < w * h;) { int j = i; while (j < w * h && j - i < 255 && px[j] == px[i]) j++; runs[r++] = (unsigned char)(j - i); runs[r++] = px[i]; i = j; }
        u32(out, cp); u16(out, sizes[s]); fputc(k, out); fputc(0, out);
        u32(out, (unsigned)x0); u32(out, (unsigned)y0); u16(out, w); u16(out, h); u32(out, (unsigned)r);
        fwrite(runs, 1, r, out); free(runs); free(px); count++;
      }
    }
  }
  fseek(out, count_at, SEEK_SET); u32(out, count); fclose(out);
  printf("%u glyph renders\n", count);
  return 0;
}
