// glTF: Y up, Z toward the viewer, counterclockwise triangles,
// linear colors
const std = @import("std");
const scene = @import("scene.zig");
const motion = @import("motion.zig");
const files = @import("files.zig");
const Disk = files.Disk;
const File = files.File;
const Scene = scene.Scene;
const Matrix = motion.Matrix;
const Value = std.json.Value;
const A = std.mem.Allocator;

pub const Error = error{ Broken, Missing, Packed, NoMesh, OutOfMemory };
const second = 4800; // time units, as in .x files

pub fn isBinary(b: []const u8) bool {
    return b.len >= 20 and std.mem.eql(u8, b[0..4], "glTF");
}
pub fn isText(b: []const u8) bool {
    const t = std.mem.trimLeft(u8, b[0..@min(b.len, 400)], "\xEF\xBB\xBF \t\r\n");
    return t.len > 0 and t[0] == '{' and std.mem.indexOf(u8, b, "\"asset\"") != null;
}

// JSON

fn get(v: Value, key: []const u8) ?Value {
    return if (v == .object) v.object.get(key) else null;
}
fn deep(v: Value, keys: []const []const u8) ?Value {
    var o = v;
    for (keys) |k| o = get(o, k) orelse return null;
    return o;
}
fn list(v: Value, key: []const u8) []const Value {
    const q = get(v, key) orelse return &.{};
    return if (q == .array) q.array.items else &.{};
}
fn whole(v: ?Value) ?usize {
    return switch (v orelse return null) {
        .integer => |i| if (i >= 0 and i < 1 << 31) @intCast(i) else null,
        .float => |f| if (f >= 0 and f < 1 << 31 and f == @trunc(f)) @intFromFloat(f) else null,
        else => null,
    };
}
fn number(v: ?Value, other: f32) f32 {
    const f: f32 = switch (v orelse return other) {
        .integer => |i| @floatFromInt(i),
        .float => |x| @floatCast(x),
        else => return other,
    };
    return if (std.math.isFinite(f)) f else other;
}
fn numbers(v: ?Value, comptime n: usize, other: [n]f32) [n]f32 {
    const q = v orelse return other;
    if (q != .array or q.array.items.len < n) return other;
    var o: [n]f32 = undefined;
    for (&o, q.array.items[0..n], other) |*x, y, z| x.* = number(y, z);
    return o;
}
fn string(v: ?Value) []const u8 {
    const q = v orelse return "";
    return if (q == .string) q.string else "";
}

// READING

pub fn read(al: A, b: []const u8, disk: ?Disk) Error!Scene {
    var s = Scene.init(al);
    errdefer s.deinit();
    var arena = std.heap.ArenaAllocator.init(al);
    defer arena.deinit();
    const t = arena.allocator();
    var text = b;
    var bin: ?[]const u8 = null;
    if (isBinary(b)) {
        if (std.mem.readInt(u32, b[4..8], .little) != 2) return error.Broken;
        text = "";
        var at: usize = 12;
        while (at + 8 <= b.len) {
            const n = std.mem.readInt(u32, b[at..][0..4], .little);
            const body = b[at + 8 ..][0..@min(n, b.len - at - 8)];
            const kind = b[at + 4 ..][0..4];
            if (std.mem.eql(u8, kind, "JSON") and text.len == 0) text = body;
            if (std.mem.eql(u8, kind, "BIN\x00") and bin == null) bin = body;
            at += 8 + body.len + (4 - body.len % 4) % 4;
        }
    }
    text = std.mem.trim(u8, text, "\xEF\xBB\xBF \t\r\n\x00");
    const root = std.json.parseFromSliceLeaky(Value, t, text, .{ .duplicate_field_behavior = .use_last }) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.Broken;
    var r: Reader = .{ .s = &s, .a = s.arena.allocator(), .t = t, .root = root, .bin = bin, .disk = disk };
    s.rate = second;
    try r.all();
    if (s.meshes.items.len == 0) return error.NoMesh;
    if (s.length() == 0) s.rate = 30;
    return s;
}

const Look = struct { material: u32, set: usize = 0, at: [2]f32 = .{ 0, 0 }, scale: [2]f32 = .{ 1, 1 }, turn: f32 = 0 };

const Track = struct {
    times: []const f32,
    values: []const [4]f32,
    kind: enum { straight, step, cubic },

    fn at(k: *const Track, time: f32, turns: bool) [4]f32 {
        const n = k.times.len;
        const each: usize = if (k.kind == .cubic) 3 else 1;
        const mid: usize = if (k.kind == .cubic) 1 else 0;
        var lo: usize = 0;
        var hi = n;
        while (hi - lo > 1) {
            const m = (lo + hi) / 2;
            if (k.times[m] <= time) lo = m else hi = m;
        }
        const p = k.values[lo * each + mid];
        if (lo + 1 >= n or time <= k.times[lo]) return p;
        const q = k.values[(lo + 1) * each + mid];
        const long = k.times[lo + 1] - k.times[lo];
        const u = (time - k.times[lo]) / long;
        var o: [4]f32 = undefined;
        switch (k.kind) {
            .step => return p,
            .straight => {
                if (turns) return motion.slerp(p, q, u);
                for (&o, p, q) |*v, x, y| v.* = x + (y - x) * u;
            },
            .cubic => {
                const from = k.values[lo * 3 + 2];
                const to = k.values[(lo + 1) * 3];
                const uu = u * u;
                const uuu = uu * u;
                // Slopes are per second:
                const l = long / second;
                for (&o, p, q, from, to) |*v, x, y, f, g| v.* = (2 * uuu - 3 * uu + 1) * x + l * (uuu - 2 * uu + u) * f + (3 * uu - 2 * uuu) * y + l * (uuu - uu) * g;
            },
        }
        return if (turns) motion.normal(o) else o;
    }
};

