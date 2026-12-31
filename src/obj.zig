// OBJ: Y up, Z toward the viewer, counterclockwise triangles, V up
const std = @import("std");
const scene = @import("scene.zig");
const polygons = @import("polygons.zig");
const files = @import("files.zig");
const Disk = files.Disk;
const File = files.File;
const Scene = scene.Scene;

pub const Error = error{ NoMesh, OutOfMemory };
const Words = std.mem.TokenIterator(u8, .any);

// OBJ has no signature, so the first meaningful line decides
pub fn is(b: []const u8) bool {
    var lines: Lines = .{ .b = b };
    var n: usize = 0;
    while (lines.next()) |l| : (n += 1) {
        if (n > 5000) return false;
        const w = first(l) orelse continue;
        if (w[0] == '#') continue;
        for ([_][]const u8{ "v", "vt", "vn", "vp", "f", "o", "g", "s", "mtllib", "usemtl" }) |k| if (std.mem.eql(u8, w, k)) return w.len < l.len;
        return false;
    }
    return false;
}
fn first(l: []const u8) ?[]const u8 {
    var it = std.mem.tokenizeAny(u8, l, " \t");
    return it.next();
}
const Lines = struct {
    b: []const u8,

    fn next(x: *Lines) ?[]const u8 {
        if (x.b.len == 0) return null;
        const n = std.mem.indexOfAny(u8, x.b, "\r\n") orelse x.b.len;
        const both = std.mem.startsWith(u8, x.b[n..], "\r\n");
        defer x.b = x.b[@min(x.b.len, n + 1 + @intFromBool(both))..];
        return x.b[0..n];
    }
};

// READING

const Corner = struct { v: u32, t: ?u32, n: ?u32 };

const Part = struct {
    name: []const u8,
    known: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    points: std.ArrayListUnmanaged([3]f32) = .empty,
    uvs: std.ArrayListUnmanaged([2]f32) = .empty,
    faces: std.ArrayListUnmanaged(scene.Face) = .empty,
    groups: std.ArrayListUnmanaged(u32) = .empty,
    normals: std.ArrayListUnmanaged([3]?u32) = .empty,
    textured: bool = false,
};

