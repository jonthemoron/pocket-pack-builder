/* Star Catch, a small test game for the Game Boy Advance. make_demo.py builds it. */
typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
#include "art.h"

#define REG16(a) (*(volatile u16*) (0x4000000 + (a)))
#define REG32(a) (*(volatile u32*) (0x4000000 + (a)))
#define PALETTE ((volatile u16*) 0x5000000)
#define VIDEO ((volatile u32*) 0x6000000)
#define MAP(n) ((volatile u16*) (0x6000000 + (n) * 0x800))
#define SPRITE_TILES ((volatile u32*) 0x6010000)
#define OAM ((volatile u16*) 0x7000000)
#define SRAM ((volatile u8*) 0xE000000)
#define COUNT(a) (int) (sizeof(a) / sizeof(*(a)))
enum { A = 1, B = 2, SELECT = 4, START = 8, RIGHT = 16, LEFT = 32, UP = 64, DOWN = 128, R = 256, L = 512 };
enum { STARS = 5, FLOOR = 136 };

__attribute__((naked, section(".head"), target("arm"))) void head(void) {
	__asm__("b 1f\n .space 188\n 1: mov r0,#0x12\n msr cpsr_c,r0\n ldr sp,=0x3007FA0\n mov r0,#0x1F\n msr cpsr_c,r0\n"
		" ldr sp,=0x3007F00\n ldr r0,=main\n bx r0\n .ltorg\n");
}

/* acknowledges the interrupt and tells the BIOS about it */
__attribute__((naked, target("arm"))) static void interrupt(void) {
	__asm__("mov r3,#0x4000000\n ldr r2,[r3,#0x200]\n and r2,r2,r2,lsr #16\n add r3,r3,#0x200\n strh r2,[r3,#2]\n"
		" ldr r3,=0x3007FF8\n ldrh r1,[r3]\n orr r1,r1,r2\n strh r1,[r3]\n bx lr\n .ltorg\n");
}

static int x, y, speed, rise, facing, grounded;   /* position and speed in 1/256 pixels */
static int starX[STARS], starY[STARS];
static int count, best, night, frame, spot, place, pop;
static u32 keys, before;

static void print(int column, int row, const char* text) {
	for (; *text; ++text) MAP(27)[row * 32 + column++] = LETTERS[(u8) *text];
}

static void number(int column, int row, int value) {
	static const int POWERS[] = { 100, 10, 1 };
	char text[4];
	for (int i = 0; i < 3; ++i) {
		int digit = 0;
		while (value >= POWERS[i] && digit < 9) value -= POWERS[i], ++digit;
		text[i] = '0' + digit;
	}
	text[3] = 0;
	print(column, row, text);
}

static void colors(void) {
	const u16* p = night ? NIGHT : DAY;
	for (int i = 1; i < 64; ++i) PALETTE[i] = p[i];
}

static void placeStar(int i) {
	/* above one of the platforms or the ground */
	const u8* p = &PLATFORMS[place * 3];
	starX[i] = ((p[0] + p[1]) * 4 + (spot * 37 & 63)) & 511;
	starY[i] = spot & 1 ? p[2] * 8 - 22 : FLOOR - 40;
	++spot;
	place = place > 3 ? place - 4 : place + 3;
}

static void reset(void) {
	x = 24 << 8, y = (FLOOR - 16) << 8, speed = rise = count = spot = place = 0, grounded = 1;
	for (int i = 0; i < STARS; ++i) placeStar(i);
	number(9, 1, 0);
}

static int wrapped(int d) {                 /* distance in a world that goes round after 512 pixels */
	d &= 511;
	return d > 255 ? d - 512 : d;
}

static void move(void) {
	int top = keys & (L | R) ? 800 : 480;
	int want = keys & RIGHT ? top : keys & LEFT ? -top : 0;
	speed += speed < want ? 32 : speed > want ? -32 : 0;
	if (want) facing = want < 0;
	x = (x + speed) & 0x1FFFF;
	if (grounded && keys & ~before & A) {
		rise = -1400, grounded = 0;
		REG16(0x60) = 0x27, REG16(0x62) = 0x8180 | 10, REG16(0x64) = 0xC000 | 1100;
	}
	if (!(keys & A) && rise < -500) rise = -500;
	rise += 64;
	if (rise > 1500) rise = 1500;
	int feet = (y >> 8) + 16, next = y + rise;
	grounded = 0;
	if (rise >= 0) {
		int land = FLOOR, middle = ((x >> 8) + 8) & 511;
		for (int i = 0; i < 21; i += 3) {
			int row = PLATFORMS[i + 2] * 8;
			if (middle >= PLATFORMS[i] * 8 - 4 && middle < PLATFORMS[i + 1] * 8 + 4 && feet <= row && row < land) land = row;
		}
		if ((next >> 8) + 16 >= land) next = (land - 16) << 8, rise = 0, grounded = 1;
	}
	y = next;
}

static void catchStars(void) {
	for (int i = 0; i < STARS; ++i) {
		int dx = wrapped(starX[i] - (x >> 8)), dy = starY[i] - (y >> 8);
		if (dx > -13 && dx < 13 && dy > -13 && dy < 13) {
			placeStar(i);
			if (count < 999) ++count;
			number(9, 1, count);
			pop = 12;
			if (count > best) {
				best = count;
				number(25, 1, best);
				SRAM[0] = 'S', SRAM[1] = 'C', SRAM[2] = best, SRAM[3] = best >> 8;
			}
		}
	}
	if (pop) {                              /* three quick notes */
		static const u16 NOTES[] = { 1923, 1899, 1860 };
		if (!(pop & 3)) REG16(0x68) = 0xA280, REG16(0x6C) = 0x8000 | NOTES[(pop >> 2) - 1];
		--pop;
	}
}