const Node = struct {
    parent: ?u32 = null,
    matrix: ?Matrix = null,
    turn: [4]f32 = .{ 0, 0, 0, 1 }, // x, y, z, w
    size: [3]f32 = .{ 1, 1, 1 },
    place: [3]f32 = .{ 0, 0, 0 },
    here: Matrix = motion.one,
    seen: bool = false,
    joint: bool = false,
    turns: ?Track = null,
    sizes: ?Track = null,
    places: ?Track = null,

    fn local(n: *const Node, time: ?f32) Matrix {
        var q = n.turn;
        var z = n.size;
        var p = n.place;
        if (time) |x| {
            if (n.turns) |*k| q = k.at(x, true);
            if (n.sizes) |*k| z = k.at(x, false)[0..3].*;
            if (n.places) |*k| p = k.at(x, false)[0..3].*;
        }
        if (n.matrix) |m| if (time == null or !n.moves()) return m;
        const u = motion.normal(q);
        // glTF quaternions turn the opposite way to row vectors:
        return (motion.Pose{ .turn = .{ u[3], -u[0], -u[1], -u[2] }, .size = z, .place = p }).matrix();
    }
    fn moves(n: *const Node) bool {
        return n.turns != null or n.sizes != null or n.places != null;
    }
};

fn mirror(m: *const Matrix) Matrix {
    var o = m.*;
    for (0..4) |i| {
        o[i][2] = -o[i][2];
        o[2][i] = -o[2][i];
    }
    return o;
}