pub fn read(al: std.mem.Allocator, b: []const u8, disk: ?Disk) Error!Scene {
    var s = Scene.init(al);
    errdefer s.deinit();
    const a = s.arena.allocator();
    var arena = std.heap.ArenaAllocator.init(al);
    defer arena.deinit();
    const t = arena.allocator();

    var points: std.ArrayListUnmanaged([3]f32) = .empty;
    var uvs: std.ArrayListUnmanaged([2]f32) = .empty;
    var normals: std.ArrayListUnmanaged([3]f32) = .empty;
    var parts: std.StringArrayHashMapUnmanaged(Part) = .empty;
    var materials: std.StringHashMapUnmanaged(u32) = .empty;
    var corners: std.ArrayListUnmanaged(Corner) = .empty;
    var part: ?usize = null;
    var name: []const u8 = "";
    var material: ?u32 = null;
    var group: u32 = 0;
    var grouped = false;

    var lines: Lines = .{ .b = b };
    while (lines.next()) |l0| {
        var l = l0;
        // A \ at the end continues the line:
        while (std.mem.endsWith(u8, l, "\\")) {
            const more = lines.next() orelse break;
            l = try std.mem.concat(t, u8, &.{ l[0 .. l.len - 1], " ", more });
        }
        var it = std.mem.tokenizeAny(u8, l, " \t");
        const w = it.next() orelse continue;
        if (std.mem.eql(u8, w, "v")) {
            const p = numbers(&it, 3);
            try points.append(t, .{ p[0], p[1], -p[2] });
            _ = it.next();
            if (it.next() != null) s.colored = true;
        } else if (std.mem.eql(u8, w, "vt")) {
            const p = numbers(&it, 2);
            try uvs.append(t, .{ p[0], 1 - p[1] });
        } else if (std.mem.eql(u8, w, "vn")) {
            const p = numbers(&it, 3);
            try normals.append(t, scene.unit(.{ p[0], p[1], -p[2] }));
        } else if (std.mem.eql(u8, w, "o") or std.mem.eql(u8, w, "g")) {
            name = std.mem.trim(u8, it.rest(), " \t");
            part = null;
        } else if (std.mem.eql(u8, w, "s")) {
            const k = it.next() orelse "off";
            group = std.fmt.parseInt(u32, k, 10) catch @intFromBool(std.ascii.eqlIgnoreCase(k, "on"));
            grouped = true;
        } else if (std.mem.eql(u8, w, "mtllib")) {
            const whole = std.mem.trim(u8, it.rest(), " \t");
            if (try library(&s, t, disk, whole, &materials)) continue;
            while (it.next()) |n| _ = try library(&s, t, disk, n, &materials);
        } else if (std.mem.eql(u8, w, "usemtl")) {
            const n = std.mem.trim(u8, it.rest(), " \t");
            const e = try materials.getOrPut(t, n);
            if (!e.found_existing) {
                e.value_ptr.* = @intCast(s.materials.items.len);
                try s.materials.append(a, .{ .name = try a.dupe(u8, n), .diffuse = .{ 0.8, 0.8, 0.8, 1 } });
            }
            material = e.value_ptr.*;
        } else if (std.mem.eql(u8, w, "f") or std.mem.eql(u8, w, "fo")) {
            corners.clearRetainingCapacity();
            const fine = while (it.next()) |c| {
                if (c[0] == '#') break true;
                var k = std.mem.splitScalar(u8, c, '/');
                const v = index(k.next(), points.items.len) orelse break false;
                try corners.append(t, .{ .v = v, .t = index(k.next(), uvs.items.len), .n = index(k.next(), normals.items.len) });
            } else true;
            if (!fine or corners.items.len < 3) {
                s.broken += 1;
                continue;
            }
            const at = part orelse blk: {
                const e = try parts.getOrPut(t, name);
                if (!e.found_existing) e.value_ptr.* = .{ .name = name };
                break :blk e.index;
            };
            part = at;
            const p = &parts.values()[at];
            try polygon(t, p, corners.items, points.items, uvs.items, material, group);
        }
    }

    for (parts.values()) |*p| {
        const faces = try a.dupe(scene.Face, p.faces.items);
        const own = try a.dupe([3]f32, p.points.items);
        const missing = for (p.normals.items) |n| {
            if (n[0] == null or n[1] == null or n[2] == null) break true;
        } else false;
        if (missing) try scene.smooth(al, own, faces, if (grouped) p.groups.items else null, if (grouped) -2 else 0.86);
        var asked: usize = 0;
        var against: usize = 0;
        for (faces, p.normals.items) |*f, n| {
            const flat = scene.across(.{ own[f.v[0]], own[f.v[1]], own[f.v[2]] });
            for (&f.n, n) |*o, k| if (k) |i| {
                const v = normals.items[i];
                if (scene.dot(v, v) > 0) o.* = v else o.* = scene.unit(flat);
                asked += 1;
                against += @intFromBool(scene.dot(v, flat) < 0);
            };
        }
        // The normals tell the right winding:
        if (!missing and against * 2 > asked) for (faces) |*f| {
            std.mem.swap(u32, &f.v[1], &f.v[2]);
            std.mem.swap([3]f32, &f.n[1], &f.n[2]);
        };
        try s.meshes.append(a, .{ .name = try a.dupe(u8, p.name), .points = own, .uvs = if (p.textured) try a.dupe([2]f32, p.uvs.items) else &.{}, .faces = faces });
    }
    if (s.meshes.items.len == 0) return error.NoMesh;
    return s;
}

// Counts from 1; negative: from the end
fn index(w: ?[]const u8, n: usize) ?u32 {
    const i = std.fmt.parseInt(i64, w orelse return null, 10) catch return null;
    const k = if (i > 0) i - 1 else if (i < 0) i + @as(i64, @intCast(n)) else return null;
    return if (k >= 0 and k < n) @intCast(k) else null;
}
fn numbers(it: *Words, comptime n: usize) [n]f32 {
    var o: [n]f32 = @splat(0);
    for (&o) |*v| {
        const q = std.fmt.parseFloat(f32, it.next() orelse break) catch 0;
        if (std.math.isFinite(q)) v.* = q;
    }
    return o;
}

