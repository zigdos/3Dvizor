// 3Dvizor [MODEL [OUTPUT]]: shows a model, or converts it to the
// format of the OUTPUT extension
const std = @import("std");
const builtin = @import("builtin");
const basicz = @import("basicz");
const bz = basicz.bz;
const Engine = basicz.Engine;
const scene = @import("scene.zig");
const convert = @import("convert.zig");
const show = @import("show.zig");
const motion = @import("motion.zig");
const ui = @import("ui.zig");
const Pump = @import("pump.zig").Pump;
const Touchpad = @import("touchpad.zig").Touchpad;
const by_title = @hasField(Touchpad, "display"); // X11
const Camera = view.Camera;
const view = @import("view.zig");
const Dialog = @import("dialog.zig").Dialog;
const look_ = @import("look.zig");
const Look = look_.Look;
const theme = ui.theme;
const Key = ui.Key;
const Rect = ui.Rect;
const V3 = [3]f32;

pub const version = "1.0.0"; // as in build.zig.zon

pub fn run(e: *Engine) !void {
    const r = e.r;
    show.findOldNames(&r.sys);
    // The engine has changed to the folder of the program:
    if (basicz.started_in.len > 0) _ = r.sys.change(r.sys.ctx, .set_folder, basicz.started_in, "");
    var words: [2][]const u8 = undefined;
    var n: usize = 0;
    for (basicz.start_words) |w| if (n < 2 and w.len > 0 and w[0] != '-') {
        words[n] = w;
        n += 1;
    };
    if (n == 2) return convertOnly(e, words[0], words[1]);

    const app = try e.a.create(App);
    app.* = .{ .e = e, .r = r, .a = e.a, .ui = .{ .c = .{ .px = &.{}, .w = 0, .h = 0, .font = bz.picture.ownFont(1) orelse return error.OutOfMemory } } };
    try app.begin();
    if (n == 1) {
        app.open(words[0]);
    } else if (!app.goTo(app.recall("Folder")) and basicz.started_in.len <= 1) {
        // Started from a desktop, the folder is /:
        if (builtin.os.tag != .freestanding) if (std.process.getEnvVarOwned(e.a, "HOME")) |h| {
            _ = app.goTo(h);
        } else |_| {};
    }
    while (true) try app.step();
}

fn convertOnly(e: *Engine, from: []const u8, to: []const u8) !void {
    var b: [600]u8 = undefined;
    const why = convertFile(e, from, to) orelse return;
    Engine.tell(std.fmt.bufPrint(&b, "{s}: {s}", .{ from, why }) catch why);
    if (builtin.os.tag != .freestanding) std.process.exit(1);
}
fn convertFile(e: *Engine, from: []const u8, to: []const u8) ?[]const u8 {
    const sys = &e.r.sys;
    const f = convert.Format.ofName(to) orelse return "the output must end in " ++ convert.Format.list;
    const data = sys.read(sys.ctx, e.a, from) orelse return "it can't be read";
    defer e.a.free(data);
    var here: Beside = .{ .sys = sys, .name = from, .folder = from[0 .. from.len - scene.baseName(from).len] };
    var s = convert.readWith(e.a, data, here.disk()) catch |x| return convert.why(x);
    defer s.deinit();
    var arena = std.heap.ArenaAllocator.init(e.a);
    defer arena.deinit();
    const base = scene.baseName(to);
    const folder = to[0 .. to.len - base.len];
    const saved = convert.save(arena.allocator(), &s, data, f, base[0 .. base.len - f.extension().len], here.disk()) catch return "out of memory";
    if (!sys.write(sys.ctx, to, saved.files[0].data)) return "the output can't be written";
    for (saved.files[1..]) |q| if (put(e.a, sys, folder, q) == .failed) return "a file that goes with the output can't be written";
    if (saved.textures) for (s.images.items) |q| {
        _ = put(e.a, sys, folder, .{ .name = q.name, .data = q.data, .keep = true });
    };
    return null;
}

const Beside = struct {
    sys: *bz.system.System,
    folder: []const u8 = "",
    name: []const u8 = "texture",

    fn disk(x: *Beside) convert.Disk {
        return .{ .ctx = x, .get = get, .stem = stemOf(x.name) };
    }
    fn get(ctx: *anyopaque, a: std.mem.Allocator, name0: []const u8) ?[]u8 {
        const x: *Beside = @ptrCast(@alignCast(ctx));
        const name = whole(a, x.sys, x.folder, name0) catch return null;
        defer a.free(name);
        return x.sys.read(x.sys.ctx, a, name);
    }
};
fn stemOf(name: []const u8) []const u8 {
    const base = scene.baseName(name);
    return base[0 .. std.mem.lastIndexOfScalar(u8, base, '.') orelse base.len];
}
fn whole(a: std.mem.Allocator, sys: *bz.system.System, folder: []const u8, name: []const u8) ![]u8 {
    var b: [4096]u8 = undefined;
    const back = std.mem.indexOfScalar(u8, sys.folder(sys.ctx, &b), '\\') != null;
    const own = name.len > 0 and (name[0] == '/' or name[0] == '\\' or (name.len > 1 and name[1] == ':'));
    const mark: []const u8 = if (own or folder.len == 0 or folder[folder.len - 1] == '/' or folder[folder.len - 1] == '\\') "" else if (back) "\\" else "/";
    const o = try std.mem.concat(a, u8, &.{ if (own) "" else folder, mark, name });
    for (o[o.len - name.len ..]) |*c| if (c.* == '/' or c.* == '\\') {
        c.* = if (back) '\\' else '/';
    };
    return o;
}
const Put = enum { done, stays, other, failed };
fn put(a: std.mem.Allocator, sys: *bz.system.System, folder: []const u8, f: convert.File) Put {
    const name = whole(a, sys, folder, f.name) catch return .failed;
    defer a.free(name);
    if (f.keep and sys.kind(sys.ctx, name) == .file) {
        const b = sys.read(sys.ctx, a, name) orelse return .other;
        defer a.free(b);
        return if (std.mem.eql(u8, b, f.data)) .stays else .other;
    }
    for (name, 0..) |c, i| if (i >= name.len - f.name.len and (c == '/' or c == '\\') and sys.kind(sys.ctx, name[0..i]) == .none) {
        _ = sys.change(sys.ctx, .make_folder, name[0..i], "");
    };
    return if (sys.write(sys.ctx, name, f.data)) .done else .failed;
}

const Loaded = struct {
    name: []const u8,
    folder: []const u8,
    data: []const u8,
    scene: scene.Scene,
    object: *bz.world.Object,
    k: f32,
    off: V3,
    length: f32,
    rate: f32,

    fn out(f: *const Loaded, p: V3) V3 {
        return view.along(f.off, p, f.k);
    }
    fn limb(f: *const Loaded, i: usize) ?*bz.world.Limb {
        return if (f.scene.by_engine or i + 1 >= f.object.limbs.items.len) null else &f.object.limbs.items[i + 1];
    }
    fn seen(f: *const Loaded, i: usize) bool {
        return if (f.limb(i)) |l| l.visible else true;
    }
};