const Reader = struct {
    s: *Scene,
    a: A,
    t: A,
    root: Value,
    bin: ?[]const u8,
    disk: ?Disk,
    buffers: std.AutoHashMapUnmanaged(usize, []const u8) = .empty,
    images: std.AutoHashMapUnmanaged(usize, []const u8) = .empty,
    looks: []Look = &.{},
    nodes: []Node = &.{},
    asked: usize = 0,

    fn all(r: *Reader) Error!void {
        for (list(r.root, "extensionsRequired")) |v| for ([_][]const u8{ "KHR_draco_mesh_compression", "EXT_meshopt_compression", "KHR_meshopt_compression" }) |k| {
            if (std.mem.eql(u8, string(v), k)) return error.Packed;
        };
        const materials = list(r.root, "materials");
        r.looks = try r.t.alloc(Look, materials.len);
        for (materials, r.looks) |m, *o| o.* = try r.material(m);

        const from = list(r.root, "nodes");
        r.nodes = try r.t.alloc(Node, from.len);
        for (from, r.nodes) |v, *n| {
            n.* = .{ .turn = numbers(get(v, "rotation"), 4, .{ 0, 0, 0, 1 }), .size = numbers(get(v, "scale"), 3, .{ 1, 1, 1 }), .place = numbers(get(v, "translation"), 3, .{ 0, 0, 0 }) };
            if (get(v, "matrix")) |m| {
                const q = numbers(m, 16, @as([16]f32, @bitCast(motion.one)));
                n.matrix = @bitCast(q);
            }
        }
        var order: std.ArrayListUnmanaged(u32) = .empty;
        const scenes = list(r.root, "scenes");
        if (scenes.len > 0) {
            for (list(scenes[@min(whole(get(r.root, "scene")) orelse 0, scenes.len - 1)], "nodes")) |v| try r.enter(&order, v, null);
        } else {
            const below = try r.t.alloc(bool, from.len);
            @memset(below, false);
            for (from) |v| for (list(v, "children")) |c| if (whole(c)) |i| {
                if (i < below.len) below[i] = true;
            };
            for (below, 0..) |x, i| if (!x) try r.enter(&order, .{ .integer = @intCast(i) }, null);
        }
        var next: usize = 0;
        while (next < order.items.len) : (next += 1) {
            const i = order.items[next];
            const n = &r.nodes[i];
            n.here = n.local(null);
            if (n.parent) |p| n.here = motion.mul(&n.here, &r.nodes[p].here);
            for (list(from[i], "children")) |c| try r.enter(&order, c, i);
        }

        for (list(r.root, "skins")) |k| for (list(k, "joints")) |j| if (whole(j)) |i| {
            if (i < r.nodes.len) r.nodes[i].joint = true;
        };
        try r.animations();
        for (order.items) |i| {
            const v = from[i];
            if (get(v, "camera") != null or deep(v, &.{ "extensions", "KHR_lights_punctual" }) != null) r.s.others = true;
            if (whole(get(v, "mesh"))) |m| try r.mesh(i, v, m);
        }
    }
    fn enter(r: *Reader, order: *std.ArrayListUnmanaged(u32), v: Value, parent: ?u32) !void {
        const i = whole(v) orelse return;
        if (i >= r.nodes.len or r.nodes[i].seen) return;
        r.nodes[i].seen = true;
        r.nodes[i].parent = parent;
        try order.append(r.t, @intCast(i));
    }

    // NUMBERS

    fn buffer(r: *Reader, i: usize) Error![]const u8 {
        if (r.buffers.get(i)) |b| return b;
        const all_ = list(r.root, "buffers");
        if (i >= all_.len) return error.Broken;
        const uri = string(get(all_[i], "uri"));
        const b: []const u8 = if (uri.len == 0) (if (i == 0) r.bin else null) orelse return error.Missing else if (try r.inside(uri)) |b| b else blk: {
            const name = try files.unescape(r.a, uri);
            const b = Disk.read(r.disk, r.t, name) orelse return error.Missing;
            try r.s.beside.append(r.a, .{ .name = name, .texture = false });
            break :blk b;
        };
        try r.buffers.put(r.t, i, b);
        return b;
    }
    fn inside(r: *Reader, uri: []const u8) Error!?[]const u8 {
        if (!std.ascii.startsWithIgnoreCase(uri, "data:")) return null;
        const comma = std.mem.indexOfScalar(u8, uri, ',') orelse return error.Broken;
        const body = std.mem.trimRight(u8, uri[comma + 1 ..], "=");
        if (!std.mem.endsWith(u8, uri[0..comma], ";base64")) return try files.unescape(r.a, body);
        const d = std.base64.standard_no_pad.Decoder;
        const o = try r.a.alloc(u8, d.calcSizeForSlice(body) catch return error.Broken);
        d.decode(o, body) catch return error.Broken;
        return o;
    }
    const View = struct { b: []const u8, stride: usize };
    fn bufferView(r: *Reader, i: usize) Error!View {
        const all_ = list(r.root, "bufferViews");
        if (i >= all_.len) return error.Broken;
        const v = all_[i];
        if (deep(v, &.{ "extensions", "EXT_meshopt_compression" }) != null) return error.Packed;
        const b = try r.buffer(whole(get(v, "buffer")) orelse return error.Broken);
        const at = whole(get(v, "byteOffset")) orelse 0;
        const n = whole(get(v, "byteLength")) orelse return error.Broken;
        if (at > b.len or n > b.len - at) return error.Broken;
        return .{ .b = b[at..][0..n], .stride = whole(get(v, "byteStride")) orelse 0 };
    }

    const Numbers = struct {
        b: []const u8 = "", // missing: all zeros
        stride: usize = 0,
        n: usize,
        each: usize,
        kind: usize,
        size: usize,
        normalized: bool = false,

        fn float(x: *const Numbers, i: usize, j: usize) f32 {
            if (x.b.len == 0 or j >= x.each) return 0;
            const p = x.b[i * x.stride + j * x.size ..];
            const v: f32 = switch (x.kind) {
                5120 => return x.share(i8, p),
                5121 => return x.share(u8, p),
                5122 => return x.share(i16, p),
                5123 => return x.share(u16, p),
                5125 => @floatFromInt(std.mem.readInt(u32, p[0..4], .little)),
                else => @bitCast(std.mem.readInt(u32, p[0..4], .little)),
            };
            return if (std.math.isFinite(v)) v else 0;
        }
        fn share(x: *const Numbers, comptime T: type, p: []const u8) f32 {
            const v: f32 = @floatFromInt(std.mem.readInt(T, p[0..@sizeOf(T)], .little));
            return if (x.normalized) @max(-1, v / std.math.maxInt(T)) else v;
        }
        fn int(x: *const Numbers, i: usize) u32 {
            if (x.b.len == 0) return 0;
            const p = x.b[i * x.stride ..];
            return switch (x.kind) {
                5121 => p[0],
                5123 => std.mem.readInt(u16, p[0..2], .little),
                5125 => std.mem.readInt(u32, p[0..4], .little),
                else => 0,
            };
        }
    };
    fn sizeOf(kind: usize) ?usize {
        return switch (kind) {
            5120, 5121 => 1,
            5122, 5123 => 2,
            5125, 5126 => 4,
            else => null,
        };
    }
    fn part(r: *Reader, view: usize, at: usize, n: usize, each: usize, kind: usize, normalized: bool) Error!Numbers {
        const size = sizeOf(kind) orelse return error.Broken;
        const v = try r.bufferView(view);
        const stride = if (v.stride > 0) v.stride else size * each;
        if (n > 0 and (at > v.b.len or n > v.b.len or @as(u64, n - 1) * stride + size * each > v.b.len - at)) return error.Broken;
        return .{ .b = v.b[if (n > 0) at else 0..], .stride = stride, .n = n, .each = each, .kind = kind, .size = size, .normalized = normalized };
    }
    fn accessor(r: *Reader, i: usize) Error!struct { Numbers, Value } {
        const all_ = list(r.root, "accessors");
        if (i >= all_.len) return error.Broken;
        const v = all_[i];
        const n = whole(get(v, "count")) orelse return error.Broken;
        const kind = whole(get(v, "componentType")) orelse return error.Broken;
        const name = string(get(v, "type"));
        const each: usize = for ([_]struct { []const u8, usize }{ .{ "SCALAR", 1 }, .{ "VEC2", 2 }, .{ "VEC3", 3 }, .{ "VEC4", 4 }, .{ "MAT2", 4 }, .{ "MAT3", 9 }, .{ "MAT4", 16 } }) |k| {
            if (std.mem.eql(u8, k[0], name)) break k[1];
        } else return error.Broken;
        const normalized = if (get(v, "normalized")) |q| q == .bool and q.bool else false;
        if (whole(get(v, "bufferView"))) |view| return .{ try r.part(view, whole(get(v, "byteOffset")) orelse 0, n, each, kind, normalized), v };
        if (n > 1 << 24) return error.Broken;
        return .{ .{ .n = n, .each = each, .kind = kind, .size = sizeOf(kind) orelse return error.Broken, .normalized = normalized }, v };
    }
    fn floats(r: *Reader, i: usize, comptime each: usize) Error![][each]f32 {
        const x, const v = try r.accessor(i);
        const o = try r.t.alloc([each]f32, x.n);
        for (o, 0..) |*q, k| for (q, 0..) |*c, j| {
            c.* = x.float(k, j);
        };
        if (get(v, "sparse")) |q| {
            const n = whole(get(q, "count")) orelse return error.Broken;
            const where = get(q, "indices") orelse return error.Broken;
            const what = get(q, "values") orelse return error.Broken;
            const p = try r.part(whole(get(where, "bufferView")) orelse return error.Broken, whole(get(where, "byteOffset")) orelse 0, n, 1, whole(get(where, "componentType")) orelse return error.Broken, false);
            const w = try r.part(whole(get(what, "bufferView")) orelse return error.Broken, whole(get(what, "byteOffset")) orelse 0, n, x.each, x.kind, x.normalized);
            for (0..n) |k| {
                const to = p.int(k);
                if (to < o.len) for (&o[to], 0..) |*c, j| {
                    c.* = w.float(k, j);
                };
            }
        }
        return o;
    }

    // LOOKS

    fn material(r: *Reader, v: Value) Error!Look {
        var m: scene.Material = .{ .name = try r.a.dupe(u8, string(get(v, "name"))) };
        const pbr = get(v, "pbrMetallicRoughness") orelse Value{ .null = {} };
        var base = numbers(get(pbr, "baseColorFactor"), 4, .{ 1, 1, 1, 1 });
        var map = get(pbr, "baseColorTexture");
        var rough = std.math.clamp(number(get(pbr, "roughnessFactor"), 1), 0, 1);
        const metal = std.math.clamp(number(get(pbr, "metallicFactor"), 1), 0, 1);
        const old = deep(v, &.{ "extensions", "KHR_materials_pbrSpecularGlossiness" });
        if (old) |q| {
            base = numbers(get(q, "diffuseFactor"), 4, .{ 1, 1, 1, 1 });
            map = get(q, "diffuseTexture");
            rough = 1 - std.math.clamp(number(get(q, "glossinessFactor"), 1), 0, 1);
        }
        for (m.diffuse[0..3], base[0..3]) |*o, c| o.* = seen(c);
        m.diffuse[3] = if (std.mem.eql(u8, string(get(v, "alphaMode")), "BLEND")) std.math.clamp(base[3], 0, 1) else 1;
        for (&m.emissive, numbers(get(v, "emissiveFactor"), 3, .{ 0, 0, 0 })) |*o, c| o.* = seen(c);
        if (rough < 0.95) {
            m.power = std.math.clamp(2 / @max(1e-3, rough * rough * rough * rough) - 2, 1, 128);
            for (&m.specular, m.diffuse[0..3]) |*o, c| o.* = (1 - rough) * (1 - metal + metal * c);
        }
        for ([_][]const u8{ "normalTexture", "occlusionTexture", "emissiveTexture" }) |k| r.s.maps = r.s.maps or get(v, k) != null;
        r.s.maps = r.s.maps or get(pbr, "metallicRoughnessTexture") != null;

        var o: Look = .{ .material = 0 };
        if (map) |q| {
            o.set = whole(get(q, "texCoord")) orelse 0;
            if (deep(q, &.{ "extensions", "KHR_texture_transform" })) |x| {
                o.at = numbers(get(x, "offset"), 2, .{ 0, 0 });
                o.scale = numbers(get(x, "scale"), 2, .{ 1, 1 });
                o.turn = number(get(x, "rotation"), 0);
                o.set = whole(get(x, "texCoord")) orelse o.set;
            }
            if (whole(get(q, "index"))) |i| m.texture = try r.texture(i);
        }
        try r.s.materials.append(r.a, m);
        o.material = @intCast(r.s.materials.items.len - 1);
        return o;
    }
    fn texture(r: *Reader, i: usize) Error![]const u8 {
        const all_ = list(r.root, "textures");
        if (i >= all_.len) return "";
        const k = whole(get(all_[i], "source")) orelse return "";
        if (r.images.get(k)) |n| return n;
        const images = list(r.root, "images");
        if (k >= images.len) return "";
        const v = images[k];
        const uri = string(get(v, "uri"));
        const own = string(get(v, "name"));
        const data = if (whole(get(v, "bufferView"))) |x| (try r.bufferView(x)).b else (try r.inside(uri)) orelse {
            const n = try files.texture(r.s, r.disk, try files.unescape(r.t, uri));
            try r.images.put(r.t, k, n);
            return n;
        };
        const ending = files.kind(data) orelse "";
        const name = if (std.ascii.endsWithIgnoreCase(own, ending)) own else try std.mem.concat(r.t, u8, &.{ if (own.len > 0) own else if (r.disk) |d| d.stem else "texture", ending });
        const n = try files.image(r.s, name, "", try r.a.dupe(u8, data));
        try r.images.put(r.t, k, n);
        return n;
    }

    // MESHES

    fn mesh(r: *Reader, at: u32, node: Value, which: usize) Error!void {
        const all_ = list(r.root, "meshes");
        if (which >= all_.len) return error.Broken;
        const from = all_[which];
        const n = &r.nodes[at];
        const skin = try r.bones(node);
        var to = n.here;
        for (&to) |*row| row[2] = -row[2];
        const same = [4][4]f32{ .{ 1, 0, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 0, -1, 0 }, .{ 0, 0, 0, 1 } };
        if (skin != null) to = same;
        const weights = if (get(node, "weights") != null) list(node, "weights") else list(from, "weights");

        var points: std.ArrayListUnmanaged([3]f32) = .empty;
        var uvs: std.ArrayListUnmanaged([2]f32) = .empty;
        var faces: std.ArrayListUnmanaged(scene.Face) = .empty;
        var textured = false;
        for (list(from, "primitives")) |p| {
            const mode = whole(get(p, "mode")) orelse 4;
            if (mode < 4 or mode > 6) continue;
            const has = get(p, "attributes") orelse continue;
            if (deep(p, &.{ "extensions", "KHR_draco_mesh_compression" }) != null) if (whole(get(has, "POSITION"))) |i| {
                const q = list(r.root, "accessors");
                if (i < q.len and get(q[i], "bufferView") == null) return error.Packed;
            };
            const own = try r.floats(whole(get(has, "POSITION")) orelse continue, 3);
            for (list(p, "targets"), 0..) |x, i| {
                r.s.morphs = r.s.morphs or r.morphs(at);
                const by = if (i < weights.len) number(weights[i], 0) else 0;
                if (by == 0) continue;
                const d = try r.floats(whole(get(x, "POSITION")) orelse continue, 3);
                for (own[0..@min(own.len, d.len)], d[0..@min(own.len, d.len)]) |*v, w| for (v, w) |*c, e| {
                    c.* += e * by;
                };
            }
            const normals: ?[][3]f32 = if (whole(get(has, "NORMAL"))) |i| try r.floats(i, 3) else null;
            if (get(has, "COLOR_0") != null) r.s.colored = true;
            const look: ?Look = if (whole(get(p, "material"))) |i| (if (i < r.looks.len) r.looks[i] else null) else null;

            const first = points.items.len;
            if (skin) |k| try r.bend(k, has, own, normals);
            for (own) |v| try points.append(r.a, clean(motion.point(v, &to)));
            var name: [24]u8 = undefined;
            const set = std.fmt.bufPrint(&name, "TEXCOORD_{d}", .{if (look) |l| l.set else 0}) catch unreachable;
            const uv: [][2]f32 = if (whole(get(has, set))) |i| try r.floats(i, 2) else &.{};
            textured = textured or uv.len > 0;
            for (0..own.len) |i| try uvs.append(r.a, if (i < uv.len) moved(uv[i], look) else .{ 0, 0 });

            const x = to[0][0..3].*;
            const y = to[1][0..3].*;
            const z = to[2][0..3].*;
            // Mirrored space flips the winding:
            const mirrored = scene.dot(scene.cross(x, y), z) < 0;
            const turn = [3][3]f32{ scene.cross(y, z), scene.cross(z, x), scene.cross(x, y) };
            const index: ?Numbers = if (whole(get(p, "indices"))) |i| (try r.accessor(i))[0] else null;
            const count = if (index) |q| q.n else own.len;
            const triangles = if (mode == 4) count / 3 else count -| 2;
            for (0..triangles) |i| {
                var k: [3]usize = switch (mode) {
                    4 => .{ i * 3, i * 3 + 1, i * 3 + 2 },
                    5 => if (i % 2 == 0) .{ i, i + 1, i + 2 } else .{ i + 1, i, i + 2 },
                    else => .{ 0, i + 1, i + 2 },
                };
                if (index) |*q| for (&k) |*v| {
                    v.* = q.int(v.*);
                };
                if (@max(k[0], k[1], k[2]) >= own.len) {
                    r.s.broken += 1;
                    continue;
                }
                if (mirrored) std.mem.swap(usize, &k[1], &k[2]);
                var f: scene.Face = .{ .v = undefined, .n = undefined, .material = if (look) |l| l.material else null };
                for (&f.v, k) |*v, q| v.* = @intCast(first + q);
                const flat = scene.unit(scene.across(.{ points.items[f.v[0]], points.items[f.v[1]], points.items[f.v[2]] }));
                for (&f.n, k) |*o, q| {
                    o.* = flat;
                    const e = if (normals) |w| (if (q < w.len) w[q] else continue) else continue;
                    var w: [3]f32 = undefined;
                    for (&w, 0..) |*c, j| c.* = e[0] * turn[0][j] + e[1] * turn[1][j] + e[2] * turn[2][j];
                    if (mirrored) w = .{ -w[0], -w[1], -w[2] };
                    w = scene.unit(w);
                    if (scene.dot(w, w) > 0) o.* = w;
                }
                try faces.append(r.a, f);
            }
        }
        if (faces.items.len == 0) return;
        const name = if (string(get(node, "name")).len > 0) string(get(node, "name")) else string(get(from, "name"));
        try r.s.meshes.append(r.a, .{ .name = try r.a.dupe(u8, name), .points = points.items, .uvs = if (textured) uvs.items else &.{}, .faces = faces.items });
        if (skin != null) return;

        var times: std.ArrayListUnmanaged(f32) = .empty;
        var movers: usize = 0;
        var up: ?u32 = at;
        while (up) |i| : (up = r.nodes[i].parent) {
            const q = &r.nodes[i];
            if (q.moves()) movers += 1;
            for ([3]?Track{ q.turns, q.sizes, q.places }) |k0| if (k0) |k| for (k.times, 0..) |x, j| {
                try times.append(r.t, x);
                if (j == 0) continue;
                const before = k.times[j - 1];
                switch (k.kind) {
                    .straight => {},
                    .step => try times.append(r.t, @max(before, x - 1)),
                    .cubic => {
                        movers += 1;
                        for ([3]f32{ 0.25, 0.5, 0.75 }) |u| try times.append(r.t, before + (x - before) * u);
                    },
                }
            };
        }
        const rest = mirror(&n.here);
        try motion.follow(r.t, r.a, &r.s.meshes.items[r.s.meshes.items.len - 1], &rest, r, at, times.items, movers > 1);
    }
    fn moved(uv: [2]f32, look: ?Look) [2]f32 {
        const l = look orelse return uv;
        const p = [2]f32{ uv[0] * l.scale[0], uv[1] * l.scale[1] };
        const c = @cos(l.turn);
        const s = @sin(l.turn);
        return .{ p[0] * c + p[1] * s + l.at[0], p[1] * c - p[0] * s + l.at[1] };
    }

    pub fn pose(r: *Reader, node: u32, time: f32) Error!?motion.Pose {
        r.asked += 1;
        var m = r.nodes[node].local(time);
        var up = r.nodes[node].parent;
        while (up) |i| : (up = r.nodes[i].parent) m = motion.mul(&m, &r.nodes[i].local(time));
        m = mirror(&m);
        return if (motion.finite(&m)) .of(&m) else null;
    }
    pub fn full(r: *const Reader) bool {
        return r.asked > 1000000;
    }

    // BONES: only the rest pose is shown

    fn bones(r: *Reader, node: Value) Error!?[]Matrix {
        const i = whole(get(node, "skin")) orelse return null;
        const all_ = list(r.root, "skins");
        if (i >= all_.len) return null;
        const joints = list(all_[i], "joints");
        const back: [][16]f32 = if (whole(get(all_[i], "inverseBindMatrices"))) |k| try r.floats(k, 16) else &.{};
        const o = try r.t.alloc(Matrix, joints.len);
        for (joints, o, 0..) |j, *m, k| {
            const q = whole(j) orelse return error.Broken;
            if (q >= r.nodes.len) return error.Broken;
            m.* = r.nodes[q].here;
            if (k < back.len) m.* = motion.mul(&@as(Matrix, @bitCast(back[k])), m);
        }
        r.s.skinned = true;
        return if (o.len > 0) o else null;
    }
    fn bend(r: *Reader, m: []const Matrix, has: Value, points: [][3]f32, normals: ?[][3]f32) Error!void {
        const sum = try r.t.alloc(Matrix, points.len);
        @memset(sum, @splat(@splat(0)));
        for ([2][2][]const u8{ .{ "JOINTS_0", "WEIGHTS_0" }, .{ "JOINTS_1", "WEIGHTS_1" } }) |k| {
            const j = try r.floats(whole(get(has, k[0])) orelse continue, 4);
            const w = try r.floats(whole(get(has, k[1])) orelse continue, 4);
            if (j.len < points.len or w.len < points.len) return error.Broken;
            for (sum, j[0..points.len], w[0..points.len]) |*o, x, y| for (x, y) |b, by| {
                if (by == 0 or b < 0 or b >= @as(f32, @floatFromInt(m.len))) continue;
                const from = &m[@intFromFloat(b)];
                for (o, from) |*p, q| for (p, q) |*u, v| {
                    u.* += v * by;
                };
            };
        }
        for (points, sum, 0..) |*p, *o, i| {
            if (o[3][3] == 0) continue;
            p.* = motion.point(p.*, o);
            if (normals) |n| if (i < n.len) {
                n[i] = motion.direction(n[i], o);
            };
        }
    }

    // MOTION

    fn morphs(r: *Reader, node: u32) bool {
        for (list(r.root, "animations")) |v| for (list(v, "channels")) |c| {
            if (std.mem.eql(u8, string(deep(c, &.{ "target", "path" })), "weights") and whole(deep(c, &.{ "target", "node" })) == node) return true;
        };
        return false;
    }
    fn animations(r: *Reader) Error!void {
        for (list(r.root, "animations")) |v| {
            const channels = list(v, "channels");
            const samplers = list(v, "samplers");
            const free = for (channels) |c| {
                const n = r.target(c) orelse continue;
                if (n[1].* != null) break false;
            } else true;
            if (!free) {
                r.s.more = true;
                continue;
            }
            for (channels) |c| {
                const n, const to = r.target(c) orelse continue;
                if (n.joint) r.s.bent = true;
                const k = whole(get(c, "sampler")) orelse continue;
                if (k >= samplers.len) return error.Broken;
                to.* = try r.track(samplers[k]);
            }
        }
    }
    fn target(r: *Reader, c: Value) ?struct { *Node, *?Track } {
        const q = get(c, "target") orelse return null;
        const i = whole(get(q, "node")) orelse return null;
        if (i >= r.nodes.len) return null;
        const n = &r.nodes[i];
        const path = string(get(q, "path"));
        if (std.mem.eql(u8, path, "rotation")) return .{ n, &n.turns };
        if (std.mem.eql(u8, path, "scale")) return .{ n, &n.sizes };
        if (std.mem.eql(u8, path, "translation")) return .{ n, &n.places };
        return null;
    }
    fn track(r: *Reader, v: Value) Error!?Track {
        const times = try r.floats(whole(get(v, "input")) orelse return error.Broken, 1);
        const values = try r.floats(whole(get(v, "output")) orelse return error.Broken, 4);
        const how = string(get(v, "interpolation"));
        const cubic = std.mem.eql(u8, how, "CUBICSPLINE");
        if (times.len == 0) return null;
        if (values.len < times.len * @as(usize, if (cubic) 3 else 1)) return error.Broken;
        const o = try r.t.alloc(f32, times.len);
        for (o, times, 0..) |*x, y, i| {
            x.* = y[0] * second;
            if (i > 0 and !(x.* > o[i - 1])) return error.Broken;
        }
        return .{ .times = o, .values = values, .kind = if (cubic) .cubic else if (std.mem.eql(u8, how, "STEP")) .step else .straight };
    }
};