fn polygon(t: std.mem.Allocator, p: *Part, c: []const Corner, points: []const [3]f32, uvs: []const [2]f32, material: ?u32, group: u32) !void {
    const own = try t.alloc(u32, c.len);
    defer t.free(own);
    for (c, own) |q, *o| {
        const e = try p.known.getOrPut(t, @as(u64, q.v) << 32 | (if (q.t) |k| k + 1 else 0));
        if (!e.found_existing) {
            e.value_ptr.* = @intCast(p.points.items.len);
            try p.points.append(t, points[q.v]);
            try p.uvs.append(t, if (q.t) |k| uvs[k] else .{ 0, 0 });
            if (q.t != null) p.textured = true;
        }
        o.* = e.value_ptr.*;
    }
    var left: std.ArrayListUnmanaged(u32) = .empty;
    defer left.deinit(t);
    for (0..c.len) |i| try left.append(t, @intCast(i));
    var n: [3]f32 = .{ 0, 0, 0 };
    for (1..c.len - 1) |i| n = scene.add(n, scene.across(.{ points[c[0].v], points[c[i].v], points[c[i + 1].v] }));
    while (left.items.len >= 3) {
        const m = left.items.len;
        // Ear clipping; in huge polygons any corner will do:
        const at = if (m == 3 or m > 3000) 1 else for (1..m + 1) |i| {
            if (ear(points, c, left.items, i % m, n)) break i % m;
        } else 1;
        const k = [3]u32{ left.items[(at + m - 1) % m], left.items[(at + 1) % m], left.items[at] };
        try p.faces.append(t, .{ .v = .{ own[k[0]], own[k[1]], own[k[2]] }, .n = undefined, .material = material });
        try p.normals.append(t, .{ c[k[0]].n, c[k[1]].n, c[k[2]].n });
        try p.groups.append(t, group);
        _ = left.orderedRemove(at);
    }
}
fn ear(points: []const [3]f32, c: []const Corner, left: []const u32, at: usize, n: [3]f32) bool {
    const m = left.len;
    const i = [3]usize{ (at + m - 1) % m, at, (at + 1) % m };
    var p: [3][3]f32 = undefined;
    for (&p, i) |*o, k| o.* = points[c[left[k]].v];
    if (scene.dot(scene.across(p), n) <= 0) return false;
    for (left, 0..) |l, k| {
        if (k == i[0] or k == i[1] or k == i[2]) continue;
        const q = points[c[l].v];
        if (std.meta.eql(q, p[0]) or std.meta.eql(q, p[1]) or std.meta.eql(q, p[2])) continue;
        const in = for (0..3) |j| {
            if (scene.dot(scene.across(.{ p[j], p[(j + 1) % 3], q }), n) < 0) break false;
        } else true;
        if (in) return false;
    }
    return true;
}

