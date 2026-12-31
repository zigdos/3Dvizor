const std = @import("std");
const scene = @import("scene.zig");
const motion = @import("motion.zig");
const bz = @import("basicz").bz;
const model = bz.model;
const identity = model.dev.t.identity;

pub fn build(a: std.mem.Allocator, s: *const scene.Scene) !*model.Model {
    const m = try a.create(model.Model);
    m.* = .{ .arena = .init(a) };
    errdefer {
        m.arena.deinit();
        a.destroy(m);
    }
    const al = m.arena.allocator();
    try m.nodes.append(al, .{ .name = "", .parent = null, .local = identity, .pose = identity });
    // the last one: triangles without a material
    const looks = try al.alloc(model.Material, s.materials.items.len + 1);
    for (s.materials.items, looks[0..s.materials.items.len]) |q, *o| o.* = .{ .diffuse = q.diffuse, .power = q.power, .specular = q.specular, .emissive = q.emissive, .texture = try al.dupe(u8, q.texture) };
    looks[looks.len - 1] = .{ .diffuse = .{ 0.8, 0.8, 0.8, 1 }, .power = 0, .specular = @splat(0), .emissive = @splat(0), .texture = "" };

    m.length = s.length();
    for (s.meshes.items) |q| {
        const back = if (q.keys.len > 0) motion.inverse(&q.rest) orelse motion.one else motion.one;
        const counts = try al.alloc(usize, looks.len);
        @memset(counts, 0);
        for (q.faces) |f| counts[f.material orelse looks.len - 1] += 1;
        var parts: std.ArrayListUnmanaged(model.Part) = .empty;
        for (counts, 0..) |count, k| {
            var left = count;
            var next: usize = 0;
            while (left > 0) {
                const n: usize = @min(left, 21000); // 16-bit point indices
                left -= n;
                const v = try al.alloc(model.Vertex, n * 3);
                const x = try al.alloc(u16, n * 3);
                for (x, 0..) |*o, i| o.* = @intCast(i);
                var i: usize = 0;
                while (i < v.len) : (next += 1) {
                    const f = q.faces[next];
                    if ((f.material orelse looks.len - 1) != k) continue;
                    for (f.v, f.n) |p, normal| {
                        v[i] = .{ .p = motion.point(q.points[p], &back), .n = motion.direction(normal, &back), .uv = if (q.uvs.len > 0) q.uvs[p] else .{ 0, 0 } };
                        i += 1;
                    }
                }
                try parts.append(al, .{ .material = @intCast(k), .vertices = v, .indices = x });
            }
        }
        const one = try al.alloc(model.Mesh, 1);
        one[0] = .{ .materials = looks, .parts = parts.items };
        const local = if (q.keys.len > 0) matrix(&q.rest) else identity;
        try m.nodes.append(al, .{ .name = try al.dupe(u8, q.name), .parent = 0, .local = local, .pose = local, .meshes = one });
        if (q.keys.len > 0) {
            const turns = try al.alloc(model.Key, q.keys.len);
            const sizes = try al.alloc(model.Key, q.keys.len);
            const places = try al.alloc(model.Key, q.keys.len);
            for (q.keys, turns, sizes, places) |k, *t, *z, *p| {
                t.* = .{ .time = k.time, .v = k.pose.turn };
                z.* = .{ .time = k.time, .v = k.pose.size ++ [1]f32{0} };
                p.* = .{ .time = k.time, .v = k.pose.place ++ [1]f32{0} };
            }
            try m.animations.append(al, .{ .node = @intCast(m.nodes.items.len - 1), .rotation = turns, .scale = sizes, .position = places, .matrix = &.{} });
        }
    }
    return m;
}

fn matrix(x: *const motion.Matrix) @TypeOf(identity) {
    var o = identity;
    for (0..4) |i| o[i] = x[i];
    return o;
}

// Old models have texture names in code page 1251
var read_file: @FieldType(bz.system.System, "read") = undefined;

pub fn findOldNames(sys: *bz.system.System) void {
    read_file = sys.read;
    sys.read = read;
}

pub const inside = "inside the model ";
pub var images: []const scene.Image = &.{};

fn read(ctx: *anyopaque, a: std.mem.Allocator, name: []const u8) ?[]u8 {
    if (images.len > 0 and std.mem.startsWith(u8, name, inside)) {
        for (images) |q| if (std.mem.eql(u8, q.name, scene.baseName(name))) return a.dupe(u8, q.data) catch null;
        return null; // The engine then looks beside the model
    }
    if (std.unicode.utf8ValidateSlice(name)) return read_file(ctx, a, name);
    var b: [2048]u8 = undefined;
    for (0..3) |k| if (modern(&b, name, k)) |n| if (read_file(ctx, a, n)) |got| return got;
    return read_file(ctx, a, name);
}

pub fn modern(b: []u8, name: []const u8, guess: usize) ?[]const u8 {
    const i = name.len - scene.baseName(name).len;
    return utf8Of(b, name[0..i], name[i..], ([3]*const fn (u8) u21{ windowsRussian, dosRussian, western })[guess]);
}

fn utf8Of(b: []u8, folder: []const u8, name: []const u8, page: *const fn (u8) u21) ?[]const u8 {
    if (folder.len + name.len * 3 > b.len) return null;
    @memcpy(b[0..folder.len], folder);
    var n = folder.len;
    for (name) |c| n += std.unicode.utf8Encode(page(c), b[n..]) catch return null;
    return b[0..n];
}

fn western(c: u8) u21 {
    return c;
}
fn windowsRussian(c: u8) u21 {
    return switch (c) {
        0xC0...0xFF => 0x410 + @as(u21, c - 0xC0),
        0xA8 => 0x401,
        0xB8 => 0x451,
        0xA5 => 0x490,
        0xB4 => 0x491,
        0xAA => 0x404,
        0xBA => 0x454,
        0xAF => 0x407,
        0xBF => 0x457,
        0xB2 => 0x406,
        0xB3 => 0x456,
        0xB9 => 0x2116,
        else => c,
    };
}
fn dosRussian(c: u8) u21 {
    return switch (c) {
        0x80...0xAF => 0x410 + @as(u21, c - 0x80),
        0xE0...0xEF => 0x440 + @as(u21, c - 0xE0),
        0xF0 => 0x401,
        0xF1 => 0x451,
        else => c,
    };
}