static void music(void) {
	if (frame & 7) return;
	int step = frame >> 3 & 31;
	if (TUNE[step] && !pop) REG16(0x68) = 0x5240, REG16(0x6C) = 0x8000 | TUNE[step];
	if (BASS[step]) REG16(0x74) = 0x8000 | BASS[step];
	if (!(step & 3)) REG16(0x78) = step & 4 ? 0x4100 : 0x3100, REG16(0x7C) = step & 4 ? 0x8012 : 0x8063;
}

static void sprite(int n, int sx, int sy, int shape, int tile) {
	volatile u16* o = &OAM[n * 4];
	int hidden = sx < -32 || sx > 239;
	o[0] = hidden ? 0x200 : (sy & 255) | (n ? 0x300 : 0);
	o[1] = (sx & 511) | 0x4000 | shape;
	o[2] = tile;
}

static void show(void) {
	int camera = (x >> 8) - 112;
	int bounce = grounded && speed ? frame >> 2 & 1 : 0;
	REG16(0x10) = 0, REG16(0x12) = 0;
	REG16(0x14) = camera & 511;
	REG16(0x18) = camera >> 1;
	REG16(0x1C) = (camera >> 2) + (frame >> 3);
	sprite(0, 112, (y >> 8) - bounce, facing ? 0x1000 : 0, 0);
	for (int i = 0; i < STARS; ++i) {
		/* turning sprites get twice the room, so nothing is cut off */
		sprite(i + 1, wrapped(starX[i] - camera - 104) + 96, starY[i] - 8 + (SINE[(frame * 3 + i * 50) & 255] >> 6), 0x200 * (i + 1), 4 | 1 << 12);
		int angle = (SINE[(frame * 2 + i * 40) & 255] >> 3) & 255, size = 256 + (SINE[(frame * 5 + i * 30) & 255] >> 3);
		int s = SINE[angle] * size >> 8, c = SINE[(angle + 64) & 255] * size >> 8;
		volatile u16* m = &OAM[(i + 1) * 16 + 3];
		m[0] = c, m[4] = s, m[8] = -s, m[12] = c;
	}
	/* the sky: a new colour for every line */
	const u16* sky = night ? SKY_NIGHT : SKY_DAY;
	REG16(0xDE) = 0;
	PALETTE[0] = sky[0];
	REG32(0xD4) = (u32) (sky + 1), REG32(0xD8) = 0x5000000, REG32(0xDC) = 0xA2400001;
}

__attribute__((used)) void main(void) {
	x = y = speed = rise = facing = count = best = night = frame = spot = place = pop = 0, before = 0;
	for (int i = 0; i < COUNT(TILES); ++i) VIDEO[i] = TILES[i];
	for (int i = 0; i < COUNT(SPRITES); ++i) SPRITE_TILES[i] = SPRITES[i];
	for (int i = 0; i < 32; ++i) PALETTE[256 + i] = SPRITE_COLORS[i];
	for (int i = 0; i < 1024; ++i) MAP(27)[i] = 0, MAP(28)[i] = HILLS[i], MAP(29)[i] = CLOUDS[i];
	for (int i = 0; i < 2048; ++i) MAP(30)[i] = GROUND[i];
	for (int i = 0; i < 128; ++i) OAM[i * 4] = 0x200;
	REG16(0x08) = 27 << 8, REG16(0x0A) = 0x4000 | 30 << 8 | 1, REG16(0x0C) = 28 << 8 | 2, REG16(0x0E) = 29 << 8 | 3;
	REG16(0x50) = 0x2048, REG16(0x52) = 10 << 8 | 8;        /* see-through clouds */
	REG16(0x84) = 0x80, REG16(0x80) = 0xFF55, REG16(0x82) = 2;
	REG16(0x70) = 0x40;
	for (int i = 0; i < 4; ++i) REG32(0x90 + i * 4) = i < 2 ? 0xDCBA9876 >> i * 4 : 0x12345678 << i;
	REG16(0x70) = 0x80, REG16(0x72) = 0x4000;
	colors();
	print(2, 1, "STARS:");
	print(19, 1, "BEST:");
	print(4, 18, "ARROWS RUN  A JUMP  L R");
	if (SRAM[0] == 'S' && SRAM[1] == 'C') best = SRAM[2] | SRAM[3] << 8;
	number(25, 1, best);
	reset();
	*(volatile u32*) 0x3007FFC = (u32) interrupt;
	REG16(4) = 8, REG16(0x200) = 1, REG16(0x208) = 1;
	REG16(0) = 0x1F40;
	for (;; ++frame) {
		__asm__ volatile("swi 5" ::: "r0", "r1", "r2", "r3", "lr", "cc", "memory");
		show();
		keys = ~REG16(0x130) & 1023;
		if (keys & ~before & SELECT) night ^= 1, colors();
		if (keys & ~before & START) reset();
		move();
		catchStars();
		music();
		before = keys;
	}
}
