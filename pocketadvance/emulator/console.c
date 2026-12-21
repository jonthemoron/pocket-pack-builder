/* Connects mGBA to the Lua script of the pack. Subject to the Mozilla Public License 2.0, like mGBA itself. */
#include <mgba/core/blip_buf.h>
#include <mgba/core/config.h>
#include <mgba/core/core.h>
#include <mgba/core/log.h>
#include <mgba/gba/core.h>
#include <mgba/internal/gba/gba.h>
#include <mgba/internal/gba/io.h>
#include <mgba/internal/gba/sio.h>
#include <mgba-util/vfs.h>
#include <math.h>

#define EXPORT(n) __attribute__((export_name(#n)))
enum { W = 240, H = 160, RATE = 32768, CHECK_EVERY = 10 };

static struct mCore* core;
static color_t drawn[256 * H];
static uint32_t shown[W * H];           /* R, G, B, A bytes */
static uint32_t colors[0x8000];
static int16_t sound[4096 * 2];
static int soundFrames;

static uint32_t storedHash;
static uint32_t seenHash;
static int checks;
static bool changed;

static void quiet(struct mLogger* l, int c, enum mLogLevel v, const char* f, va_list a) {
	(void) l; (void) c; (void) v; (void) f; (void) a;
}
static struct mLogger logger = { .log = quiet };

EXPORT(alloc) void* x_alloc(int size) {
	return malloc(size);
}

/* 0: full strength. 1: softer, the colours of the real screen run into each other and its dark tones are darker. */
EXPORT(colors) void x_colors(int natural) {
	for (int i = 0; i < 0x8000; ++i) {
		double r = (i & 31) / 31.0, g = (i >> 5 & 31) / 31.0, b = (i >> 10) / 31.0;
		if (natural) {
			double in = 2.6, out = 1 / 2.2;
			r = pow(r, in); g = pow(g, in); b = pow(b, in);
			double r2 = pow(.84 * r + .16 * g, out);
			double g2 = pow(.09 * r + .78 * g + .13 * b, out);
			double b2 = pow(.10 * r + .12 * g + .78 * b, out);
			r = r2; g = g2; b = b2;
		}
		colors[i] = 0xFF000000u | (uint32_t) (b * 255 + .5) << 16 | (uint32_t) (g * 255 + .5) << 8 | (uint32_t) (r * 255 + .5);
	}
}

static struct GBASavedata* savedata(void) {
	return &((struct GBA*) core->board)->memory.savedata;
}

/* The game writes straight into this memory. */
static const uint32_t* saveMemory(size_t* size) {
	struct VFile* vf = savedata()->vf;
	*size = vf ? vf->size(vf) : 0;
	return *size ? vf->map(vf, *size, MAP_READ) : NULL;
}

/* 0 for a cartridge that has never been written to */
static uint32_t hashSave(void) {
	size_t size;
	const uint32_t* p = saveMemory(&size);
	uint32_t hash = 2166136261u, all = 0xFFFFFFFFu;
	size_t game = size & ~(size_t) 0xFF;
	for (size_t i = 0; i < size / 4; ++i) {
		hash = (hash ^ p[i]) * 16777619u;
		hash ^= hash >> 15;
		if (i < game / 4) all &= p[i];
	}
	return all == 0xFFFFFFFFu ? 0 : hash ? hash : 1;
}

/* ---------------------------------------------------------------- link cable
   Two consoles are two copies of this module. The Lua script runs them in turns and carries the data between them:
   when one starts a transfer, run() stops, the script hands the data to the other one (linkReceive) and its answer
   back (linkReply). Both finish the transfer when its time is up, like the real cable. */
static struct GBASIODriver cable;
static struct mTimingEvent pause, finish;
static int player = -1;                 /* -1 no cable, 0 the parent, 1 the child */
static int sending;                     /* this one started a transfer the script has not taken yet */
static int sentMode, sentCycles;
static uint32_t sentData, received;