fn library(s: *Scene, t: std.mem.Allocator, disk: ?Disk, name: []const u8, known: *std.StringHashMapUnmanaged(u32)) !bool {
    const b = Disk.read(disk, t, name) orelse return false;
    const a = s.arena.allocator();
    try s.beside.append(a, .{ .name = try a.dupe(u8, name), .texture = false });
    const folder = name[0 .. name.len - scene.baseName(name).len];
    var m: ?*scene.Material = null;
    var lines: Lines = .{ .b = b };
    var solid = false;
    var shines = true;
    while (lines.next()) |l| {
        var it = std.mem.tokenizeAny(u8, l, " \t");
        const w = it.next() orelse continue;
        if (std.ascii.eqlIgnoreCase(w, "newmtl")) {
            finish(m, shines);
            const n = std.mem.trim(u8, it.rest(), " \t");
            const e = try known.getOrPut(t, n);
            if (!e.found_existing) {
                e.value_ptr.* = @intCast(s.materials.items.len);
                try s.materials.append(a, .{ .name = try a.dupe(u8, n), .diffuse = .{ 0.8, 0.8, 0.8, 1 } });
            }
            m = &s.materials.items[e.value_ptr.*];
            solid = false;
            shines = true;
            continue;
        }
        const q = m orelse continue;
        if (std.ascii.eqlIgnoreCase(w, "Kd")) q.diffuse[0..3].* = color(&it, q.diffuse[0..3].*);
        if (std.ascii.eqlIgnoreCase(w, "Ks")) q.specular = color(&it, q.specular);
        if (std.ascii.eqlIgnoreCase(w, "Ke")) q.emissive = color(&it, q.emissive);
        if (std.ascii.eqlIgnoreCase(w, "Ns")) q.power = @max(0, numbers(&it, 1)[0]);
        if (std.ascii.eqlIgnoreCase(w, "illum")) shines = numbers(&it, 1)[0] >= 2;
        if (std.ascii.eqlIgnoreCase(w, "d")) {
            var v = it.next() orelse continue;
            if (v[0] == '-' and v.len > 1 and std.ascii.isAlphabetic(v[1])) v = it.next() orelse continue;
            const n = std.fmt.parseFloat(f32, v) catch continue;
            if (std.math.isFinite(n)) q.diffuse[3] = std.math.clamp(n, 0, 1);
            solid = true;
        }
        // Tr is 1 - d, but some write 1 for opaque:
        if (std.ascii.eqlIgnoreCase(w, "Tr") and !solid) {
            const n = std.math.clamp(numbers(&it, 1)[0], 0, 1);
            q.diffuse[3] = if (n == 1) 1 else 1 - n;
        }
        const map = std.ascii.startsWithIgnoreCase(w, "map_") or std.ascii.eqlIgnoreCase(w, "bump") or std.ascii.eqlIgnoreCase(w, "norm") or std.ascii.eqlIgnoreCase(w, "disp") or std.ascii.eqlIgnoreCase(w, "decal") or std.ascii.eqlIgnoreCase(w, "refl");
        if (!map) continue;
        const path = afterOptions(&it);
        if (path.len == 0) continue;
        const whole = try std.mem.concat(a, u8, &.{ folder, path });
        try s.beside.append(a, .{ .name = whole, .texture = true });
        if (std.ascii.eqlIgnoreCase(w, "map_Kd")) q.texture = try files.texture(s, disk, whole) else s.maps = true;
    }
    finish(m, shines);
    return true;
}
fn finish(m: ?*scene.Material, shines: bool) void {
    const q = m orelse return;
    if (!shines) q.specular = .{ 0, 0, 0 };
    // Black under a texture usually means unset:
    if (q.texture.len > 0 and std.meta.eql(q.diffuse[0..3].*, .{ 0, 0, 0 })) q.diffuse[0..3].* = .{ 1, 1, 1 };
}
fn color(it: *Words, was: [3]f32) [3]f32 {
    const w = it.peek() orelse return was;
    if (std.ascii.isAlphabetic(w[0])) return was;
    var c = numbers(it, 1) ++ [2]f32{ 0, 0 };
    c[1] = c[0];
    c[2] = c[0];
    if (it.peek() != null) c[1..3].* = numbers(it, 2);
    return c;
}
// A file name after options such as -s 1 1 1
fn afterOptions(it: *Words) []const u8 {
    while (it.peek()) |w| {
        if (w.len < 2 or w[0] != '-') break;
        _ = it.next();
        const Option = struct { []const u8, usize };
        const n = for ([_]Option{ .{ "-s", 3 }, .{ "-o", 3 }, .{ "-t", 3 }, .{ "-mm", 2 }, .{ "-blendu", 1 }, .{ "-blendv", 1 }, .{ "-boost", 1 }, .{ "-texres", 1 }, .{ "-clamp", 1 }, .{ "-bm", 1 }, .{ "-imfchan", 1 }, .{ "-type", 1 }, .{ "-cc", 1 } }) |o| {
            if (std.ascii.eqlIgnoreCase(o[0], w)) break o[1];
        } else 0;
        for (0..n) |_| {
            const v = it.peek() orelse break;
            // Of three numbers, two are optional:
            if (n > 1) _ = std.fmt.parseFloat(f32, v) catch break;
            _ = it.next();
        }
    }
    return std.mem.trim(u8, it.rest(), " \t");
}

// WRITING