fn clean(p: [3]f32) [3]f32 {
    var o = p;
    for (&o) |*v| if (!std.math.isFinite(v.*)) {
        v.* = 0;
    };
    return o;
}
// Linear to sRGB and back
fn seen(v0: f32) f32 {
    const v = std.math.clamp(v0, 0, 1);
    return if (v <= 0.0031308) v * 12.92 else 1.055 * std.math.pow(f32, v, 1.0 / 2.4) - 0.055;
}
fn linear(v0: f32) f32 {
    const v = std.math.clamp(if (std.math.isFinite(v0)) v0 else 0, 0, 1);
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
}

// WRITING

pub fn write(a: A, s: *const Scene, stem: []const u8, disk: ?Disk, one_file: bool, missing: *usize) error{OutOfMemory}![]File {
    var w: Writer = .{ .a = a };
    var out: std.ArrayListUnmanaged(File) = .empty;
    const main = try std.mem.concat(a, u8, &.{ stem, if (one_file) ".glb" else ".gltf" });
    try out.append(a, .{ .name = main, .data = "" });

    // TEXTURES
    var textures: std.StringArrayHashMapUnmanaged(?usize) = .empty;
    var images: std.ArrayListUnmanaged(u8) = .empty;
    var n_images: usize = 0;
    var names: scene.Names = .{ .a = a };
    for (s.materials.items) |m| if (m.texture.len > 0) {
        const e = try textures.getOrPut(a, m.texture);
        if (e.found_existing) continue;
        e.value_ptr.* = null;
        const b = files.bytes(a, s, disk, m.texture) orelse {
            missing.* += 1;
            continue;
        };
        var f = try files.common(a, m.texture, b) orelse {
            missing.* += 1;
            continue;
        };
        if (!try names.take(f.name)) {
            // a.bmp and a.png would both become a.png:
            const dot = std.mem.lastIndexOfScalar(u8, f.name, '.').?;
            var n: usize = 2;
            while (true) : (n += 1) {
                const other = try std.fmt.allocPrint(a, "{s}_{d}{s}", .{ f.name[0..dot], n, f.name[dot..] });
                if (!try names.take(other)) continue;
                f.name = other;
                break;
            }
        }
        const j = images.writer(a);
        try j.writeAll(if (n_images > 0) ",\n    {" else "\n    {");
        if (one_file) {
            const v = try w.view(f.data, null);
            try j.print("\"bufferView\": {d}, \"mimeType\": \"{s}\", \"name\": {s}}}", .{ v, if (std.mem.eql(u8, files.kind(f.data).?, ".png")) "image/png" else "image/jpeg", try quoted(a, f.name) });
        } else {
            try j.print("\"uri\": {s}}}", .{try quoted(a, try files.escape(a, f.name))});
            try out.append(a, f);
        }
        e.value_ptr.* = n_images;
        n_images += 1;
    };

    var materials: std.ArrayListUnmanaged(u8) = .empty;
    const bare = for (s.meshes.items) |m| {
        if (for (m.faces) |f| {
            if (f.material == null) break true;
        } else false) break true;
    } else false;
    for (s.materials.items, 0..) |m, i| try writeMaterial(a, materials.writer(a), m, i, textures.get(m.texture) orelse null);
    if (bare) try writeMaterial(a, materials.writer(a), .{ .name = "Default", .diffuse = .{ 0.8, 0.8, 0.8, 1 } }, s.materials.items.len, null);

    var nodes: std.ArrayListUnmanaged(u8) = .empty;
    var meshes: std.ArrayListUnmanaged(u8) = .empty;
    var channels: std.ArrayListUnmanaged(u8) = .empty;
    var samplers: std.ArrayListUnmanaged(u8) = .empty;
    var n_samplers: usize = 0;
    var n: usize = 0;
    for (s.meshes.items) |*m| {
        const name = try quoted(a, try files.modern(a, m.name));
        const body = try w.primitives(m, s.materials.items.len);
        if (body.len == 0) continue;
        try meshes.writer(a).print("{s}\n    {{\"name\": {s}, \"primitives\": [{s}]}}", .{ if (n > 0) "," else "", name, body });
        try nodes.writer(a).print("{s}\n    {{\"name\": {s}, \"mesh\": {d}", .{ if (n > 0) "," else "", name, n });
        if (m.keys.len > 0) {
            const p: motion.Pose = .of(&m.rest);
            const j = nodes.writer(a);
            try j.writeAll(", \"rotation\": ");
            try array(j, &turnOf(p.turn));
            try j.writeAll(", \"translation\": ");
            try array(j, &.{ p.place[0], p.place[1], -p.place[2] });
            try w.keys(m.keys, s.rate, n, channels.writer(a), samplers.writer(a), &n_samplers);
        }
        try nodes.appendSlice(a, "}");
        n += 1;
    }

    var text: std.ArrayListUnmanaged(u8) = .empty;
    const j = text.writer(a);
    try j.writeAll("{\n  \"asset\": {\"version\": \"2.0\", \"generator\": \"3Dvizor\"},\n  \"scene\": 0,\n  \"scenes\": [{\"nodes\": [");
    for (0..n) |i| try j.print("{s}{d}", .{ if (i > 0) ", " else "", i });
    try j.print("]}}],\n  \"nodes\": [{s}\n  ],\n  \"meshes\": [{s}\n  ]", .{ nodes.items, meshes.items });
    if (materials.items.len > 0) try j.print(",\n  \"materials\": [{s}\n  ]", .{materials.items});
    if (n_images > 0) {
        try j.writeAll(",\n  \"samplers\": [{\"magFilter\": 9729, \"minFilter\": 9987, \"wrapS\": 10497, \"wrapT\": 10497}],\n  \"textures\": [");
        for (0..n_images) |i| try j.print("{s}{{\"sampler\": 0, \"source\": {d}}}", .{ if (i > 0) ", " else "", i });
        try j.print("],\n  \"images\": [{s}\n  ]", .{images.items});
    }
    if (n_samplers > 0) try j.print(",\n  \"animations\": [{{\"name\": \"Animation\", \"channels\": [{s}\n  ], \"samplers\": [{s}\n  ]}}]", .{ channels.items, samplers.items });
    try j.print(",\n  \"accessors\": [{s}\n  ],\n  \"bufferViews\": [{s}\n  ],\n  \"buffers\": [{{", .{ w.accessors.items, w.views.items });
    if (!one_file) try j.print("\"uri\": {s}, ", .{try quoted(a, try std.mem.concat(a, u8, &.{ try files.escape(a, try files.modern(a, stem)), ".bin" }))});
    try j.print("\"byteLength\": {d}}}]\n}}\n", .{w.bin.items.len});

    if (!one_file) {
        out.items[0].data = text.items;
        try out.insert(a, 1, .{ .name = try std.mem.concat(a, u8, &.{ stem, ".bin" }), .data = w.bin.items });
        return out.items;
    }
    while (text.items.len % 4 != 0) try text.append(a, ' ');
    while (w.bin.items.len % 4 != 0) try w.bin.append(a, 0);
    var b: std.ArrayListUnmanaged(u8) = .empty;
    const o = b.writer(a);
    try o.writeAll("glTF");
    try o.writeInt(u32, 2, .little);
    try o.writeInt(u32, @intCast(28 + text.items.len + w.bin.items.len), .little);
    try o.writeInt(u32, @intCast(text.items.len), .little);
    try o.writeAll("JSON");
    try o.writeAll(text.items);
    try o.writeInt(u32, @intCast(w.bin.items.len), .little);
    try o.writeAll("BIN\x00");
    try o.writeAll(w.bin.items);
    out.items[0].data = b.items;
    return out.items;
}