static struct GBA* board(void) {
	return core->board;
}

static uint16_t* io(int reg) {
	return &board()->memory.io[reg >> 1];
}

static uint32_t outgoing(int mode) {
	switch (mode) {
	case SIO_MULTI: return *io(REG_SIOMLT_SEND);
	case SIO_NORMAL_8: return *io(REG_SIODATA8) & 0xFF;
	default: return *io(REG_SIODATA32_LO) | (uint32_t) *io(REG_SIODATA32_LO + 2) << 16;
	}
}

static void multiBits(struct GBASIO* sio) {
	sio->siocnt = GBASIOMultiplayerSetSlave(sio->siocnt, player == 1);
	sio->siocnt = GBASIOMultiplayerSetReady(sio->siocnt, 1);
	if (player == 1) sio->rcnt |= 4; else sio->rcnt &= ~4;
}

static void endTransfer(struct mTiming* timing, void* context, uint32_t late) {
	(void) timing; (void) context; (void) late;
	struct GBASIO* sio = &board()->sio;
	uint32_t mine = sentData, theirs = received;
	switch (sio->mode) {
	case SIO_MULTI:
		*io(REG_SIOMULTI0) = player == 1 ? theirs : mine;
		*io(REG_SIOMULTI0 + 2) = player == 1 ? mine : theirs;
		*io(REG_SIOMULTI0 + 4) = 0xFFFF;
		*io(REG_SIOMULTI0 + 6) = 0xFFFF;
		sio->rcnt |= 1;
		sio->siocnt = GBASIOMultiplayerClearBusy(sio->siocnt);
		sio->siocnt = GBASIOMultiplayerSetId(sio->siocnt, player == 1);
		if (GBASIOMultiplayerIsIrq(sio->siocnt)) GBARaiseIRQ(board(), GBA_IRQ_SIO, 0);
		break;
	case SIO_NORMAL_8:
	case SIO_NORMAL_32:
		if (sio->mode == SIO_NORMAL_8) {
			*io(REG_SIODATA8) = theirs & 0xFF;
		} else {
			*io(REG_SIODATA32_LO) = theirs;
			*io(REG_SIODATA32_LO + 2) = theirs >> 16;
		}
		if (GBASIONormalIsStart(sio->siocnt)) {
			sio->siocnt = GBASIONormalClearStart(sio->siocnt);
			if (GBASIONormalIsIrq(sio->siocnt)) GBARaiseIRQ(board(), GBA_IRQ_SIO, 0);
		}
		break;
	default:
		break;
	}
}

static void stopRunning(struct mTiming* timing, void* context, uint32_t late) {
	(void) timing; (void) context; (void) late;
	board()->earlyExit = true;
}

static uint16_t cableWrite(struct GBASIODriver* driver, uint32_t address, uint16_t value) {
	struct GBASIO* sio = driver->p;
	if (address != REG_SIOCNT) return value;
	if (player < 0) {
		/* no cable: what mGBA does without one */
		if (sio->mode == SIO_MULTI) return (value & 0xFF83) | 0xC;
		value |= 4;
		if ((value & 0x81) == 0x81) {
			if (value & 0x4000) GBARaiseIRQ(board(), GBA_IRQ_SIO, 0);
			value &= ~0x80;
		}
		return value;
	}
	bool busy = mTimingIsScheduled(&board()->timing, &finish);
	int cycles = 0;
	if (sio->mode == SIO_MULTI) {
		multiBits(sio);
		value = (value & 0xFF83) | (sio->siocnt & 0x7C);
		if (busy) return value | 0x80;
		if (!(value & 0x80)) return value;
		if (player != 0) return value & ~0x80;   /* only the parent starts */
		cycles = GBASIOCyclesPerTransfer[GBASIOMultiplayerGetBaud(value)][1];
	} else {
		if (busy) return value | 0x80;
		if ((value & 0x81) != 0x81) return value;   /* the other side gives the clock */
		int bits = sio->mode == SIO_NORMAL_8 ? 8 : 32;
		cycles = bits * (value & 2 ? 8 : 64);
	}
	sending = 1;
	sentMode = sio->mode;
	sentCycles = cycles;
	sentData = outgoing(sio->mode);
	received = sio->mode == SIO_MULTI ? 0xFFFF : 0xFFFFFFFF;
	mTimingSchedule(&board()->timing, &finish, cycles);
	mTimingSchedule(&board()->timing, &pause, 0);
	return value;
}

