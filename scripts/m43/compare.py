# M43's check of a compiled font against stb_truetype (docs/design/text.md §11, ADR-0094).
#
#   python3 -I compare.py <font.ffnt> <stb_dump output>
#
# Reads the .ffnt fpack wrote and the reference stb_dump.c printed, and reports every glyph
# whose map entry, advance, side bearing, contour count or box differs, and the pair counts.
# A developer script, never part of the build.
import struct, sys
ffnt, stb = sys.argv[1], sys.argv[2]
b = open(ffnt, 'rb').read()
upem, ng, asc, desc, gap, flags, nmap, npairs, npts, ncont = struct.unpack_from('<HHhhhHIIII', b, 8)
at = 36
cmap = {}
for i in range(nmap):
    cp, g, _ = struct.unpack_from('<IHH', b, at); at += 8; cmap[cp] = g
glyphs = []
for i in range(ng):
    glyphs.append(struct.unpack_from('<HhhhhhIHH', b, at)); at += 20
ref_map, ref_glyphs, ref_pairs = {}, {}, []
for line in open(stb):
    w = line.split()
    if w[0] == 'glyphs': ref_ng = int(w[1])
    elif w[0] == 'vmetrics': ref_v = tuple(map(int, w[1:]))
    elif w[0] == 'map': ref_map[int(w[1])] = int(w[2])
    elif w[0] == 'glyph': ref_glyphs[int(w[1])] = tuple(map(int, w[2:]))
    elif w[0] == 'pair': ref_pairs.append(tuple(map(int, w[1:])))
problems = 0
def bad(*a):
    global problems; problems += 1
    if problems < 20: print('MISMATCH', *a)
if ng != ref_ng: bad('glyph count', ng, ref_ng)
if (asc, desc, gap) != ref_v: bad('vmetrics', (asc, desc, gap), ref_v)
if cmap != ref_map: bad('map', len(cmap), len(ref_map), sorted(set(cmap.items()) ^ set(ref_map.items()))[:5])
for i, g in enumerate(glyphs):
    adv, lsb, x0, y0, x1, y1, fc, nc, _ = g
    radv, rlsb, rmoves, rx0, ry0, rx1, ry1 = ref_glyphs[i]
    if (adv, lsb) != (radv, rlsb): bad('hmetrics', i, (adv, lsb), (radv, rlsb))
    if nc != rmoves: bad('contours', i, nc, rmoves)
    if nc and (x0, y0, x1, y1) != (rx0, ry0, rx1, ry1): bad('box', i, (x0, y0, x1, y1), (rx0, ry0, rx1, ry1))
if npairs != len(ref_pairs): bad('pairs', npairs, len(ref_pairs))
print(f'glyphs {ng} map {nmap} contours {ncont} points {npts} pairs {npairs} upem {upem} metrics {asc} {desc} {gap}; mismatches {problems}')
