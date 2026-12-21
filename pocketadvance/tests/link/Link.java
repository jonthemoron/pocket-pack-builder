// Test only: runs two copies of emulator.wasm linked by cable, the way main.lua does.
// java -cp <the add-on's wasm jars>;. Link emulator.wasm link_a.gba link_b.gba 600
import run.endive.compiler.MachineFactoryCompiler; import run.endive.runtime.*; import run.endive.wasm.*; import run.endive.wasi.*; import java.nio.file.*; import java.nio.file.Files;
public class Link { static int EX;
 static Instance make(String wasm, String game) throws Exception {
  Instance in = Instance.builder(Parser.parse(Files.readAllBytes(Path.of(wasm)))).withImportValues(ImportValues.builder().addFunction(WasiPreview1.builder().withOptions(WasiOptions.builder().build()).build().toHostFunctions()).build()).withStart(false).withMachineFactory(MachineFactoryCompiler::compile).withMemoryFactory(ByteArrayMemory::new).build();
  in.export("_initialize").apply(); byte[] rom = Files.readAllBytes(Path.of(game)); int p = (int)in.export("alloc").apply(rom.length)[0], s = (int)in.export("alloc").apply(4)[0]; in.memory().write(p, rom); in.export("load").apply(p, rom.length, s, 0, 0); return in; }
 static long call(Instance i, String n, long... a) { return i.export(n).apply(a)[0 < 1 ? 0 : 0]; }
 static long c(Instance i, String n, long... a) { long[] r = i.export(n).apply(a); return r == null || r.length == 0 ? 0 : r[0]; }
 static void exchange(Instance m, Instance s) { long mode = c(m, "linkTake"); if (mode == 0) return; EX++; long reply = c(s, "linkReceive", mode, c(m, "linkData"), c(m, "linkCycles")); c(m, "linkReply", reply); }
 public static void main(String[] a) throws Exception {
  Instance A = make(a[0], a[1]), B = make(a[0], a[2]); int frames = Integer.parseInt(a[3]); boolean linked = a.length < 5;
  if (linked) { c(A, "link", 0); c(B, "link", 1); }
  long t = System.nanoTime(); long calls = 0;
  for (int f = 0; f < frames; f++) {
   if (!linked) { c(A, "frame", 0, 0); c(B, "frame", 0, 0); continue; }
   boolean da = false, db = false; long ta = 0, tb = 0;
   while (!(da && db)) {
    if (!da && (db || ta <= tb)) { long r = c(A, "run", 0, 0, Math.max(tb - ta, 0) + 2048); ta += r >> 2; da = (r & 1) != 0; calls++; if ((r & 2) != 0) exchange(A, B); }
    else { long r = c(B, "run", 0, 0, Math.max(ta - tb, 0) + 2048); tb += r >> 2; db = (r & 1) != 0; calls++; if ((r & 2) != 0) exchange(B, A); }
   }
  }
  System.out.println("exchanges " + EX + " A siocnt " + Long.toHexString(c(A,"peek",0x4000128)) + " B siocnt " + Long.toHexString(c(B,"peek",0x4000128)) + " rcnt " + Long.toHexString(c(A,"peek",0x4000134)));System.out.printf("%d frames in %.0f ms, %d run calls%n", frames, (System.nanoTime() - t) / 1e6, calls);
  for (Instance i : new Instance[] { A, B }) { StringBuilder sb = new StringBuilder(); for (int k = 0; k < 82; k++) sb.append(String.format("%x ", c(i, "peek", 0x2000000 + 4 * k) & 0xFFFFFFFFL)); System.out.println(sb); }
 }}