static bool cableLoad(struct GBASIODriver* driver) {
	if (player >= 0 && driver->p->mode == SIO_MULTI) multiBits(driver->p);
	return true;
}

/* -1 takes the cable out, 0 and 1 connect this console as the parent or the child */
EXPORT(link) void x_link(int who) {
	player = who;
	if (player < 0) {
		sending = 0;
		if (mTimingIsScheduled(&board()->timing, &finish)) {
			received = 0xFFFFFFFF;
		}
	} else if (board()->sio.mode == SIO_MULTI) {
		multiBits(&board()->sio);
	}
}

/* the mode of a transfer this console has started, 0 if there is none (modes count from 1 here) */
EXPORT(linkTake) int x_linkTake(void) {
	if (!sending) return 0;
	sending = 0;
	return sentMode + 1;
}
EXPORT(linkData) int x_linkData(void) { return sentData; }
EXPORT(linkCycles) int x_linkCycles(void) { return sentCycles; }

/* The other console started a transfer. Returns what this one sends back. */
EXPORT(linkReceive) int x_linkReceive(int mode, int data, int cycles) {
	struct GBASIO* sio = &board()->sio;
	if (player < 0 || mode - 1 != (int) sio->mode || mTimingIsScheduled(&board()->timing, &finish)) {
		return mode - 1 == SIO_MULTI ? 0xFFFF : -1;
	}
	if (sio->mode == SIO_MULTI) {
		sio->rcnt &= ~1;
		sio->siocnt = GBASIOMultiplayerFillBusy(sio->siocnt);
	} else if (GBASIONormalIsSc(sio->siocnt)) {
		return -1;                       /* both give the clock */
	}
	sentData = outgoing(sio->mode);
	received = data;
	mTimingSchedule(&board()->timing, &finish, cycles);
	return sentData;
}

/* what the other console sent back */
EXPORT(linkReply) void x_linkReply(int data) {
	received = data;
}

/* Returns 0 if the game runs. The rom has to stay in memory, the save is copied. */
EXPORT(load) int x_load(void* rom, int size, const void* save, int saveSize, int clockOffset) {
	mLogSetDefaultLogger(&logger);
	core = GBACoreCreate();
	if (!core || !core->init(core)) return 1;
	mCoreInitConfig(core, NULL);
	core->opts.useBios = false;
	core->opts.skipBios = true;
	core->opts.volume = 0x100;
	core->setVideoBuffer(core, drawn, 256);
	core->setAudioBufferSize(core, 1024);
	mCoreLoadConfig(core);
	if (!core->loadROM(core, VFileFromMemory(rom, size))) return 2;
	core->loadSave(core, VFileMemChunk(save, saveSize));
	core->rtc.override = RTC_WALLCLOCK_OFFSET;
	core->rtc.value = clockOffset * 1000LL;
	core->reset(core);
	/* The pack plays 60 frames a second and the console 59.73, so the sound is stretched by that much. */
	double clock = (double) core->frameCycles(core) * 60;
	blip_set_rates(core->getAudioChannel(core, 0), clock, RATE);
	blip_set_rates(core->getAudioChannel(core, 1), clock, RATE);
	cable.writeRegister = cableWrite;
	cable.load = cableLoad;
	pause = (struct mTimingEvent) { .callback = stopRunning, .name = "Link pause", .priority = 0x80 };
	finish = (struct mTimingEvent) { .callback = endTransfer, .name = "Link transfer", .priority = 0x80 };
	GBASIOSetDriver(&board()->sio, &cable, SIO_NORMAL_8);
	GBASIOSetDriver(&board()->sio, &cable, SIO_MULTI);
	storedHash = seenHash = hashSave();
	x_colors(1);
	return 0;
}

