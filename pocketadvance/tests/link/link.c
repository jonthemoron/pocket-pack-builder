/* test only: 64 transfers in multiplayer mode, then 16 in normal 32 bit mode. Results in EWRAM. */
typedef unsigned short u16; typedef unsigned int u32;
#define R16(a) (*(volatile u16*)(0x4000000 + (a)))
#define R32(a) (*(volatile u32*)(0x4000000 + (a)))
#define OUT ((volatile u32*)0x2000000)
__attribute__((naked, section(".head"), target("arm"))) void head(void) { __asm__("b 1f\n .space 220\n 1: mov r0,#0x1F\n msr cpsr_c,r0\n ldr sp,=0x3007F00\n ldr r0,=main\n bx r0\n .ltorg\n"); }
static void wait(int n) { for (volatile int i = 0; i < n; i++); }
__attribute__((used)) void main(void) {
	OUT[0] = 0; OUT[1] = 0;
	R16(0x134) = 0;                     /* RCNT: serial */
	R16(0x128) = 0x2003;                /* multiplayer, 115200 baud */
	wait(2000000);                      /* about 3 seconds, until the other console is there */
	int child = R16(0x128) >> 2 & 1;
	OUT[0] = child ? 2 : 1;
	R16(0x12A) = 0x5555;
	if (!child) wait(2000000);           /* until the other one has seen the cable too */
	for (int i = 0; i < 64; i++) {
		if (!child) {
			wait(3000);
			R16(0x12A) = i;
			R16(0x128) = 0x2083;
			while (R16(0x128) & 0x80);
			OUT[2 + i] = R16(0x120) | (u32) R16(0x122) << 16;
		} else {
			while (!(R16(0x128) & 0x80));
			while (R16(0x128) & 0x80);
			OUT[2 + i] = R16(0x120) | (u32) R16(0x122) << 16;
			R16(0x12A) = ~R16(0x120);
		}
		OUT[1] = i + 1;
	}
	R16(0x128) = 0x1000;                /* normal mode, 32 bit */
	for (int i = 0; i < 16; i++) {
		if (!child) {
			wait(30000);
			R32(0x120) = 0x1000 + i;
			R16(0x128) = 0x1081;
			while (R16(0x128) & 0x80);
		} else {
			R32(0x120) = 0xA0000000 + i;
			R16(0x128) = 0x1080;
			while (R16(0x128) & 0x80);
		}
		OUT[66 + i] = R32(0x120);
		OUT[1] = 65 + i;
	}
	OUT[1] = 100;
	for (;;);
}
