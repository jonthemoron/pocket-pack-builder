"""Splits mGBA's largest functions into smaller ones, without changing what they do.
Java never speeds up very large functions, so the emulator is about three times slower without this.
Usage: python split.py MGBA_SOURCE   (running it again does nothing)
"""
import sys,re
R=sys.argv[1]+'/src/gba/'
H='#define ONE __attribute__((noinline))\n#define ALL static inline __attribute__((always_inline))\n#define KNOWN(X) if (!(X)) __builtin_unreachable()\n'
# backgrounds
p=R+'renderers/software-mode0.c'; s=open(p).read()
if 'define KNOWN' in s: sys.exit()
sig='void GBAVideoSoftwareRendererDrawBackgroundMode0(struct GBAVideoSoftwareRenderer* renderer, struct GBAVideoSoftwareBackground* background, int y) {'
assert s.count(sig)==1
s=s.replace(sig,H+'ALL void _mode0(struct GBAVideoSoftwareRenderer* renderer, struct GBAVideoSoftwareBackground* background, int y, const int V) {')
s=s.replace('	if (!objwinSlowPath) {\n		if (!(flags & FLAG_TARGET_2)) {','	if (!(V & 1)) {\n		if (!(flags & FLAG_TARGET_2)) {',1)
tail=s.index('	if (!(V & 1)) {'); t=s[tail:].replace('!(flags & FLAG_TARGET_2)','!(V & 2)').replace('!background->multipalette','!(V & 4)'); s=s[:tail]+t
a='	if (background->mosaic && GBAMosaicControlGetBgH(renderer->mosaic)) { \\'; assert s.count(a)==1; s=s.replace(a,'	if (V & 8) { \\')
# eight pixels as a loop
for n in ('0, 1, 2, 3, 4, 5, 6, 7','7, 6, 5, 4, 3, 2, 1, 0'):
    blk=''.join('				BACKGROUND_DRAW_PIXEL_16(BLEND, OBJWIN, %s); \\\n'%i for i in n.split(', ')); assert s.count(blk)==1
    s=s.replace(blk,'				_Pragma("clang loop unroll(disable)") for (int i = 0; i < 8; ++i) { BACKGROUND_DRAW_PIXEL_16(BLEND, OBJWIN, %s); } \\\n'%('i' if n[0]=='0' else '7 - i'))