static void frameDone(int draw) {
	struct blip_t* left = core->getAudioChannel(core, 0);
	struct blip_t* right = core->getAudioChannel(core, 1);
	int n = blip_samples_avail(left);
	if (n > 4096 - soundFrames) n = 4096 - soundFrames;
	blip_read_samples(left, sound + soundFrames * 2, n, 1);
	blip_read_samples(right, sound + soundFrames * 2 + 1, n, 1);
	soundFrames += n;
	if (draw) {
		for (int y = 0; y < H; ++y) {
			for (int x = 0; x < W; ++x) {
				uint32_t c = drawn[y * 256 + x];
				shown[y * W + x] = colors[(c >> 3 & 31) | (c >> 6 & 0x3E0) | (c >> 9 & 0x7C00)];
			}
		}
	}
}

/* Skipping the picture saves about half of the work. */
EXPORT(frame) void x_frame(int keys, int draw) {
	board()->video.frameskipCounter = !draw;
	core->setKeys(core, keys);
	core->runFrame(core);
	frameDone(draw);
}

/* Runs a part of a frame, for linked consoles: until the frame is done, about this many cycles have passed or a
   transfer starts. Returns the cycles that passed times 4, plus 2 when a transfer started, plus 1 when the frame
   is done.
   Keys and draw count when a frame begins. */
/* mGBA's own clock, which wraps around */
static uint32_t now(struct GBA* gba) {
	return (uint32_t) mTimingCurrentTime(&gba->timing);
}
static bool inFrame;
static uint32_t frameCounter;
static uint32_t frameStart;
static int frameDraw;
EXPORT(run) int x_run(int keys, int draw, int cycles) {
	struct GBA* gba = board();
	if (!inFrame) {
		inFrame = true;
		frameDraw = draw;
		gba->video.frameskipCounter = !draw;
		core->setKeys(core, keys);
		frameCounter = gba->video.frameCounter;
		frameStart = now(gba);
	}
	uint32_t begin = now(gba);
	while (gba->video.frameCounter == frameCounter
			&& now(gba) - frameStart < VIDEO_TOTAL_LENGTH + VIDEO_HORIZONTAL_LENGTH) {
		if (sending || now(gba) - begin >= (uint32_t) cycles) return (int) (now(gba) - begin) * 4 + (sending ? 2 : 0);
		ARMRunLoop(core->cpu);
	}
	inFrame = false;
	frameDone(frameDraw);
	return (int) (now(gba) - begin) * 4 + (sending ? 2 : 0) + 1;
}

EXPORT(picture) void* x_picture(void) {
	return shown;
}

EXPORT(sound) void* x_sound(void) {
	return sound;
}

/* How many pairs of samples came together since the last call. */
EXPORT(soundFrames) int x_soundFrames(void) {
	int n = soundFrames;
	soundFrames = 0;
	return n;
}

/* Call this every tick. Returns the size of the save when there is a new one to store, otherwise 0.
   Games write a save in many steps, so it waits until nothing has changed for a second. */
EXPORT(newSave) int x_newSave(int now) {
	if (!now && ++checks % CHECK_EVERY) return 0;
	uint32_t hash = hashSave();
	bool same = hash == seenHash;
	seenHash = hash;
	if (!same) {
		changed = true;
		checks = 0;
	}
	if (!changed || (!now && checks < 2 * CHECK_EVERY)) return 0;
	changed = false;
	if (hash == storedHash || !hash) return 0;
	storedHash = hash;
	size_t size;
	saveMemory(&size);
	return size;
}

EXPORT(saveData) const void* x_saveData(void) {
	size_t size;
	return saveMemory(&size);
}

EXPORT(peek) int x_peek(int address) {
	return core->busRead32(core, address);
}
