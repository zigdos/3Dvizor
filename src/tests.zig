const std = @import("std");
const scene = @import("scene.zig");
const convert = @import("convert.zig");
const threeds = @import("threeds.zig");
const x = @import("x.zig");
const compare = @import("compare.zig");
const near = compare.near;
const same = compare.same;
const t = std.testing;
const a = t.allocator;

test {
    _ = @import("touchpad.zig");
}

const cube = compare.cube;

test "x to 3ds and back" {
    var s = try convert.read(a, cube);
    defer s.deinit();
    try t.expectEqual(12, s.triangles());
    try near(s.bounds().lo, .{ 9, 19, 29 }, 1e-5);
    for (s.meshes.items[0].faces) |f| for (f.v, f.n) |v, n| try t.expect(scene.dot(scene.sub(s.meshes.items[0].points[v], .{ 10, 20, 30 }), n) > 0);

    const b = try convert.write(a, &s, cube, .threeds);
    defer a.free(b);
    try t.expectEqual(b.len, std.mem.readInt(u32, b[2..6], .little));
    var r = try convert.read(a, b);
    defer r.deinit();
    try same(&s, &r, 0);
    const m = r.materials.items[0];
    try t.expectEqualStrings("red", m.name);
    try t.expectEqualStrings("Box", r.meshes.items[0].name);
    try near(m.emissive, .{ 0.5, 0, 0 }, 0.01);
    try near(m.specular, .{ 1, 1, 1 }, 0.01);
    try t.expectApproxEqAbs(64, m.power, 1);

    const c = try convert.write(a, &r, b, .x);
    defer a.free(c);
    var z = try convert.read(a, c);
    defer z.deinit();
    try same(&s, &z, 0);
}

test "a file in its own format stays as it is" {
    var s = try convert.read(a, cube);
    defer s.deinit();
    const b = try convert.write(a, &s, cube, .x);
    defer a.free(b);
    try t.expectEqualStrings(cube, b);
}

test "a mirrored frame keeps its outside out" {
    const from = "1,0,0,0, 0,1,0,0, 0,0,1,0, 10,20,30,1;;";
    const text = try std.mem.replaceOwned(u8, a, cube, from, "-2,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1;;");
    defer a.free(text);
    var s = try convert.read(a, text);
    defer s.deinit();
    const m = s.meshes.items[0];
    for (m.faces) |f| for (f.v, f.n) |v, n| try t.expect(scene.dot(m.points[v], n) > 0);
}

const look = @import("look.zig");
test "the look is kept, and colors go there and back" {
    var b: [100]u8 = undefined;
    const l: look.Look = .{ .background = 0x0102FE, .light = 0xFFD9A0, .from = .top, .light_strength = 1.2, .ambient_strength = 0.05 };
    try t.expectEqualDeep(l, look.Look.read(l.write(&b)).?);
    for ([_][]const u8{ "", "2F353F", "2F353F FFFFFF FFFFFF nowhere 65 35", "+F353F FFFFFF FFFFFF top 65 35" }) |bad| try t.expectEqual(null, look.Look.read(bad));
    var c: u32 = 0;
    while (c < 0x1000000) : (c += 4999) try t.expectEqual(c, look.ofHsv(look.toHsv(c)));
}

test "the interface goes by quarters, and is never too small or large" {
    var b: [16]u8 = undefined;
    var z: look.Size = .{ .system = 1.1 };
    try t.expectEqual(1.1, z.scale());
    z.step(true);
    try t.expectEqual(125, z.percent);
    z.step(false);
    try t.expectEqual(100, z.percent);
    try t.expectEqual(100, look.Size.read(z.write(&b)));
    for (0..30) |_| z.step(false);
    try t.expectEqual(75, z.percent);
    for (0..30) |_| z.step(true);
    try t.expectEqual(400, z.percent);
    z.room(1200, 1000);
    try t.expectEqual(2, z.scale());
    z.step(false);
    try t.expectEqual(175, z.percent);
    for ([_][]const u8{ "", "0", "-5", "big" }) |bad| try t.expectEqual(0, look.Size.read(bad));
    try t.expectEqual(400, look.Size.read("4000000"));
}