fn quoted(a: A, s: []const u8) ![]const u8 {
    return std.json.stringifyAlloc(a, s, .{});
}
fn array(w: anytype, v: []const f32) !void {
    try w.writeAll("[");
    for (v, 0..) |x, i| try w.print("{s}{d}", .{ if (i > 0) ", " else "", if (x == 0 or !std.math.isFinite(x)) 0 else x });
    try w.writeAll("]");
}
// Row vector w, x, y, z to glTF x, y, z, w, with Z flipped
fn turnOf(q: [4]f32) [4]f32 {
    return .{ q[1], q[2], -q[3], q[0] };
}

fn writeMaterial(a: A, w: anytype, m: scene.Material, i: usize, texture: ?usize) !void {
    try w.print("{s}\n    {{\"name\": {s}, \"pbrMetallicRoughness\": {{\"baseColorFactor\": ", .{ if (i > 0) "," else "", try quoted(a, try files.modern(a, m.name)) });
    var c: [4]f32 = .{ 1, 1, 1, std.math.clamp(m.diffuse[3], 0, 1) };
    // White under a texture, since glTF multiplies them:
    if (m.texture.len == 0) for (c[0..3], m.diffuse[0..3]) |*o, v| {
        o.* = linear(v);
    };
    try array(w, &c);
    if (texture) |k| try w.print(", \"baseColorTexture\": {{\"index\": {d}}}", .{k});
    const shines = m.power > 0 and !std.meta.eql(m.specular, .{ 0, 0, 0 });
    const rough: f32 = if (shines) std.math.pow(f32, 2 / (@min(m.power, 1e4) + 2), 0.25) else 1;
    try w.print(", \"metallicFactor\": 0, \"roughnessFactor\": {d}}}", .{rough});
    if (!std.meta.eql(m.emissive, .{ 0, 0, 0 })) {
        try w.writeAll(", \"emissiveFactor\": ");
        try array(w, &.{ linear(m.emissive[0]), linear(m.emissive[1]), linear(m.emissive[2]) });
    }
    if (c[3] < 1) try w.writeAll(", \"alphaMode\": \"BLEND\"");
    try w.writeAll(", \"doubleSided\": true}");
}