pub fn write(a: std.mem.Allocator, s: *const Scene, stem: []const u8) error{OutOfMemory}![]File {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    const w = out.writer(a);
    var list: std.ArrayListUnmanaged(File) = .empty;
    try list.append(a, .{ .name = try std.mem.concat(a, u8, &.{ stem, ".obj" }), .data = "" });
    try w.writeAll("# 3Dvizor\n");
    var names: scene.Names = .{ .a = a };
    const materials = try a.alloc([]const u8, s.materials.items.len);
    _ = try names.take("None");
    if (materials.len > 0) {
        var m: std.ArrayListUnmanaged(u8) = .empty;
        try m.appendSlice(a, "# 3Dvizor\n");
        for (s.materials.items, materials) |q, *n| {
            n.* = try names.unique(try word(a, q.name, "Material"), 200);
            try writeMaterial(m.writer(a), n.*, q);
        }
        const name = try std.mem.concat(a, u8, &.{ stem, ".mtl" });
        try list.append(a, .{ .name = name, .data = m.items });
        try w.print("mtllib {s}\n", .{name});
    }

    names = .{ .a = a };
    var from: [3]usize = .{ 1, 1, 1 };
    for (s.meshes.items) |m| {
        try w.print("\no {s}\n", .{try names.unique(try word(a, m.name, "Object"), 200)});
        const shape = try polygons.of(a, &m, null);
        for (shape.points) |p| try line(w, "v", .{ p[0], p[1], -p[2] }, shape.digits);
        for (m.uvs) |p| try w.print("vt {d} {d}\n", .{ zero(p[0]), zero(1 - p[1]) });
        for (shape.normals) |n| try line(w, "vn", .{ n[0], n[1], -n[2] }, 4);
        var now: ?u32 = null;
        for (shape.all, 0..) |f, i| {
            if (f.material) |k| {
                if (now != k) try w.print("usemtl {s}\n", .{materials[k]});
            } else if (i == 0 or now != null) try w.writeAll("usemtl None\n");
            now = f.material;
            try w.writeAll("f");
            for (0..f.c.len) |k| {
                const c = f.c[(f.c.len - k) % f.c.len];
                try w.print(" {d}/", .{from[0] + c.v});
                if (m.uvs.len > 0) try w.print("{d}", .{from[1] + c.v});
                try w.print("/{d}", .{from[2] + c.n});
            }
            try w.writeByte('\n');
        }
        from = .{ from[0] + m.points.len, from[1] + m.uvs.len, from[2] + shape.normals.len };
    }
    list.items[0].data = out.items;
    return list.items;
}
fn line(w: anytype, what: []const u8, p: [3]f32, digits: usize) !void {
    try w.writeAll(what);
    var b: [80]u8 = undefined;
    for (p) |v| try w.print(" {s}", .{polygons.number(&b, v, digits)});
    try w.writeByte('\n');
}
fn zero(v: f32) f32 {
    return if (v == 0 or !std.math.isFinite(v)) 0 else v;
}
// Many readers end a name at a space
fn word(a: std.mem.Allocator, s: []const u8, other: []const u8) ![]const u8 {
    if (s.len == 0) return other;
    const o = try a.dupe(u8, s);
    for (o) |*c| if (c.* <= ' ') {
        c.* = '_';
    };
    return o;
}
fn writeMaterial(w: anytype, name: []const u8, m: scene.Material) !void {
    const textured = m.texture.len > 0;
    // White under a texture, since many readers multiply them:
    const d: [3]f32 = if (textured) .{ 1, 1, 1 } else m.diffuse[0..3].*;
    const shines = m.power > 0 and !std.meta.eql(m.specular, .{ 0, 0, 0 });
    try w.print("\nnewmtl {s}\nKd {d} {d} {d}\nKs {d} {d} {d}\nKe {d} {d} {d}\nNs {d}\nd {d}\nillum {d}\n", .{ name, d[0], d[1], d[2], m.specular[0], m.specular[1], m.specular[2], m.emissive[0], m.emissive[1], m.emissive[2], m.power, m.diffuse[3], @as(u32, if (shines) 2 else 1) });
    if (textured) try w.print("map_Kd {s}\n", .{scene.baseName(m.texture)});
}