test "a turning arm on a turning, larger, mirrored body" {
    const text = compare.arm;
    var s = try convert.read(a, text);
    defer s.deinit();
    try t.expectEqual(4800, s.length());
    try t.expectEqual(4800, s.rate);
    const b = try convert.write(a, &s, text, .threeds);
    defer a.free(b);
    var r = try convert.read(a, b);
    defer r.deinit();
    try t.expectEqual(30, r.length());
    try same(&s, &r, 0);
    try t.expect(compare.moved(&s, &r) < 3e-3);
    const c = try convert.write(a, &r, b, .x);
    defer a.free(c);
    var z = try convert.read(a, c);
    defer z.deinit();
    try t.expectEqual(30, z.rate);
    try same(&s, &z, 0);
    try t.expect(compare.moved(&s, &z) < 3e-3);
    const at = @import("motion.zig").point(.{ 5, 0, 2 }, &z.meshes.items[0].place(15));
    try near(at, .{ 5 - 2.0, 4, 0 }, 0.02);
}

fn ball(s: *scene.Scene, n: u32) !void {
    const al = s.arena.allocator();
    const points = try al.alloc([3]f32, (n + 1) * (n + 1));
    const uvs = try al.alloc([2]f32, points.len);
    for (points, uvs, 0..) |*p, *q, i| {
        const u = @as(f32, @floatFromInt(i % (n + 1))) / @as(f32, @floatFromInt(n));
        const v = @as(f32, @floatFromInt(i / (n + 1))) / @as(f32, @floatFromInt(n));
        q.* = .{ u, v };
        const lon = if (i % (n + 1) == n) 0 else u * std.math.tau;
        const r = if (i / (n + 1) == 0 or i / (n + 1) == n) 0 else @sin(v * std.math.pi);
        p.* = .{ r * @cos(lon), @cos(v * std.math.pi), r * @sin(lon) };
    }
    const faces = try al.alloc(scene.Face, n * n * 2);
    for (0..n) |j| for (0..n) |i| {
        const k: u32 = @intCast(j * (n + 1) + i);
        for ([2][3]u32{ .{ k, k + 1, k + n + 1 }, .{ k + 1, k + n + 2, k + n + 1 } }, 0..) |v, h| {
            const f = &faces[(j * n + i) * 2 + h];
            f.* = .{ .v = v, .n = undefined };
            for (&f.n, v) |*o, q| o.* = scene.unit(points[q]);
        }
    };
    try s.meshes.append(al, .{ .name = "A ball with a long name", .points = points, .uvs = uvs, .faces = faces });
}

test "smooth stays smooth over a texture seam, edges stay edges" {
    var s = scene.Scene.init(a);
    defer s.deinit();
    try ball(&s, 32);
    const b = try threeds.write(a, &s);
    defer a.free(b);
    var r = try threeds.read(a, b);
    defer r.deinit();
    try t.expectEqual(1, r.meshes.items.len);
    try t.expectEqualStrings("A ball wit", r.meshes.items[0].name);
    try same(&s, &r, 0.05);
}

test "more than one object can hold" {
    var s = scene.Scene.init(a);
    defer s.deinit();
    try ball(&s, 300);
    const b = try threeds.write(a, &s);
    defer a.free(b);
    var r = try threeds.read(a, b);
    defer r.deinit();
    try t.expect(r.meshes.items.len > 1);
    try same(&s, &r, null);
    try t.expect(!std.mem.eql(u8, r.meshes.items[0].name, r.meshes.items[1].name));
}

comptime {
    _ = @import("damaged.zig");
    _ = @import("models.zig");
    _ = @import("twins.zig");
    _ = @import("view.zig");
    _ = look;
}

// THE OTHER FORMATS

const Shelf = struct {
    files: []const convert.File,
    fn get(ctx: *anyopaque, al: std.mem.Allocator, name: []const u8) ?[]u8 {
        const s: *Shelf = @ptrCast(@alignCast(ctx));
        for (s.files) |f| if (std.mem.eql(u8, f.name, name)) return al.dupe(u8, f.data) catch null;
        return null;
    }
    fn disk(s: *Shelf) convert.Disk {
        return .{ .ctx = s, .get = get };
    }
};
const bmp = "BM" ++ "\x46\x00\x00\x00" ++ "\x00\x00\x00\x00" ++ "\x36\x00\x00\x00" ++ "\x28\x00\x00\x00" ++ "\x02\x00\x00\x00" ++ "\x02\x00\x00\x00" ++ "\x01\x00\x18\x00" ++ "\x00" ** 24 ++ "\x01\x02\x03\x04\x05\x06\x00\x00" ++ "\x07\x08\x09\x0A\x0B\x0C\x00\x00";

