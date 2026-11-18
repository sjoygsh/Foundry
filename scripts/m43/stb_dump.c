// M43's reference for the font compiler (docs/design/text.md §5, §11; ADR-0094).
//
// Dumps what stb_truetype 1.26 reads from a .ttf -- glyph count, vertical metrics, every
// codepoint's glyph, each glyph's advance, side bearing, contour count and box over all its
// points, and every kerning pair -- for scripts/m43/compare.py to set beside fpack's .ffnt.
// stb_truetype is never in the build: fetch stb_truetype.h (public domain or MIT) into a
// scratch directory beside a copy of this file and build it there:
//
//   zig cc -O2 -o dump stb_dump.c -lm && ./dump Go-Regular.ttf > go.stb.txt
//
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"
#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
  FILE *f = fopen(argv[1], "rb"); fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
  unsigned char *b = malloc(n); fread(b, 1, n, f); fclose(f);
  stbtt_fontinfo fi; if (!stbtt_InitFont(&fi, b, 0)) return 1;
  int asc, desc, gap; stbtt_GetFontVMetrics(&fi, &asc, &desc, &gap);
  printf("glyphs %d\nvmetrics %d %d %d\n", fi.numGlyphs, asc, desc, gap);
  for (int c = 0; c <= 0x10FFFF; c++) { int g = stbtt_FindGlyphIndex(&fi, c); if (g) printf("map %d %d\n", c, g); }
  for (int g = 0; g < fi.numGlyphs; g++) {
    int adv, lsb; stbtt_GetGlyphHMetrics(&fi, g, &adv, &lsb);
    stbtt_vertex *v; int nv = stbtt_GetGlyphShape(&fi, g, &v);
    int x0=0,y0=0,x1=0,y1=0, have=0;
    for (int i = 0; i < nv; i++) { int xs[2]={v[i].x,v[i].cx}; int ys[2]={v[i].y,v[i].cy}; int k = v[i].type==STBTT_vcurve?2:1;
      for (int j=0;j<k;j++){ if(!have){x0=x1=xs[j];y0=y1=ys[j];have=1;} if(xs[j]<x0)x0=xs[j]; if(xs[j]>x1)x1=xs[j]; if(ys[j]<y0)y0=ys[j]; if(ys[j]>y1)y1=ys[j]; } }
    int moves=0; for (int i=0;i<nv;i++) if (v[i].type==STBTT_vmove) moves++;
    printf("glyph %d %d %d %d %d %d %d %d\n", g, adv, lsb, moves, x0, y0, x1, y1);
    stbtt_FreeShape(&fi, v);
  }
  int kp = 0; for (int a = 0; a < fi.numGlyphs; a++) for (int c = 0; c < fi.numGlyphs; c++) { int k = stbtt_GetGlyphKernAdvance(&fi, a, c); if (k) { printf("pair %d %d %d\n", a, c, k); kp++; } }
  printf("pairs %d\n", kp);
  return 0;
}
