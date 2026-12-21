// Runs a Lua file in the same Lua engine and with the same libraries Hold My Items gives to packs.
import java.nio.file.*;
import org.luaj.vm2.*;
import org.luaj.vm2.compiler.LuaC;
import org.luaj.vm2.lib.*;
import org.luaj.vm2.lib.jse.*;

public class Run {
    public static void main(String[] args) throws Exception {
        Globals g = new Globals();
        g.load(new JseBaseLib());
        g.load(new PackageLib());
        g.load(new Bit32Lib());
        g.load(new TableLib());
        g.load(new StringLib());
        g.load(new CoroutineLib());
        g.load(new JseMathLib());
        LoadState.install(g);
        LuaC.install(g);
        g.set("shared", new LuaTable());
        g.set("readfile", new OneArgFunction() {
            public LuaValue call(LuaValue p) {
                try { return LuaString.valueOf(Files.readAllBytes(Path.of(p.tojstring()))); }
                catch (java.io.IOException e) { return NIL; }
            }
        });
        g.set("writefile", new TwoArgFunction() {
            public LuaValue call(LuaValue p, LuaValue s) {
                LuaString b = s.checkstring();
                try { Files.write(Path.of(p.tojstring()), java.util.Arrays.copyOfRange(b.m_bytes, b.m_offset, b.m_offset + b.m_length)); }
                catch (java.io.IOException e) { throw new LuaError(e); }
                return NIL;
            }
        });
        g.set("millis", new ZeroArgFunction() {
            public LuaValue call() { return valueOf(System.nanoTime() / 1e6); }
        });
        for (int i = 1; i < args.length; i++) {
            String[] kv = args[i].split("=", 2);
            g.set(kv[0], kv[1].matches("\\d+") ? LuaValue.valueOf(Integer.parseInt(kv[1])) : LuaValue.valueOf(kv[1]));
        }
        g.loadfile(args[0]).call();
    }
}