test "obj, glb, and gltf and back" {
    for ([_][]const u8{ cube, compare.arm }) |from| for ([_]convert.Format{ .obj, .glb, .gltf }) |f| {
        var s = try convert.read(a, from);
        defer s.deinit();
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        var shelf: Shelf = .{ .files = &.{.{ .name = "red.jpg", .data = bmp }} };
        const out = try convert.save(arena.allocator(), &s, from, f, "a b", shelf.disk());
        try t.expectEqual(f, convert.Format.ofData(out.files[0].data).?);
        try t.expectEqual(0, out.missing);
        shelf.files = out.files;
        var r = try convert.readWith(a, out.files[0].data, shelf.disk());
        defer r.deinit();
        if (f == .obj) try compare.sameBody(&s, &r) else try compare.sameShape(&s, &r, 0);
        try t.expectEqualStrings(s.meshes.items[0].name, r.meshes.items[0].name);
        try t.expectEqual(s.meshes.items.len, r.meshes.items.len);
        if (f != .obj) {
            try t.expect(compare.moved(&s, &r) < 1e-4);
            try t.expect(compare.moved(&r, &s) < 1e-4);
            try t.expectApproxEqAbs(s.length() / s.rate, r.length() / r.rate, 1e-4);
        }
        if (from.ptr != cube.ptr) continue;
        const m = r.materials.items[0];
        try t.expectEqualStrings("red", m.name);
        try near(m.emissive, .{ 0.5, 0, 0 }, 0.01);
        try t.expectApproxEqAbs(64, m.power, 0.1);
        try t.expectApproxEqAbs(0.5, m.diffuse[3], 0.001);
        try t.expectEqualStrings(if (f == .obj) "red.jpg" else "red.png", m.texture);
        if (f == .obj) continue;
        const b = (if (f == .glb) r.image("red.png") else for (out.files) |q| {
            if (std.mem.eql(u8, q.name, "red.png")) break q.data;
        } else null).?;
        var p = try @import("basicz").bz.picture.read(a, b);
        defer p.deinit(a);
        try t.expectEqual(2, p.w);
        try t.expectEqual(0x090807, p.px[0] & 0xFFFFFF);
        try t.expectEqual(0x060504, p.px[3] & 0xFFFFFF);
    };
}

test "flat areas are written as polygons" {
    var s = try convert.read(a, cube);
    defer s.deinit();
    const b = try convert.write(a, &s, "", .x);
    defer a.free(b);
    var fours: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, b, '\n');
    while (lines.next()) |l| fours += @intFromBool(std.mem.startsWith(u8, std.mem.trimLeft(u8, l, " "), "4;"));
    try t.expectEqual(6, fours); // the texture bends on the other three sides
    var r = try convert.read(a, b);
    defer r.deinit();
    try compare.sameBody(&s, &r);
}

// What the engine draws: area, middle, normals, and texture, summed up
fn drawn(data: []const u8) ![10]f64 {
    const bz = @import("basicz").bz;
    var f = bz.xfile.File.init(a);
    defer f.deinit();
    try f.read(bz.xfile.standard);
    try f.read(data);
    var m = try bz.model.Model.load(a, &f);
    defer m.deinit();
    const at = try a.alloc(@TypeOf(m.nodes.items[0].local), m.nodes.items.len);
    defer a.free(at);
    m.places(at);
    var o: [10]f64 = @splat(0);
    for (m.nodes.items, at) |n, way| for (n.meshes) |q| for (q.parts) |part| {
        var i: usize = 0;
        while (i < part.indices.len) : (i += 3) {
            var p: [3][3]f32 = undefined;
            for (&p, part.indices[i..][0..3]) |*to, v| for (to, 0..) |*w, k| {
                const from = part.vertices[v].p;
                w.* = from[0] * way[0][k] + from[1] * way[1][k] + from[2] * way[2][k] + way[3][k];
            };
            const c = scene.across(p);
            const area = @sqrt(scene.dot(c, c)) / 6;
            for (p, part.indices[i..][0..3]) |w, v| {
                const e = part.vertices[v];
                const size = [3]f32{ way[0][0] * e.n[0] + way[1][0] * e.n[1] + way[2][0] * e.n[2], way[0][1] * e.n[0] + way[1][1] * e.n[1] + way[2][1] * e.n[2], way[0][2] * e.n[0] + way[1][2] * e.n[1] + way[2][2] * e.n[2] };
                const u = scene.unit(size);
                for (&o, [10]f32{ 1, w[0], w[1], w[2], @abs(u[0]), @abs(u[1]), @abs(u[2]), e.uv[0], e.uv[1], @floatFromInt(@intFromBool(scene.dot(u, c) > 0)) }) |*to, g| to.* += g * area;
            }
        }
    };
    return o;
}