A='struct GBAVideoSoftwareRenderer* renderer, struct GBAVideoSoftwareBackground* background, int y'
s+='\n'+''.join(f'ONE static void _mode0_{i}({A}) {{ _mode0(renderer, background, y, {i}); }}\n' for i in range(16))
s+=sig+'\n	int v = (GBARegisterDISPCNTIsObjwinEnable(renderer->dispcnt) ? 1 : 0) | (background->flags & FLAG_TARGET_2 ? 2 : 0) | (background->multipalette ? 4 : 0) | (background->mosaic && GBAMosaicControlGetBgH(renderer->mosaic) ? 8 : 0);\n	switch (v) {\n'+''.join(f'	case {i}: _mode0_{i}(renderer, background, y); break;\n' for i in range(16))+'	}\n}\n'
open(p,'w').write(s)
# sprites
p=R+'renderers/software-obj.c'; s=open(p).read()
m=re.search(r'int GBAVideoSoftwareRendererPreprocessSprite\(struct GBAVideoSoftwareRenderer\* renderer, struct GBAObj\* sprite, int index, int y\) \{',s); sig=m.group(0)
e=s.index('\n}\n',m.start())+3
body=s[m.start():e].replace(sig,'ALL int _sprite(struct GBAVideoSoftwareRenderer* renderer, struct GBAObj* sprite, int index, int y, const int V) {')
body=body.replace('if (GBAObjAttributesAIsTransformed(sprite->a)) {\n		int totalWidth','if (V & 1) {\n		int totalWidth')
assert body.count('if (!GBAObjAttributesAIs256Color(sprite->a)) {')==2
body=body.replace('if (!GBAObjAttributesAIs256Color(sprite->a)) {','if (!(V & 2)) {')
assert body.count('} else if (mosaicH > 1) {')==4; body=body.replace('} else if (mosaicH > 1) {','} else if ((V & 4) && mosaicH > 1) {')
n=body.count('if (flags & FLAG_OBJWIN) {'); assert n==4,n; body=body.replace('if (flags & FLAG_OBJWIN) {','if ((V & 4) && (flags & FLAG_OBJWIN)) {')
assert body.count('} else if (objwinSlowPath) {')==4; body=body.replace('} else if (objwinSlowPath) {','} else if ((V & 4) && objwinSlowPath) {')
B='struct GBAVideoSoftwareRenderer* renderer, struct GBAObj* sprite, int index, int y'
new=H+body+''.join(f'ONE static int _sprite_{i}({B}) {{ return _sprite(renderer, sprite, index, y, {i}); }}\n' for i in range(8))
new+=sig+'\n	int v = (GBAObjAttributesAIsTransformed(sprite->a) ? 1 : 0) | (GBAObjAttributesAIs256Color(sprite->a) ? 2 : 0) | (GBAObjAttributesAIsMosaic(sprite->a) || GBAObjAttributesAGetMode(sprite->a) == OBJ_MODE_OBJWIN || GBARegisterDISPCNTIsObjwinEnable(renderer->dispcnt) ? 4 : 0);\n	switch (v) {\n'+''.join(f'	case {i}: return _sprite_{i}(renderer, sprite, index, y);\n' for i in range(8))+'	}\n	return 0;\n}\n'
s=s[:m.start()]+new+s[e:]; open(p,'w').write(s)
# block loads and stores
p=R+'memory.c'; s=open(p).read()
for k,(name,first) in enumerate((('GBALoadMultiple','BIOS'),('GBAStoreMultiple','WORKING_RAM'))):
    sig=f'uint32_t {name}(struct ARMCore* cpu, uint32_t address, int mask, enum LSMDirection direction, int* cycleCounter) {{'
    assert s.count(sig)==1; a=s.index(sig); e=s.index('\n}\n',a)+3
    body=s[a:e].replace(sig,f'ALL uint32_t _{name}(struct ARMCore* cpu, uint32_t address, int mask, enum LSMDirection direction, int* cycleCounter, const int V) {{')
    q='	switch (region) {\n'; assert body.count(q)==1
    body=body.replace(q,'	if (V < 16) { KNOWN(region == V); } else if (V == 16) { KNOWN(region >= REGION_CART0 && region <= REGION_CART2_EX); } else { KNOWN(region != REGION_WORKING_RAM && region != REGION_WORKING_IRAM && !(region >= REGION_CART0 && region <= REGION_CART2_EX)); }\n'+q)
    C='struct ARMCore* cpu, uint32_t address, int mask, enum LSMDirection direction, int* cycleCounter'
    V=['REGION_WORKING_RAM','REGION_WORKING_IRAM','16','17']
    new=(H if k==0 else '')+body+''.join(f'ONE static uint32_t _{name}_{i}({C}) {{ return _{name}(cpu, address, mask, direction, cycleCounter, {v}); }}\n' for i,v in enumerate(V))
    new+=sig+'''
	uint32_t at = address;
	if (direction & LSM_D) at -= (popcount32(mask) << 2) - 4;
	if (direction & LSM_B) at += direction & LSM_D ? -4 : 4;
	int region = at >> BASE_OFFSET;
	if (region == REGION_WORKING_IRAM) return _N_1(cpu, address, mask, direction, cycleCounter);
	if (region == REGION_WORKING_RAM) return _N_0(cpu, address, mask, direction, cycleCounter);
	if (region >= REGION_CART0 && region <= REGION_CART2_EX) return _N_2(cpu, address, mask, direction, cycleCounter);
	return _N_3(cpu, address, mask, direction, cycleCounter);
}
'''.replace('_N_',f'_{name}_')
    s=s[:a]+new+s[e:]
open(p,'w').write(s)