const Writer = struct {
    a: A,
    bin: std.ArrayListUnmanaged(u8) = .empty,
    views: std.ArrayListUnmanaged(u8) = .empty,
    n_views: usize = 0,
    accessors: std.ArrayListUnmanaged(u8) = .empty,
    n_accessors: usize = 0,

    fn view(w: *Writer, b: []const u8, target: ?u32) !usize {
        while (w.bin.items.len % 4 != 0) try w.bin.append(w.a, 0);
        const j = w.views.writer(w.a);
        try j.print("{s}\n    {{\"buffer\": 0, \"byteOffset\": {d}, \"byteLength\": {d}", .{ if (w.n_views > 0) "," else "", w.bin.items.len, b.len });
        if (target) |t| try j.print(", \"target\": {d}", .{t});
        try j.writeAll("}");
        try w.bin.appendSlice(w.a, b);
        w.n_views += 1;
        return w.n_views - 1;
    }
    fn numbers_(w: *Writer, comptime n: usize, v: []const [n]f32, target: ?u32, bounds: bool) !usize {
        const b = try w.a.alloc(u8, v.len * n * 4);
        for (v, 0..) |q, i| for (q, 0..) |x, k| std.mem.writeInt(u32, b[(i * n + k) * 4 ..][0..4], @bitCast(x), .little);
        const at = try w.view(b, target);
        const j = w.accessors.writer(w.a);
        try j.print("{s}\n    {{\"bufferView\": {d}, \"componentType\": 5126, \"count\": {d}, \"type\": \"{s}\"", .{ if (w.n_accessors > 0) "," else "", at, v.len, if (n == 1) "SCALAR" else if (n == 2) "VEC2" else if (n == 3) "VEC3" else "VEC4" });
        if (bounds) {
            var lo = v[0];
            var hi = v[0];
            for (v) |q| for (&lo, &hi, q) |*l, *h, x| {
                l.* = @min(l.*, x);
                h.* = @max(h.*, x);
            };
            try j.writeAll(", \"min\": ");
            try array(j, &lo);
            try j.writeAll(", \"max\": ");
            try array(j, &hi);
        }
        try j.writeAll("}");
        w.n_accessors += 1;
        return w.n_accessors - 1;
    }

    fn primitives(w: *Writer, m: *const scene.Mesh, materials: usize) ![]const u8 {
        const a = w.a;
        const moves = m.keys.len > 0;
        const back = if (moves) motion.inverse(&m.rest) orelse motion.one else motion.one;
        var out: std.ArrayListUnmanaged(u8) = .empty;
        const counts = try a.alloc(usize, materials + 1);
        @memset(counts, 0);
        for (m.faces) |f| counts[f.material orelse materials] += 1;
        for (counts, 0..) |count, k| {
            if (count == 0) continue;
            const Corner = struct { v: u32, n: [3]u32 };
            var known: std.AutoArrayHashMapUnmanaged(Corner, void) = .empty;
            const index = try a.alloc(u32, count * 3);
            var i: usize = 0;
            for (m.faces) |f| {
                if ((f.material orelse materials) != k) continue;
                for ([3]usize{ 0, 2, 1 }) |c| {
                    var v = if (moves) scene.unit(motion.direction(f.n[c], &back)) else scene.unit(f.n[c]);
                    // Degenerate, but a normal is required:
                    if (!(scene.dot(v, v) > 0.5)) v = .{ 0, 1, 0 };
                    index[i] = @intCast((try known.getOrPut(a, .{ .v = f.v[c], .n = .{ scene.bits(v[0]), scene.bits(v[1]), scene.bits(-v[2]) } })).index);
                    i += 1;
                }
            }
            const n = known.count();
            const points = try a.alloc([3]f32, n);
            const normals = try a.alloc([3]f32, n);
            for (known.keys(), points, normals) |q, *p, *v| {
                const o = if (moves) motion.point(m.points[q.v], &back) else m.points[q.v];
                p.* = clean(.{ o[0], o[1], -o[2] });
                v.* = @bitCast(q.n);
            }
            const p = try w.numbers_(3, points, 34962, true);
            const v = try w.numbers_(3, normals, 34962, false);
            const j = out.writer(a);
            try j.print("{s}{{\"attributes\": {{\"POSITION\": {d}, \"NORMAL\": {d}", .{ if (out.items.len > 0) ", " else "", p, v });
            if (m.uvs.len > 0) {
                const uvs = try a.alloc([2]f32, n);
                for (known.keys(), uvs) |q, *o| o.* = m.uvs[q.v];
                try j.print(", \"TEXCOORD_0\": {d}", .{try w.numbers_(2, uvs, 34962, false)});
            }
            const small = n < 65535;
            const size: usize = if (small) 2 else 4;
            const b = try a.alloc(u8, index.len * size);
            for (index, 0..) |x, e| if (small) std.mem.writeInt(u16, b[e * 2 ..][0..2], @intCast(x), .little) else std.mem.writeInt(u32, b[e * 4 ..][0..4], x, .little);
            const at = try w.view(b, 34963);
            try w.accessors.writer(a).print(",\n    {{\"bufferView\": {d}, \"componentType\": {d}, \"count\": {d}, \"type\": \"SCALAR\"}}", .{ at, @as(u32, if (small) 5123 else 5125), index.len });
            try j.print("}}, \"indices\": {d}, \"material\": {d}}}", .{ w.n_accessors, k });
            w.n_accessors += 1;
        }
        return out.items;
    }

    fn keys(w: *Writer, all0: []const motion.Key, rate: f32, node: usize, channels: anytype, samplers: anytype, count: *usize) !void {
        // glTF requires increasing times:
        var all: std.ArrayListUnmanaged(motion.Key) = .empty;
        var times: std.ArrayListUnmanaged([1]f32) = .empty;
        for (all0) |k| {
            const t = @max(0, k.time) / rate;
            if (times.items.len > 0 and !(t > times.getLast()[0])) continue;
            try all.append(w.a, k);
            try times.append(w.a, .{t});
        }
        var full: ?usize = null;
        var single: ?usize = null;
        inline for (.{ "turn", "size", "place" }, .{ "rotation", "scale", "translation" }) |part, path| {
            const same = motion.still(all.items, part);
            const n = if (same) 1 else all.items.len;
            const known = if (same) &single else &full;
            if (known.* == null) known.* = try w.numbers_(1, times.items[0..n], null, true);
            const at = if (comptime std.mem.eql(u8, part, "turn")) blk: {
                const v = try w.a.alloc([4]f32, n);
                for (v, all.items[0..n]) |*o, k| o.* = turnOf(motion.normal(k.pose.turn));
                break :blk try w.numbers_(4, v, null, false);
            } else blk: {
                const v = try w.a.alloc([3]f32, n);
                for (v, all.items[0..n]) |*o, k| {
                    o.* = @field(k.pose, part);
                    if (comptime std.mem.eql(u8, part, "place")) o[2] = -o[2];
                }
                break :blk try w.numbers_(3, v, null, false);
            };
            try samplers.print("{s}\n    {{\"input\": {d}, \"output\": {d}, \"interpolation\": \"LINEAR\"}}", .{ if (count.* > 0) "," else "", known.*.?, at });
            try channels.print("{s}\n    {{\"sampler\": {d}, \"target\": {{\"node\": {d}, \"path\": \"{s}\"}}}}", .{ if (count.* > 0) "," else "", count.*, node, path });
            count.* += 1;
        }
    }
};