test "the engine draws polygons as it draws triangles" {
    var s = try convert.read(a, cube);
    defer s.deinit();
    const b = try convert.write(a, &s, "", .x);
    defer a.free(b);
    for (try drawn(cube), try drawn(b), 0..) |v, w, i| if (i < 4 or i == 7 or i == 8) try t.expectApproxEqAbs(v, w, 1e-3);
}

test "stl and back" {
    var s = try convert.read(a, cube);
    defer s.deinit();
    const b = try convert.write(a, &s, cube, .stl);
    defer a.free(b);
    try t.expectEqual(84 + 12 * 50, b.len);
    var r = try convert.read(a, b);
    defer r.deinit();
    try compare.sameShape(&s, &r, 0);
    try t.expectEqual(8, r.meshes.items[0].points.len);
}

test "stl as text" {
    const text = "solid one two\n facet normal 0 0 1\n  outer loop\n vertex 0 0 5\n vertex 1 0 5\n vertex 0 1 5\n endloop\n endfacet\nendsolid one two\nsolid b\nfacet normal 0 0 0\nouter loop\nvertex 0 0 0\nvertex 1e0 0 0\nvertex 0 1 0\nendloop\nendfacet\nendsolid b\n";
    var s = try convert.read(a, text);
    defer s.deinit();
    try t.expectEqual(2, s.meshes.items.len);
    try t.expectEqualStrings("one two", s.meshes.items[0].name);
    try near(s.meshes.items[0].faces[0].n[0], .{ 0, 1, 0 }, 1e-6);
    try t.expectApproxEqAbs(5, s.bounds().hi[1], 1e-6);
}

test "obj as others write it" {
    const text =
        \\# by hand
        \\mtllib my colors.mtl
        \\g wall left
        \\v 0 0 0
        \\v 4 0 0 \
        \\
        \\v 4 4 0
        \\v 2 1 0
        \\v 0 4 0
        \\vt 0 0
        \\vt 1 0.25
        \\usemtl dark red
        \\f -5/1 -4/2 -3/1 -2/1 -1/1
        \\g
        \\f 1 2 9
        \\f 1//1 2 3
        \\g wall left
        \\f 1 3 2
    ;
    const colors = "newmtl dark red\r\nKd 0 0 0\r\nTr 0.25\r\nmap_Kd -s 2 2 -clamp on pics\\my wall.png\r\n";
    var shelf: Shelf = .{ .files = &.{ .{ .name = "my colors.mtl", .data = colors }, .{ .name = "pics\\my wall.png", .data = "x" } } };
    var s = try convert.readWith(a, text, shelf.disk());
    defer s.deinit();
    try t.expectEqual(2, s.meshes.items.len);
    try t.expectEqual(1, s.broken);
    const m = s.meshes.items[0];
    try t.expectEqualStrings("wall left", m.name);
    try t.expectEqual(4, m.faces.len);
    var area: f32 = 0;
    for (m.faces[0..3]) |f| {
        const n = scene.across(.{ m.points[f.v[0]], m.points[f.v[1]], m.points[f.v[2]] });
        try t.expect(n[2] < 0);
        area -= n[2] / 2;
    }
    try t.expectApproxEqAbs(10, area, 1e-5);
    try t.expectApproxEqAbs(0.75, m.uvs[1][1], 1e-6);
    const q = s.materials.items[0];
    try t.expectApproxEqAbs(0.75, q.diffuse[3], 1e-6);
    try t.expectApproxEqAbs(1, q.diffuse[0], 1e-6);
    try t.expectEqualStrings("my wall.png", q.texture);
    try t.expect(s.image("my wall.png") != null);
}

test "names of files that aren't beside it" {
    const files = @import("files.zig");
    for ([_][]const u8{ "../a", "/etc/a", "b/../../a", "C:\\a", "\\a", "" }) |n| try t.expect(!files.safe(n));
    for ([_][]const u8{ "a.png", "pics/a.png", "a..b" }) |n| try t.expect(files.safe(n));
}

test "a large model as the engine draws it" {
    var s = try convert.read(a, cube);
    defer s.deinit();
    const m = &s.meshes.items[0];
    const many = try s.arena.allocator().alloc(scene.Face, 12 * 4000);
    for (many, 0..) |*f, i| f.* = m.faces[i % 12];
    m.faces = many;
    const q = try @import("show.zig").build(a, &s);
    defer {
        q.arena.deinit();
        a.destroy(q);
    }
    var n: usize = 0;
    for (q.nodes.items[1].meshes[0].parts) |p| n += p.indices.len;
    try t.expectEqual(3 * many.len, n);
}
