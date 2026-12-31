// Round trips of every model in 3DVIZOR_MODELS=folder;
// 3DVIZOR_OUT=folder keeps the results
const std = @import("std");
const convert = @import("convert.zig");
const scene = @import("scene.zig");
const compare = @import("compare.zig");
const a = std.heap.smp_allocator;

test "models in a folder" {
    const folder = std.process.getEnvVarOwned(a, "3DVIZOR_MODELS") catch return;
    defer a.free(folder);
    const out: ?[]u8 = std.process.getEnvVarOwned(a, "3DVIZOR_OUT") catch null;
    defer if (out) |o| a.free(o);
    var d = try std.fs.cwd().openDir(folder, .{ .iterate = true });
    defer d.close();
    var it = try d.walk(a);
    defer it.deinit();
    while (try it.next()) |e| {
        const from = convert.Format.ofName(e.basename) orelse continue;
        const b = try e.dir.readFileAlloc(a, e.basename, 1 << 30);
        defer a.free(b);
        var beside: Beside = .{ .dir = e.dir, .stem = std.fs.path.stem(e.basename) };
        var s = convert.readWith(a, b, beside.disk()) catch |x_| {
            std.debug.print("{s}: {s}\n", .{ e.path, convert.why(x_) });
            continue;
        };
        defer s.deinit();
        std.debug.print("{s}: {d} meshes, {d} triangles, {d} materials, {d} images\n", .{ e.path, s.meshes.items.len, s.triangles(), s.materials.items.len, s.images.items.len });
        try others(&s, b, beside.disk(), out, e.basename);
        const to: convert.Format = switch (from) {
            .x => .threeds,
            .threeds => .x,
            else => continue,
        };
        const c = try convert.write(a, &s, b, to);
        defer a.free(c);
        var r = try convert.read(a, c);
        defer r.deinit();
        var lb: [200]u8 = undefined;
        const lost = convert.lost(&s, to, &lb);
        if (lost.len > 0) std.debug.print("  {s}\n", .{lost});
        if (from == .x) try asEngine(&s, b);
        compare.same(&s, &r, if (to == .x) 0 else 0.1) catch |x_| std.debug.print("  DIFFERS: {s}\n", .{@errorName(x_)});
        const off = compare.moved(&s, &r);
        if (s.length() > 0) std.debug.print("  moves for {d:.2} s, off by {d:.5}, between frames {d:.5}\n", .{ s.length() / s.rate, off, compare.movedBy(&s, &r, 0.5) });
        if (off > 2e-3 or (s.length() > 0) != (r.length() > 0)) std.debug.print("  MOVES OTHERWISE\n", .{});
        if (to == .x) try asEngine(&r, c);
        const back = try convert.write(a, &r, c, from);
        defer a.free(back);
        var z = try convert.read(a, back);
        defer z.deinit();
        compare.same(&s, &z, if (to == .x) 0.1 else 0.1) catch |x_| std.debug.print("  DIFFERS after both ways: {s}\n", .{@errorName(x_)});
        if (out) |o| {
            const name = try std.fmt.allocPrint(a, "{s}/{s}{s}", .{ o, std.fs.path.stem(e.basename), to.extension() });
            defer a.free(name);
            try std.fs.cwd().writeFile(.{ .sub_path = name, .data = c });
        }
    }
}

const Beside = struct {
    dir: std.fs.Dir,
    stem: []const u8 = "texture",
    fn get(ctx: *anyopaque, al: std.mem.Allocator, name: []const u8) ?[]u8 {
        const x: *Beside = @ptrCast(@alignCast(ctx));
        return x.dir.readFileAlloc(al, name, 1 << 30) catch null;
    }
    fn disk(x: *Beside) convert.Disk {
        return .{ .ctx = x, .get = get, .stem = x.stem };
    }
};

fn others(s: *const scene.Scene, b: []const u8, disk: convert.Disk, out: ?[]const u8, name: []const u8) !void {
    const from = convert.Format.ofData(b).?;
    for ([_]convert.Format{ .obj, .stl, .glb, .gltf }) |to| {
        if (to == from) continue;
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        const al = arena.allocator();
        var folder = std.testing.tmpDir(.{});
        defer folder.cleanup();
        const stem = std.fs.path.stem(name);
        const saved = try convert.save(al, s, b, to, stem, disk);
        for (saved.files) |f| try folder.dir.writeFile(.{ .sub_path = f.name, .data = f.data });
        if (saved.missing > 0) std.debug.print("  {s}: {d} textures missing\n", .{ @tagName(to), saved.missing });
        var there: Beside = .{ .dir = folder.dir };
        var r = try convert.readWith(a, saved.files[0].data, there.disk());
        defer r.deinit();
        // .stl has no corner normals:
        compare.sameShape(s, &r, if (to == .stl) 1 else 0) catch |x| std.debug.print("  {s} DIFFERS: {s}\n", .{ @tagName(to), @errorName(x) });
        if (to == .glb or to == .gltf) {
            const off = compare.moved(s, &r);
            if (off > 1e-4 or @abs(s.length() / s.rate - r.length() / r.rate) > 1e-3) std.debug.print("  {s} MOVES OTHERWISE: {d}, {d} s, {d} s\n", .{ @tagName(to), off, s.length() / s.rate, r.length() / r.rate });
        }
        if (out) |o| {
            var d = try std.fs.cwd().makeOpenPath(o, .{});
            defer d.close();
            for (saved.files) |f| try d.writeFile(.{ .sub_path = f.name, .data = f.data });
        }
    }
}

fn asEngine(s: *const scene.Scene, b: []const u8) !void {
    const bz = @import("basicz").bz;
    var f = bz.xfile.File.init(a);
    defer f.deinit();
    try f.read(bz.xfile.standard);
    try f.read(b);
    var m = try bz.model.Model.load(a, &f);
    defer m.deinit();
    const where = try a.alloc(@TypeOf(m.nodes.items[0].local), m.nodes.items.len);
    defer a.free(where);
    m.places(where);
    const p = m.bounds(where);
    const q = s.bounds();
    for (p.lo ++ p.hi, q.lo ++ q.hi) |v, w| if (@abs(v - w) > 1e-3) {
        std.debug.print("  ELSEWHERE: {any} {any}, engine {any} {any}\n", .{ q.lo, q.hi, p.lo, p.hi });
        break;
    };
    const size = scene.sub(q.hi, q.lo);
    for (0..41) |k| {
        const time = m.length * @as(f32, @floatFromInt(k)) / 40;
        if (m.length == 0 or s.bent) break;
        m.poseAt(time);
        m.places(where);
        const e = m.bounds(where);
        var box: [2][3]f32 = .{ @splat(std.math.inf(f32)), @splat(-std.math.inf(f32)) };
        for (s.meshes.items) |*n| {
            const x = n.place(time);
            for (n.faces) |g| for (g.v) |v| {
                const at = @import("motion.zig").point(n.points[v], &x);
                for (0..3) |i| {
                    box[0][i] = @min(box[0][i], at[i]);
                    box[1][i] = @max(box[1][i], at[i]);
                }
            };
        }
        for (e.lo ++ e.hi, box[0] ++ box[1]) |v, w| if (@abs(v - w) > @max(size[0], size[1], size[2]) * 2e-3) {
            std.debug.print("  THE ENGINE MOVES IT OTHERWISE at {d}: {any}, not {any}\n", .{ time, e, box });
            return;
        };
    }
}