const App = struct {
    e: *Engine,
    r: *bz.runtime.Runtime,
    a: std.mem.Allocator,
    ui: ui.Ui,
    pump: Pump = .{},
    picture: ?bz.picture.Picture = null,
    w: i32 = 0,
    h: i32 = 0,
    now: u64 = 0,
    drawn_at: u64 = 0,
    again: u32 = 3,

    // MODEL
    file: ?Loaded = null,
    opened: u32 = 0,
    cam: Camera = .{},
    hub: view.Hub = .{},
    flight: ?struct { from: Camera, to: Camera, since: u64 } = null,
    drag: enum { none, turn, move, time } = .none,
    held: V3 = .{ 0, 0, 0 },
    held_part: ?usize = null,
    from: [2]f32 = .{ 0, 0 },
    was: [2]f32 = .{ 0, 0 },
    moved: bool = false,
    double: bool = false,
    fingers_at: u64 = 0,
    fingers_on: V3 = .{ 0, 0, 0 },
    listened: bool = false,

    moving: bool = false,
    wire: bool = false,
    both: bool = true,
    list: bool = false,
    top: usize = 0,
    part: ?usize = null,
    time: f32 = 0,
    playing: bool = false,

    look: Look = .{},
    look_kept: Look = .{},
    size: look_.Size = .{},
    size_kept: u32 = 0,
    givens: u32 = 0,
    several: bool = false,
    settings: ?look_.Panel = null,
    about: bool = false,
    dialog: ?Dialog = null,
    toast: ui.Text = .{},
    toast_until: u64 = 0,
    toast_bad: bool = false,

    fn begin(p: *App) !void {
        const r = p.r;
        const e = p.e;
        const d: bz.system.Display = if (r.sys.display) |f| f(r.sys.ctx) else .{};
        p.size.system = std.math.clamp(d.scale, 0.75, 6);
        const size = p.recall("Scale");
        defer if (size.len > 0) p.a.free(size);
        p.size.percent = look_.Size.read(size);
        p.size_kept = p.size.percent;
        p.ui.s = p.size.scale();
        r.sys.window(r.sys.ctx, .{ .exact = true });
        p.w, p.h = d.room(1100, 740, p.ui.s);
        try e.setDisplayMode(p.w, p.h, 32);
        try e.syncOn();
        try e.disableEscapekey();
        try e.autocamOff();
        const kept = p.recall("Look");
        defer if (kept.len > 0) p.a.free(kept);
        p.look = Look.read(kept) orelse .{};
        p.look_kept = p.look;
        try e.setNormalizationOn();
        try e.setCameraFov(45);
        p.now = r.millis();
    }

    fn step(p: *App) !void {
        const r = p.r;
        const sys = r.sys;
        const last = p.now;
        p.now = r.millis();
        var busy = p.pump.poll(sys, p.now) or p.pump.waiting();
        if (p.pump.raw.closed) return error.Stopped;
        p.ui.in = p.pump.in;
        // Cocoa and Windows report pixels, X11 reports steps:
        if (!by_title) for (&p.ui.in.pan) |*v| {
            v.* /= p.ui.s;
        };
        if (sys.size) |f| {
            const z = f(sys.ctx);
            if (z[0] >= 64 and z[1] >= 64 and (z[0] != p.w or z[1] != p.h)) {
                p.w, p.h = z;
                p.again = 2;
            }
        }
        if (p.take() or p.resize()) busy = true;
        if (p.dialog == null and !p.about) {
            if (p.pointer()) busy = true;
            if (p.keys()) busy = true;
        } else p.drag = .none;
        if (p.flight) |f| {
            const k = @min(1, @as(f32, @floatFromInt(p.now - f.since)) / 280);
            p.cam = f.from.between(f.to, k * k * (3 - 2 * k));
            if (k == 1) p.flight = null;
            busy = true;
        }
        if (p.file) |*f| if (p.playing and f.length > 0) {
            p.time = @mod(p.time + @as(f32, @floatFromInt(@min(500, p.now - last))) / 1000 * f.rate, f.length);
            busy = true;
        };
        if (p.toast_until > 0 and p.now >= p.toast_until) {
            p.toast_until = 0;
            busy = true;
        }
        if (busy) p.again = 2;
        if (p.again == 0 and p.now - p.drawn_at < 1000) {
            sys.sleep(sys.ctx, 10);
            return;
        }
        p.again -|= 1;
        // On X11 the touchpad code finds the window by its title, so it
        // gets a unique one for a moment:
        var tb: [40]u8 = undefined;
        const title = std.fmt.bufPrint(&tb, "3Dvizor {x}-{x}", .{ p.now, @intFromPtr(p) }) catch unreachable;
        const first = !p.listened;
        if (first and by_title) sys.window(sys.ctx, .{ .title = title });
        try p.draw();
        if (first) {
            p.listened = true;
            p.pump.touchpad = Touchpad.begin(title);
            if (by_title) p.entitle();
        }
        p.drawn_at = p.now;
        const spent = r.millis() - p.now;
        sys.sleep(sys.ctx, @intCast(if (spent < 16) 16 - spent else 1));
    }

    fn entitle(p: *App) void {
        const sys = p.r.sys;
        var b: [300]u8 = undefined;
        const name = if (p.file) |f| std.fmt.bufPrint(&b, "{s} - 3Dvizor", .{f.name}) catch "3Dvizor" else "3Dvizor";
        sys.window(sys.ctx, .{ .title = name });
    }

    fn resize(p: *App) bool {
        for (p.ui.in.keys) |k| if (k.ctrl) switch (k.code) {
            13, 78 => p.size.step(true),
            12, 74 => p.size.step(false),
            11, 82 => p.size.percent = 0,
            else => {},
        };
        if (p.size.percent != p.size_kept) {
            p.size_kept = p.size.percent;
            var b: [16]u8 = undefined;
            p.keep("Scale", p.size.write(&b));
        }
        p.size.room(p.w, p.h);
        const was = p.ui.s;
        p.ui.s = p.size.scale();
        return p.ui.s != was;
    }

    // LAYOUT

    fn wide(p: *const App) f32 {
        return @floatFromInt(p.w);
    }
    fn high(p: *const App) f32 {
        return @floatFromInt(p.h);
    }
    fn animated(p: *const App) bool {
        return if (p.file) |f| f.length > 0 else false;
    }
    fn barHeight(p: *const App) f32 {
        return @round(58 * p.ui.s);
    }
    fn lineHeight(p: *const App) f32 {
        return @round(28 * p.ui.s);
    }
    fn timeRect(p: *const App) Rect {
        const h = if (p.animated()) @round(42 * p.ui.s) else 0;
        return .{ .x = 0, .y = p.high() - p.lineHeight() - h, .w = p.wide(), .h = h };
    }
    fn view3d(p: *const App) Rect {
        const y = p.barHeight();
        const side = if (p.list and p.file != null) @min(@round(270 * p.ui.s), p.wide() / 2) else 0;
        return .{ .x = 0, .y = y, .w = @max(1, p.wide() - side), .h = @max(1, p.timeRect().y - y) };
    }
    fn listRect(p: *const App) Rect {
        const v = p.view3d();
        return .{ .x = v.w, .y = v.y, .w = p.wide() - v.w, .h = v.h };
    }
    fn ballRect(p: *const App) Rect {
        const v = p.view3d();
        const d = 126 * p.ui.s;
        return .{ .x = v.x + v.w - d - 10 * p.ui.s, .y = v.y + 10 * p.ui.s, .w = d, .h = d };
    }

    // VIEW

    fn ray(p: *const App) V3 {
        const v = p.view3d();
        const half = v.h / 2;
        return p.cam.ray((p.ui.in.x - v.x - v.w / 2) / half, (v.y + half - p.ui.in.y) / half);
    }

    const Hit = struct { part: usize, at: V3 };
    fn under(p: *const App) ?Hit {
        const f = &(p.file orelse return null);
        const way = p.ray();
        const place = p.cam.place();
        var from: V3 = undefined;
        var to: V3 = undefined;
        for (0..3) |i| {
            from[i] = (place[i] - f.off[i]) / f.k;
            to[i] = way[i] / f.k;
        }
        var best: f32 = std.math.inf(f32);
        var part: usize = 0;
        for (f.scene.meshes.items, 0..) |*m, i| if (f.seen(i)) {
            const w = if (f.scene.bent) motion.one else m.place(p.time);
            const in = motion.inverse(&w) orelse continue;
            const o = motion.point(from, &in);
            const d = motion.direction(to, &in);
            for (m.faces) |g| {
                const t = view.meets(o, d, .{ m.points[g.v[0]], m.points[g.v[1]], m.points[g.v[2]] }) orelse continue;
                if (t < best) {
                    best = t;
                    part = i;
                }
            }
        };
        return if (std.math.isInf(best)) null else .{ .part = part, .at = view.along(place, way, best) };
    }
    fn aim(p: *const App) V3 {
        if (p.under()) |h| return h.at;
        const way = p.ray();
        return view.along(p.cam.place(), way, p.cam.far / scene.dot(way, p.cam.axes()[2]));
    }

    fn center(p: *const App) V3 {
        const v = p.view3d();
        return p.hub.kept(&p.cam, v.w / v.h) orelse if (p.under()) |h| h.at else p.hub.ahead(&p.cam);
    }

    fn pointer(p: *App) bool {
        const u = &p.ui;
        const in = &u.in;
        const x = in.x - p.was[0];
        const y = in.y - p.was[1];
        p.was = .{ in.x, in.y };
        if (p.file == null) return false;
        const here = p.view3d().has(in.x, in.y) and !p.ballRect().has(in.x, in.y) and !p.overSettings();
        switch (p.drag) {
            .none => if (here) {
                if (in.pressed or in.right or in.middle) {
                    const h = p.under();
                    p.held_part = if (h) |q| q.part else null;
                    const turns = (in.pressed or in.right) and !in.middle and !in.shift and !(in.pressed and p.moving);
                    p.held = if (turns) p.center() else if (h) |q| q.at else p.aim();
                    p.drag = if (turns) .turn else .move;
                    p.from = .{ in.x, in.y };
                    p.moved = false;
                    p.double = in.pressed and in.double;
                    p.flight = null;
                } else if (in.wheel != 0) {
                    p.flight = null;
                    p.cam.zoom(std.math.pow(f32, 0.84, in.wheel), p.aim());
                    return true;
                } else if (in.pan[0] != 0 or in.pan[1] != 0 or in.pinch != 1) {
                    p.fingers();
                    return true;
                }
            },
            .turn, .move => {
                if (@abs(in.x - p.from[0]) + @abs(in.y - p.from[1]) > 4 * u.s) p.moved = true;
                if (p.moved) {
                    if (p.drag == .turn) p.hub.turn(&p.cam, x * 0.4 / u.s, y * 0.4 / u.s, p.held) else p.cam.move(x / p.view3d().h, y / p.view3d().h, p.cam.seen(p.held)[2]);
                }
                if (in.left or in.right or in.middle) return p.moved;
                p.drag = .none;
                if (!p.moved and in.released) {
                    p.choose(p.held_part);
                    if (p.double) p.fit(p.held_part);
                    return true;
                }
            },
            .time => if (!in.left) {
                p.drag = .none;
            },
        }
        return false;
    }

    fn fingers(p: *App) void {
        const in = &p.ui.in;
        const s = p.ui.s;
        p.flight = null;
        if (!in.shift and p.now -% p.fingers_at > 250) p.fingers_on = p.aim();
        p.fingers_at = p.now;
        const x = in.pan[0] * s;
        const y = in.pan[1] * s;
        if (in.ctrl) {
            p.cam.zoom(std.math.pow(f32, 0.84, y / (30 * s)), p.fingers_on);
        } else if (in.shift) {
            p.hub.turn(&p.cam, x * 0.4 / s, y * 0.4 / s, p.center());
        } else p.cam.move(x / p.view3d().h, y / p.view3d().h, p.cam.seen(p.fingers_on)[2]);
        if (in.pinch > 0 and in.pinch != 1) p.cam.zoom(1 / in.pinch, if (in.shift) p.aim() else p.fingers_on);
    }

    fn keys(p: *App) bool {
        const in = &p.ui.in;
        const keys_ = &p.pump.raw.keys;
        const code = struct {
            const o = 24;
            const s = 31;
            const f = 33;
            const w = 17;
            const l = 38;
            const h = 35;
            const b = 48;
            const space = 57;
        };
        // Ctrl may already be released, so use its state at the event:
        for (in.keys) |k| if (k.ctrl) {
            if (k.code == code.o) p.askOpen() else if (k.code == code.s) p.askSave() else continue;
            return true;
        };
        if (in.ctrl) return false;
        if (p.ui.typing() or (p.settings != null and in.key(Key.esc))) return false;
        const f = &(p.file orelse return false);
        if (in.key(code.f)) p.fit(p.part);
        if (in.key(Key.home)) p.fit(null);
        if (in.key(code.w)) p.wire = !p.wire;
        if (in.key(code.b)) p.both = !p.both;
        if (in.key(code.l)) p.list = !p.list;
        if (in.key(code.h)) if (p.part) |i| if (f.limb(i)) |l| {
            l.visible = !l.visible;
        };
        if (in.key(code.space) and f.length > 0) p.playing = !p.playing;
        if (in.key(Key.esc)) p.choose(null);
        const was = p.cam;
        if (keys_[Key.left]) p.hub.turn(&p.cam, 2, 0, p.center());
        if (keys_[Key.right]) p.hub.turn(&p.cam, -2, 0, p.center());
        if (keys_[Key.up]) p.hub.turn(&p.cam, 0, 2, p.center());
        if (keys_[Key.down]) p.hub.turn(&p.cam, 0, -2, p.center());
        if (keys_[13] or keys_[78]) p.cam.zoom(0.97, p.cam.at);
        if (keys_[12] or keys_[74]) p.cam.zoom(1.03, p.cam.at);
        return !std.meta.eql(was, p.cam);
    }

    fn choose(p: *App, i: ?usize) void {
        const f = &(p.file orelse return);
        for ([2]?usize{ p.part, i }, [2]f32{ -1, 1 }) |q, k| if (q) |n| if (f.limb(n)) |l| for (l.parts) |*x| {
            x.emissive = view.along(x.emissive, .{ 0.05, 0.22, 0.45 }, k);
        };
        p.part = i;
        if (i) |n| p.top = std.math.clamp(p.top, (n + 1) -| p.rows(), n);
        p.again = 2;
    }

    fn fit(p: *App, i: ?usize) void {
        const f = &(p.file orelse return);
        var lo: V3 = @splat(std.math.inf(f32));
        var hi: V3 = @splat(-std.math.inf(f32));
        for (f.scene.meshes.items, 0..) |*m, n| if (i == null or i == n) {
            const times: usize = if (i == null and m.keys.len > 1) 13 else 1;
            for (0..times) |j| {
                const time = if (times == 1) p.time else f.length * @as(f32, @floatFromInt(j)) / 12;
                const w = if (f.scene.bent) motion.one else m.place(time);
                for (m.faces) |g| for (g.v) |v| {
                    const q = f.out(motion.point(m.points[v], &w));
                    for (0..3) |k| {
                        lo[k] = @min(lo[k], q[k]);
                        hi[k] = @max(hi[k], q[k]);
                    }
                };
            }
        };
        if (!(hi[0] >= lo[0])) return;
        const size = scene.sub(hi, lo);
        const radius = @max(0.5, @sqrt(scene.dot(size, size)) / 2);
        const v = p.view3d();
        const half = std.math.atan(Camera.tangent * @min(1, v.w / v.h));
        var to = p.cam;
        to.at = view.along(lo, size, 0.5);
        p.hub = .{ .middle = to.at, .reach = radius };
        to.far = std.math.clamp(radius * 0.9 / @sin(half), 0.5, 4000);
        p.fly(to);
    }
    fn fly(p: *App, to: Camera) void {
        p.flight = .{ .from = p.cam, .to = to, .since = p.now };
        p.again = 2;
    }

    // FILES

    fn say(p: *App, bad: bool, comptime f: []const u8, args: anytype) void {
        var s = std.io.fixedBufferStream(&p.toast.b);
        s.writer().print(f, args) catch {};
        p.toast.n = s.getWritten().len;
        p.toast_bad = bad;
        p.toast_until = p.now + 8000;
        p.again = 2;
    }

    // SETTINGS
    const registry = "Software\\3Dvizor";
    fn recall(p: *App, what: []const u8) []const u8 {
        const f = p.r.sys.reg_get_text orelse return "";
        return f(p.r.sys.ctx, p.a, registry, what) orelse "";
    }
    fn keep(p: *App, what: []const u8, v: []const u8) void {
        const f = p.r.sys.reg_set_text orelse return;
        _ = f(p.r.sys.ctx, registry, what, v);
    }
    fn goTo(p: *App, folder: []const u8) bool {
        const sys = &p.r.sys;
        return folder.len > 0 and sys.kind(sys.ctx, folder) == .folder and sys.change(sys.ctx, .set_folder, folder, "");
    }

    // BROWSER: files from the user are in /given/1, /given/2, ...
    fn take(p: *App) bool {
        const sys = &p.r.sys;
        const all = (sys.given orelse return false)(sys.ctx) orelse return false;
        if (all.len == 0) return false;
        var models: usize = 0;
        var first: []const u8 = "";
        for (all) |g| if (convert.Format.ofName(g.name) != null) {
            if (models == 0) first = g.name;
            models += 1;
        };
        if (models == 0 and p.file == null) {
            p.say(true, "There is no 3D model in it: .x, .3ds, .obj, .stl, .glb, or .gltf", .{});
            return true;
        }
        p.givens += 1;
        var b: [40]u8 = undefined;
        const to = std.fmt.bufPrint(&b, "/given/{d}", .{p.givens}) catch unreachable;
        _ = sys.change(sys.ctx, .make_folder, "/given", "");
        _ = sys.change(sys.ctx, .make_folder, to, "");
        // The engine caches textures by path, so use a new folder:
        const last = if (p.file) |f| p.a.dupe(u8, f.folder) catch "" else "";
        const name = if (p.file) |f| p.a.dupe(u8, f.name) catch "" else "";
        if (models == 0) p.copyAll(last, to);
        if (!p.goTo(to)) return true;
        for (all) |g| _ = put(p.a, sys, "", .{ .name = g.name, .data = g.data });
        p.several = if (models == 0) p.several else models > 1;
        if (p.dialog != null) p.close();
        if (models > 1) {
            const f = scene.baseName(first);
            if (first.len > f.len) _ = p.goTo(first[0 .. first.len - f.len - 1]);
            p.dialog = .init(p.a, sys, &p.ui, null, .x);
            p.dialog.?.several = true;
        } else {
            p.open(if (models == 1) first else name);
            p.lacking();
        }
        return true;
    }
    fn copyAll(p: *App, from: []const u8, to: []const u8) void {
        const sys = &p.r.sys;
        if (!p.goTo(from)) return;
        var arena = std.heap.ArenaAllocator.init(p.a);
        defer arena.deinit();
        const a = arena.allocator();
        for (sys.list(sys.ctx, a)) |e| {
            if (std.mem.eql(u8, e.name, ".") or std.mem.eql(u8, e.name, "..")) continue;
            const x = join(a, from, e.name) catch return;
            const y = join(a, to, e.name) catch return;
            if (e.folder) {
                _ = sys.change(sys.ctx, .make_folder, y, "");
                p.copyAll(x, y);
            } else if (sys.read(sys.ctx, a, x)) |d| {
                _ = sys.write(sys.ctx, y, d);
            }
        }
    }
    fn lacking(p: *App) void {
        const f = &(p.file orelse return);
        if (p.r.sys.choose == null) return;
        var o: std.ArrayListUnmanaged(u8) = .empty;
        defer o.deinit(p.a);
        var n: usize = 0;
        for (f.scene.materials.items, 0..) |m, i| {
            const t = scene.baseName(m.texture);
            if (t.len == 0 or f.scene.image(t) != null) continue;
            const seen = for (f.scene.materials.items[0..i]) |x| {
                if (std.mem.eql(u8, scene.baseName(x.texture), t)) break true;
            } else false;
            if (seen) continue;
            const there = for ([2][]const u8{ m.texture, t }) |x| {
                const at = join(p.a, f.folder, x) catch return;
                defer p.a.free(at);
                if (p.r.readAny(p.a, at)) |d| {
                    p.a.free(d);
                    break true;
                }
            } else false;
            if (there) continue;
            n += 1;
            if (n > 4) continue;
            if (n > 1) o.appendSlice(p.a, ", ") catch return;
            o.appendSlice(p.a, if (std.unicode.utf8ValidateSlice(t)) t else "?") catch return;
        }
        if (n == 0) return;
        p.say(true, "Its textures aren't here: {s}{s}. Open them too, or drop them here", .{ o.items, if (n > 4) ", ..." else "" });
    }
    fn giveSaved(p: *App, name: []const u8) void {
        const sys = &p.r.sys;
        const f = sys.give orelse return;
        var arena = std.heap.ArenaAllocator.init(p.a);
        defer arena.deinit();
        const a = arena.allocator();
        var b: [512]u8 = undefined;
        const here = a.dupe(u8, sys.folder(sys.ctx, &b)) catch return;
        var all: std.ArrayListUnmanaged(bz.system.Given) = .empty;
        p.gather(a, here, "", &all);
        f(sys.ctx, stemOf(name), all.items);
        _ = p.goTo(here);
        for (all.items) |g| _ = sys.change(sys.ctx, .delete, g.name, "");
    }
    fn gather(p: *App, a: std.mem.Allocator, folder: []const u8, into: []const u8, all: *std.ArrayListUnmanaged(bz.system.Given)) void {
        const sys = &p.r.sys;
        if (!p.goTo(folder)) return;
        for (sys.list(sys.ctx, a)) |e| {
            if (std.mem.eql(u8, e.name, ".") or std.mem.eql(u8, e.name, "..")) continue;
            const x = join(a, folder, e.name) catch return;
            const name = std.mem.concat(a, u8, &.{ into, e.name }) catch return;
            if (e.folder) p.gather(a, x, std.mem.concat(a, u8, &.{ name, "/" }) catch return, all) else all.append(a, .{ .name = name, .data = sys.read(sys.ctx, a, x) orelse continue }) catch return;
        }
    }

    fn askOpen(p: *App) void {
        if (p.r.sys.choose) |f| if (!p.several) {
            p.ui.in.pressed = false;
            return f(p.r.sys.ctx);
        };
        if (p.file) |f| _ = p.goTo(f.folder);
        p.dialog = .init(p.a, &p.r.sys, &p.ui, null, .x);
        p.dialog.?.several = p.several;
        p.ui.in.pressed = false;
        p.ui.in.keys = &.{};
        p.again = 2;
    }
    fn askSave(p: *App) void {
        const q = &(p.file orelse return);
        const last = p.recall("SaveFolder");
        defer if (last.len > 0) p.a.free(last);
        if (p.r.sys.give != null) {
            _ = p.r.sys.change(p.r.sys.ctx, .make_folder, "/given", "");
            _ = p.r.sys.change(p.r.sys.ctx, .make_folder, "/given/saved", "");
            _ = p.goTo("/given/saved");
        } else if (!p.goTo(last)) _ = p.goTo(q.folder);
        const to: convert.Format = if (convert.Format.ofData(q.data) == .x) .threeds else .x;
        const dot = std.mem.lastIndexOfScalar(u8, q.name, '.') orelse q.name.len;
        var t: ui.Text = .{};
        t.set(q.name[0..dot]);
        _ = t.insert(t.n, to.extension());
        p.dialog = .init(p.a, &p.r.sys, &p.ui, t.get(), to);
        p.ui.in.pressed = false;
        p.ui.in.keys = &.{};
        p.again = 2;
    }

    fn open(p: *App, path: []const u8) void {
        const sys = &p.r.sys;
        const name = p.a.dupe(u8, scene.baseName(path)) catch return;
        const folder = path[0 .. path.len - name.len];
        if (folder.len > 0) {
            const cut = if (folder.len == 1 or folder[folder.len - 1] == ':' or folder[folder.len - 2] == ':') folder else folder[0 .. folder.len - 1];
            if (!sys.change(sys.ctx, .set_folder, cut, "")) {
                p.a.free(name);
                return p.say(true, "Can't open {s}: there is no such folder", .{path});
            }
        }
        p.load(name) catch |x| {
            const why = switch (x) {
                error.Unreadable => "it can't be read",
                error.Unknown, error.Broken, error.Missing, error.Packed, error.NoMesh, error.OutOfMemory => |q| convert.why(q),
                else => "the engine can't show it",
            };
            p.a.free(name);
            return p.say(true, "Can't open {s}: {s}", .{ scene.baseName(path), why });
        };
        if (p.r.sys.choose == null) p.keep("Folder", p.file.?.folder);
    }

    fn load(p: *App, name: []const u8) !void {
        const r = p.r;
        const w = &r.world;
        const data = r.sys.read(r.sys.ctx, p.a, name) orelse return error.Unreadable;
        errdefer p.a.free(data);
        var fb: [4096]u8 = undefined;
        const folder = try p.a.dupe(u8, r.sys.folder(r.sys.ctx, &fb));
        errdefer p.a.free(folder);
        const place = try join(p.a, folder, name);
        defer p.a.free(place);
        var here: Beside = .{ .sys = &r.sys, .folder = folder, .name = name };
        var s = try convert.readWith(p.a, data, here.disk());
        errdefer s.deinit();
        const m = if (s.by_engine) try w.loadModel(r, name) else try show.build(p.a, &s);
        // The engine caches textures by path, so embedded ones get a
        // folder of their own:
        show.images = s.images.items;
        defer show.images = &.{};
        var ib: [40]u8 = undefined;
        p.opened += 1;
        const inside = std.fmt.bufPrint(&ib, "{s}{d}/", .{ show.inside, p.opened }) catch unreachable;
        const o = w.fromModel(r, if (s.images.items.len > 0) inside else place, m) catch |x| {
            m.arena.deinit();
            p.a.destroy(m);
            return x;
        };
        try w.put(1, o);
        if (p.file) |*old| {
            if (old.object.model) |q| {
                q.arena.deinit();
                p.a.destroy(q);
            }
            old.object.limbs.deinit(p.a);
            p.a.destroy(old.object);
            old.scene.deinit();
            p.a.free(old.data);
            p.a.free(old.name);
            p.a.free(old.folder);
        }
        const b = s.bounds();
        const size = scene.sub(b.hi, b.lo);
        const long = @sqrt(scene.dot(size, size));
        const k: f32 = if (long > 0 and std.math.isFinite(long)) 200 / long else 1;
        var off: V3 = .{ 0, 0, 0 };
        if (std.math.isFinite(long)) for (&off, b.lo, b.hi) |*v, lo, hi| {
            v.* = -(lo + hi) / 2 * k;
        };
        o.scale = @splat(k);
        o.pose.p = off;
        const length = o.length();
        p.file = .{ .name = name, .folder = folder, .data = data, .scene = s, .object = o, .k = k, .off = off, .length = length, .rate = if (s.length() > 0) s.rate else if (length > 1000) 4800 else 30 };
        p.part = null;
        p.top = 0;
        p.time = 0;
        p.playing = length > 0;
        p.toast_until = 0;
        p.drag = .none;
        p.cam = .{};
        p.fit(null);
        p.cam = p.flight.?.to;
        p.flight = null;
        p.again = 3;
        p.entitle();
    }

    fn join(a: std.mem.Allocator, folder: []const u8, name: []const u8) ![]u8 {
        const mark: []const u8 = if (std.mem.indexOfScalar(u8, folder, '\\') != null) "\\" else "/";
        const ends = folder.len == 0 or std.mem.endsWith(u8, folder, mark);
        return std.mem.concat(a, u8, &.{ folder, if (ends) "" else mark, name });
    }

    fn save(p: *App, d: *const Dialog, name: []const u8) void {
        const sys = &p.r.sys;
        const q = &(p.file orelse return);
        const to = Dialog.formats[d.format];
        var arena = std.heap.ArenaAllocator.init(p.a);
        defer arena.deinit();
        var here: Beside = .{ .sys = sys, .folder = q.folder };
        const base = scene.baseName(name);
        const to_folder = name[0 .. name.len - base.len];
        const saved = convert.save(arena.allocator(), &q.scene, q.data, to, base[0 .. base.len - to.extension().len], here.disk()) catch return p.say(true, "Not saved: out of memory", .{});
        if (!sys.write(sys.ctx, name, saved.files[0].data)) return p.say(true, "Not saved: {s} can't be written", .{name});
        var fb: [4096]u8 = undefined;
        const folder = sys.folder(sys.ctx, &fb);
        const beside = std.mem.eql(u8, folder, q.folder);
        if (sys.give == null) p.keep("SaveFolder", if (beside) "" else folder);
        var copied: [3]usize = .{ 0, saved.missing, 0 };
        for (saved.files[1..]) |f| {
            if (f.texture and !d.textures) continue;
            switch (put(p.a, sys, to_folder, f)) {
                .done => copied[0] += @intFromBool(f.texture),
                .stays => {},
                .other => if (f.texture) {
                    copied[2] += 1;
                } else return p.say(true, "Saved {s}, but there is another {s} already, which stays: it won't work with that", .{ base, f.name }),
                .failed => return p.say(true, "Saved {s}, but {s}, which goes with it, can't be written", .{ base, f.name }),
            }
        }
        if (d.textures and saved.textures) {
            const n = p.textures(q, to_folder, beside and base.len == name.len);
            for (&copied, n) |*o, v| o.* += v;
        }
        var b: [400]u8 = undefined;
        const lost = if (convert.Format.ofData(q.data) == to) "" else convert.lost(&q.scene, to, &b);
        var tb: [200]u8 = undefined;
        var tw = std.io.fixedBufferStream(&tb);
        if (copied[0] > 0) tw.writer().print(" and {d} texture{s}", .{ copied[0], many(copied[0]) }) catch {};
        if (copied[1] > 0) tw.writer().print(".  {d} texture{s} not found", .{ copied[1], many(copied[1]) }) catch {};
        if (copied[2] > 0) tw.writer().print(".  {d} other texture{s} of the same name there, not replaced", .{ copied[2], many(copied[2]) }) catch {};
        const with = tw.getWritten();
        p.giveSaved(base);
        p.say(false, "Saved {s}{s}{s}{s}", .{ base, with, if (lost.len > 0) ".  " else "", lost });
    }
    fn textures(p: *App, q: *const Loaded, folder: []const u8, same: bool) [3]usize {
        const sys = &p.r.sys;
        var n: [3]usize = .{ 0, 0, 0 }; // written, missing, others
        for (q.scene.materials.items, 0..) |m, i| {
            const t = scene.baseName(m.texture);
            if (t.len == 0) continue;
            const seen = for (q.scene.materials.items[0..i]) |x| {
                if (std.mem.eql(u8, scene.baseName(x.texture), t)) break true;
            } else false;
            if (seen) continue;
            if (q.scene.image(t)) |data| {
                count(&n, put(p.a, sys, folder, .{ .name = t, .data = data, .keep = true }));
                continue;
            }
            if (same) continue;
            const from = join(p.a, q.folder, t) catch continue;
            defer p.a.free(from);
            var b: [2048]u8 = undefined;
            var name: []const u8 = t;
            if (!std.unicode.utf8ValidateSlice(t)) for (0..3) |k| if (show.modern(&b, from, k)) |x| if (sys.kind(sys.ctx, x) == .file) {
                name = scene.baseName(x);
                break;
            };
            const data = p.r.readAny(p.a, from) orelse {
                n[1] += 1;
                continue;
            };
            defer p.a.free(data);
            count(&n, put(p.a, sys, folder, .{ .name = name, .data = data, .keep = true }));
        }
        return n;
    }
    fn count(n: *[3]usize, how: Put) void {
        switch (how) {
            .done => n[0] += 1,
            .stays => {},
            .other => n[2] += 1,
            .failed => n[1] += 1,
        }
    }

    // DRAWING

    fn draw(p: *App) !void {
        const r = p.r;
        const u = &p.ui;
        if (p.picture == null or p.picture.?.w != p.w or p.picture.?.h != p.h) {
            if (p.picture) |*q| q.deinit(p.a);
            p.picture = null;
            p.picture = try .init(p.a, p.w, p.h);
        }
        const pic = &p.picture.?;
        u.c.px = pic.px;
        u.c.w = p.w;
        u.c.h = p.h;
        u.blocked = p.dialog != null or p.about or p.overSettings();
        u.begin();
        const v = p.view3d();
        if (p.file) |*f| {
            const o = f.object;
            o.solid = !p.wire;
            o.light = !p.wire;
            o.cull = !p.both;
            o.frame = p.time;
            r.world.view = .{ .x0 = @intFromFloat(v.x), .y0 = @intFromFloat(v.y), .x1 = @intFromFloat(v.x + v.w), .y1 = @intFromFloat(v.y + v.h) };
            try p.placeCamera();
            p.setLight();
            r.world.draw(r, pic, true);
            p.ball();
            p.hint("Drag: turn    Middle drag: move    Wheel: zoom at the pointer    Double-click a part: go to it");
        } else {
            u.c.fill(v, p.look.background);
            const s = u.s;
            const y = v.y + v.h / 2;
            u.c.centered(.{ .x = 0, .y = y - 70 * s, .w = p.wide(), .h = 30 * s }, 22 * s, "Open a 3D model", p.ink(1));
            if (u.button(.{ .x = p.wide() / 2 - 65 * s, .y = y - 22 * s, .w = 130 * s, .h = 38 * s }, "Open...", .main)) p.askOpen();
            u.c.centered(.{ .x = 0, .y = y + 32 * s, .w = p.wide(), .h = 24 * s }, 14 * s, ".x   .3ds   .obj   .stl   .glb   .gltf", p.ink(0.6));
            if (p.r.sys.choose != null) {
                u.c.centered(.{ .x = 0, .y = y + 62 * s, .w = p.wide(), .h = 24 * s }, 14 * s, "Choose its textures together with it, or drop them all here, or a folder", p.ink(0.6));
                u.c.centered(.{ .x = 0, .y = y + 84 * s, .w = p.wide(), .h = 24 * s }, 14 * s, "Nothing is sent anywhere: your files stay on your computer", p.ink(0.6));
            }
        }
        if (p.list and p.file != null) p.parts();
        if (p.animated()) p.timeline();
        p.status();
        p.toolbar();
        p.message();
        if (p.settings != null) {
            u.blocked = p.dialog != null or p.about;
            p.drawSettings();
        }
        if (p.dialog != null or p.about) for (pic.px) |*c| {
            c.* = ui.mix(c.*, 0x0C0E11, 0.45);
        };
        u.blocked = false;
        if (p.about) p.drawAbout();
        if (p.dialog) |*d| {
            switch (d.frame(u)) {
                .no => {},
                .cancel => p.close(),
                .others => {
                    p.r.sys.choose.?(p.r.sys.ctx);
                    p.close();
                },
                .file => |name| {
                    if (d.save) p.save(d, name) else {
                        p.open(name);
                        p.lacking();
                    }
                    p.close();
                },
            }
        }
        r.sys.present(r.sys.ctx, pic.px, p.w, p.h);
    }
    fn close(p: *App) void {
        p.dialog.?.deinit();
        p.dialog = null;
        p.ui.focus = 0;
        p.again = 2;
    }

    fn placeCamera(p: *App) !void {
        const x = p.cam.axes();
        const c = &p.r.world.camera;
        c.p = p.cam.place();
        c.set(.{ x[0] ++ .{0}, x[1] ++ .{0}, x[2] ++ .{0}, .{ 0, 0, 0, 1 } });
        try p.e.setCameraRange(@max(0.05, p.cam.far / 200), p.cam.far + 2000);
    }
    fn setLight(p: *App) void {
        const w = &p.r.world;
        const k = &p.look;
        w.back_color = k.background;
        // The engine takes the ambient share off the lights; add it back:
        w.ambient = @min(0.99, k.ambient_strength);
        w.ambient_color = k.ambient;
        const lamp = &w.lamps[0].?;
        lamp.color = look_.parts(k.light);
        for (&lamp.color) |*c| c.* *= k.light_strength / (1 - w.ambient);
        const x = p.cam.axes();
        const way: V3 = switch (k.from) {
            .shoulder => view.along(view.along(x[2], x[0], 0.4), x[1], -0.6),
            .camera => x[2],
            .top => .{ 0, -1, 0 },
            .front => .{ 0, -0.3, 1 },
        };
        lamp.pose.p = .{ 0, 0, 0 };
        lamp.pose.pointAt(way[0], way[1], way[2]);
    }

    fn ink(p: *const App, k: f32) u32 {
        const b = p.look.background;
        return ui.mix(b, if (look_.bright(b)) 0x101418 else 0xF0F2F5, k);
    }

    // SETTINGS AND ABOUT

    fn settingsRect(p: *const App) Rect {
        return look_.Panel.rect(p.ui.s, p.barHeight(), p.wide(), p.high());
    }
    fn overSettings(p: *const App) bool {
        return if (p.settings) |q| q.held != 0 or p.settingsRect().has(p.ui.in.x, p.ui.in.y) else false;
    }
    fn drawSettings(p: *App) void {
        const u = &p.ui;
        const q = &(p.settings orelse return);
        const was = p.look;
        if (q.frame(u, p.settingsRect(), &p.look, &p.size)) {
            p.settings = null;
            u.focus = 0;
            p.again = 2;
        }
        if (!std.meta.eql(was, p.look)) p.again = 2;
        if (!u.in.left and !std.meta.eql(p.look, p.look_kept)) {
            var b: [100]u8 = undefined;
            p.keep("Look", p.look.write(&b));
            p.look_kept = p.look;
        }
    }
    fn drawAbout(p: *App) void {
        const u = &p.ui;
        const s = u.s;
        const w = @min(360 * s, p.wide() - 20 * s);
        const h = 236 * s;
        const r: Rect = .{ .x = @round((p.wide() - w) / 2), .y = @round((p.high() - h) / 2), .w = w, .h = h };
        u.c.round(r.inset(-1), 9 * s, theme.line, 1);
        u.c.round(r, 8 * s, theme.panel, 1);
        ui.icon(&u.c, .file, r.x + (w - 44 * s) / 2, r.y + 18 * s, 44 * s, theme.accent);
        const line = struct {
            fn at(q: Rect, y: f32, high_: f32) Rect {
                return .{ .x = q.x, .y = q.y + y, .w = q.w, .h = high_ };
            }
        }.at;
        u.c.centered(line(r, 68 * s, 30 * s), 24 * s, "3Dvizor", theme.text);
        u.c.centered(line(r, 100 * s, 22 * s), 15 * s, "Version " ++ version, theme.text);
        u.c.centered(line(r, 128 * s, 20 * s), 14 * s, "Views and converts 3D models", theme.dim);
        u.c.centered(line(r, 148 * s, 20 * s), 14 * s, "Made with the Basicz engine", theme.dim);
        if (u.button(.{ .x = r.x + (w - 110 * s) / 2, .y = r.y + h - 50 * s, .w = 110 * s, .h = 34 * s }, "OK", .main) or u.in.key(Key.esc) or u.in.key(Key.enter)) {
            p.about = false;
            p.again = 2;
        }
    }

    fn toolbar(p: *App) void {
        const u = &p.ui;
        const s = u.s;
        u.c.fill(.{ .x = 0, .y = 0, .w = p.wide(), .h = p.barHeight() }, theme.bar);
        const w = @min(64 * s, (p.wide() - 40 * s) / 10);
        const Tool = struct { ui.Icon, []const u8, bool, bool };
        const there = p.file != null;
        var x = 6 * s;
        for ([_]Tool{
            .{ .open, "Open", false, true },
            .{ .save, "Save as", false, there },
            .{ .turn, "Turn", there and !p.moving, there },
            .{ .move, "Move", there and p.moving, there },
            .{ .fit, "Fit", false, there },
            .{ .wire, "Wires", there and p.wire, there },
            .{ .sides, "Both sides", there and p.both, there },
            .{ .parts, "Parts", there and p.list, there },
            .{ .settings, "Settings", p.settings != null, true },
            .{ .about, "About", false, true },
        }, 0..) |t, i| {
            if (i == 2 or i == 5) {
                u.c.line(x + 4 * s, 10 * s, x + 4 * s, p.barHeight() - 10 * s, 0.6 * s, theme.line, 1);
                x += 8 * s;
            }
            if (i == 8) x = @max(x, p.wide() - 2 * w - 6 * s);
            if (u.tool(.{ .x = x, .y = 3 * s, .w = w - 2 * s, .h = 52 * s }, t[0], t[1], t[2], t[3])) {
                switch (t[0]) {
                    .open => p.askOpen(),
                    .save => p.askSave(),
                    .turn => p.moving = false,
                    .move => p.moving = true,
                    .fit => p.fit(null),
                    .wire => p.wire = !p.wire,
                    .sides => p.both = !p.both,
                    .parts => p.list = !p.list,
                    .settings => p.settings = if (p.settings == null) .init(&p.look) else null,
                    .about => {
                        p.about = true;
                        u.in.pressed = false;
                        u.focus = 0;
                    },
                    else => {},
                }
                p.again = 2;
            }
            x += w;
        }
    }

    // AXES
    fn ball(p: *App) void {
        const u = &p.ui;
        const s = u.s;
        const r = p.ballRect();
        const cx = r.x + r.w / 2;
        const cy = r.y + r.h / 2;
        if (u.over(r)) u.c.round(r, r.w / 2, 0xFFFFFF, 0.12);
        const Way = struct { d: V3, name: []const u8 = "", color: u32 = 0x8A939E, near: f32 = 0 };
        var ways: [18]Way = undefined;
        for ([_]Way{
            .{ .d = .{ 1, 0, 0 }, .name = "X", .color = 0xD9483F },
            .{ .d = .{ -1, 0, 0 }, .color = 0xD9483F },
            .{ .d = .{ 0, 1, 0 }, .name = "Y", .color = 0x3E9F52 },
            .{ .d = .{ 0, -1, 0 }, .color = 0x3E9F52 },
            .{ .d = .{ 0, 0, 1 }, .name = "Z", .color = 0x3A78D0 },
            .{ .d = .{ 0, 0, -1 }, .color = 0x3A78D0 },
        }, ways[0..6]) |w, *to| to.* = w;
        const half = @sqrt(0.5);
        for (0..12) |i| {
            var d: [3]f32 = .{ 0, 0, 0 };
            d[i / 4] = if (i & 1 == 0) half else -half;
            d[(i / 4 + 1) % 3] = if (i & 2 == 0) half else -half;
            ways[6 + i] = .{ .d = d };
        }
        const x = p.cam.axes();
        for (&ways) |*w| w.near = -scene.dot(w.d, x[2]);
        std.sort.block(Way, &ways, {}, struct {
            fn less(_: void, a: Way, b: Way) bool {
                return a.near < b.near;
            }
        }.less);
        var hit: ?usize = null;
        var spots: [18][3]f32 = undefined;
        for (ways, &spots) |w, *q| {
            const small = w.color == 0x8A939E;
            const far = (if (small) @as(f32, 43.4) else 46) * s;
            q.* = .{ cx + scene.dot(w.d, x[0]) * far, cy - scene.dot(w.d, x[1]) * far, if (w.name.len > 0) 10 * s else if (small) 4.4 * s else 7 * s };
        }
        for (ways, &spots) |w, *q| {
            if (w.color != 0x8A939E) continue;
            for (0..8) |_| for (ways, spots) |v, b| {
                if (v.color == 0x8A939E) continue;
                const x_ = q[0] - b[0];
                const y_ = q[1] - b[1];
                const far = std.math.hypot(x_, y_);
                const least = q[2] + b[2] + 2.5 * s;
                if (far < 0.001 or far >= least) continue;
                q[0] = b[0] + x_ * least / far;
                q[1] = b[1] + y_ * least / far;
            };
        }
        for (spots, 0..) |q, i| if (!u.blocked and std.math.hypot(q[0] - u.in.x, q[1] - u.in.y) < q[2] + 2 * s) {
            hit = i;
        };
        for (ways, spots, 0..) |w, q, i| {
            const px, const py, const size = q;
            const named = w.name.len > 0;
            if (named) u.c.line(cx, cy, px, py, 1.2 * s, w.color, 1);
            if (hit == i) u.c.dot(px, py, size + 1.8 * s, theme.accent);
            if (w.color == 0x8A939E) {
                u.c.dot(px, py, size, if (w.near < -0.01) 0x5F6670 else w.color);
                continue;
            }
            u.c.dot(px, py, size, w.color);
            if (!named) u.c.dot(px, py, size - 1.6 * s, p.look.background);
            u.c.centered(.{ .x = px - size, .y = py - size, .w = 2 * size, .h = 2 * size }, 13 * s, w.name, 0xFFFFFF);
        }
        if (hit) |i| if (u.in.pressed) p.fly(p.cam.from(ways[i].d));
    }

    fn rowHeight(p: *const App) f32 {
        return @round(28 * p.ui.s);
    }
    fn rows(p: *const App) usize {
        return @intFromFloat(@max(1, @floor((p.listRect().h - 88 * p.ui.s) / p.rowHeight())));
    }

    fn parts(p: *App) void {
        const u = &p.ui;
        const s = u.s;
        const f = &p.file.?;
        const r = p.listRect();
        const all = f.scene.meshes.items;
        u.c.fill(r, theme.panel);
        u.c.line(r.x, r.y, r.x, r.y + r.h, 0.6 * s, theme.line, 1);
        u.c.bold(r.x + 14 * s, r.y + 12 * s, 16 * s, "Parts", theme.text);
        const fits = p.rows();
        const row = p.rowHeight();
        if (u.over(r)) p.top = u.scrolled(p.top, row);
        p.top = @min(p.top, all.len -| fits);
        var hidden: usize = 0;
        for (0..all.len) |i| hidden += @intFromBool(!f.seen(i));
        for (all[p.top..@min(all.len, p.top + fits)], p.top..) |*m, i| {
            const q: Rect = .{ .x = r.x + 6 * s, .y = r.y + 40 * s + row * @as(f32, @floatFromInt(i - p.top)), .w = r.w - 18 * s, .h = row };
            const eye: Rect = .{ .x = q.x, .y = q.y, .w = 30 * s, .h = row };
            if (p.part == i) u.c.round(q, 4 * s, theme.accent, 0.5) else if (u.over(q)) u.c.round(q, 4 * s, theme.raised, 1);
            const on = f.seen(i);
            if (f.limb(i) != null) ui.icon(&u.c, if (on) .eye else .hidden, eye.x + 6 * s, eye.y + 5 * s, 18 * s, if (on) theme.text else theme.dim);
            var b: [24]u8 = undefined;
            const n = std.fmt.bufPrint(&b, "{d}", .{m.faces.len}) catch "";
            const nw = u.c.width(13 * s, n);
            var name = m.name;
            while (name.len > 0 and u.c.width(15 * s, name) > q.w - nw - 50 * s) {
                name.len -= 1;
                while (name.len > 0 and name[name.len - 1] & 0xC0 == 0x80) name.len -= 1;
            }
            u.c.textIn(.{ .x = q.x + 32 * s, .y = q.y, .w = q.w, .h = q.h }, 15 * s, if (name.len > 0) name else "(no name)", if (on) theme.text else theme.dim);
            u.c.textIn(.{ .x = q.x + q.w - nw - 6 * s, .y = q.y, .w = nw + 6 * s, .h = q.h }, 13 * s, n, theme.dim);
            if (f.limb(i)) |l| if (u.clicked(eye)) {
                l.visible = !on;
                p.again = 2;
                continue;
            };
            if (u.clicked(q)) {
                p.choose(i);
                if (u.in.double) p.fit(i);
            }
        }
        if (all.len > fits) {
            const h = row * @as(f32, @floatFromInt(fits));
            const k = h / @as(f32, @floatFromInt(all.len));
            u.c.round(.{ .x = r.x + r.w - 8 * s, .y = r.y + 40 * s + k * @as(f32, @floatFromInt(p.top)), .w = 4 * s, .h = k * @as(f32, @floatFromInt(fits)) }, 2 * s, theme.dim, 0.6);
        }
        const y = r.y + r.h - 40 * s;
        const w = if (hidden > 0) (r.w - 30 * s) / 2 else r.w - 20 * s;
        if (u.button(.{ .x = r.x + 10 * s, .y = y, .w = w, .h = 30 * s }, "Go to it", if (p.part != null) .plain else .off)) p.fit(p.part);
        var hb: [32]u8 = undefined;
        const again = std.fmt.bufPrint(&hb, "Show {d} hidden", .{hidden}) catch "Show hidden";
        if (hidden > 0 and u.button(.{ .x = r.x + 20 * s + w, .y = y, .w = w, .h = 30 * s }, again, .plain)) {
            for (0..all.len) |i| if (f.limb(i)) |l| {
                l.visible = true;
            };
            p.again = 2;
        }
    }

    fn timeline(p: *App) void {
        const u = &p.ui;
        const s = u.s;
        const f = &p.file.?;
        const r = p.timeRect();
        u.c.fill(r, theme.panel);
        u.c.line(r.x, r.y, r.x + r.w, r.y, 0.6 * s, theme.line, 1);
        const b: Rect = .{ .x = r.x + 8 * s, .y = r.y + 5 * s, .w = 34 * s, .h = 32 * s };
        if (u.over(b)) u.c.round(b, 5 * s, theme.raised, 1);
        ui.icon(&u.c, if (p.playing) .pause else .play, b.x + 6 * s, b.y + 5 * s, 22 * s, theme.text);
        if (u.clicked(b)) {
            p.playing = !p.playing;
            p.again = 2;
        }
        var t: [80]u8 = undefined;
        const k = 30 / f.rate;
        const label = std.fmt.bufPrint(&t, "Frame {d:.0} of {d:.0}   {d:.2} s", .{ @floor(p.time * k), f.length * k, p.time / f.rate }) catch "";
        const lw = 190 * s;
        const line: Rect = .{ .x = b.x + b.w + 14 * s, .y = r.y, .w = @max(10, r.w - b.w - lw - 40 * s), .h = r.h };
        if (u.clicked(line)) {
            p.drag = .time;
            p.playing = false;
        }
        if (p.drag == .time) {
            const at = std.math.clamp((u.in.x - line.x) / line.w, 0, 1) * f.length;
            p.time = @min(f.length, @round(at * k) / k);
            p.again = 2;
        }
        const y = r.y + r.h / 2;
        const x = line.x + line.w * std.math.clamp(p.time / f.length, 0, 1);
        u.c.line(line.x, y, line.x + line.w, y, 2 * s, theme.field, 1);
        u.c.line(line.x, y, x, y, 2 * s, theme.accent, 1);
        u.c.dot(x, y, 7 * s, theme.text);
        u.c.textIn(.{ .x = line.x + line.w + 16 * s, .y = r.y, .w = lw, .h = r.h }, 14 * s, label, theme.dim);
    }

    fn status(p: *App) void {
        const u = &p.ui;
        const s = u.s;
        const h = p.lineHeight();
        const r: Rect = .{ .x = 0, .y = p.high() - h, .w = p.wide(), .h = h };
        u.c.fill(r, theme.bar);
        const f = &(p.file orelse return);
        var b: [400]u8 = undefined;
        const c = f.scene.bounds();
        const size = std.fmt.bufPrint(&b, "Size {d:.2} x {d:.2} x {d:.2}", .{ c.hi[0] - c.lo[0], c.hi[1] - c.lo[1], c.hi[2] - c.lo[2] }) catch "";
        const right = r.w - 12 * s - u.c.width(14 * s, size);
        u.c.textIn(.{ .x = 12 * s, .y = r.y, .w = right, .h = h }, 14 * s, f.name, theme.text);
        const x = 12 * s + u.c.width(14 * s, f.name) + 18 * s;
        var b2: [700]u8 = undefined;
        const g = &f.scene;
        const about = if (p.part) |i| std.fmt.bufPrint(&b2, "{s}: {d} triangle{s}", .{ g.meshes.items[i].name, g.meshes.items[i].faces.len, many(g.meshes.items[i].faces.len) }) catch "" else blk: {
            const n = [3]usize{ g.meshes.items.len, g.triangles(), g.materials.items.len };
            break :blk std.fmt.bufPrint(&b2, "{d} part{s}   {d} triangle{s}   {d} material{s}", .{ n[0], many(n[0]), n[1], many(n[1]), n[2], many(n[2]) }) catch "";
        };
        u.c.textIn(.{ .x = x, .y = r.y, .w = right, .h = h }, 14 * s, about, theme.dim);
        if (x + u.c.width(14 * s, about) + 18 * s < right) u.c.textIn(.{ .x = right, .y = r.y, .w = r.w, .h = h }, 14 * s, size, theme.dim);
    }
    fn many(n: usize) []const u8 {
        return if (n == 1) "" else "s";
    }

    fn hint(p: *App, t: []const u8) void {
        const u = &p.ui;
        const s = u.s;
        const v = p.view3d();
        if (p.settings == null and u.c.width(13 * s, t) + 28 * s < v.w) u.c.text(v.x + 14 * s, v.y + v.h - 24 * s, 13 * s, t, p.ink(0.6));
    }
    fn message(p: *App) void {
        if (p.toast_until == 0) return;
        const u = &p.ui;
        const s = u.s;
        const t = p.toast.get();
        const w = @min(p.wide() - 10 * s, u.c.width(15 * s, t) + 32 * s);
        const r: Rect = .{ .x = (p.wide() - w) / 2, .y = p.timeRect().y - 72 * s, .w = w, .h = 36 * s };
        u.c.round(r, 8 * s, if (p.toast_bad) 0x8A3A35 else theme.bar, 0.96);
        u.c.centered(r, 15 * s, t, theme.text);
    }
};
