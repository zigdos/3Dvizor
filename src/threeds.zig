// 3DS: nested chunks, Z up, counterclockwise triangles, V up,
// smoothing groups instead of normals
const std = @import("std");
const scene = @import("scene.zig");
const motion = @import("motion.zig");
const Scene = scene.Scene;
const Matrix = motion.Matrix;

const id = struct {
    const main = 0x4D4D;
    const version = 0x0002;
    const editor = 0x3D3D;
    const mesh_version = 0x3D3E;
    const scale = 0x0100;
    const material = 0xAFFF;
    const object = 0x4000;
    const mesh = 0x4100;
    const light = 0x4600;
    const camera = 0x4700;
    const points = 0x4110;
    const faces = 0x4120;
    const face_material = 0x4130;
    const smoothing = 0x4150;
    const coords = 0x4140;
    const axes = 0x4160;
    const key_header = 0xB00A;
    const key_segment = 0xB008;
    const key_now = 0xB009;
    const node_number = 0xB030;
    const node_name = 0xB010;
    const node_pivot = 0xB013;
    const places = 0xB020;
    const turns = 0xB021;
    const sizes = 0xB022;
    const keyframer = 0xB000;
    const color_float = 0x0010;
    const color_bytes = 0x0011;
    const color_bytes_linear = 0x0012;
    const color_float_linear = 0x0013;
    const percent = 0x0030;
    const percent_float = 0x0031;
    const mat_name = 0xA000;
    const mat_ambient = 0xA010;
    const mat_diffuse = 0xA020;
    const mat_specular = 0xA030;
    const mat_shininess = 0xA040;
    const mat_strength = 0xA041;
    const mat_transparency = 0xA050;
    const mat_glow = 0xA084;
    const mat_shading = 0xA100;
    const mat_texture = 0xA200;
    const map_name = 0xA300;
};

pub const Error = error{ Not3ds, NoMesh, OutOfMemory };

pub fn is(b: []const u8) bool {
    return b.len > 6 and std.mem.readInt(u16, b[0..2], .little) == id.main;
}

// READING

const Chunk = struct { id: u16, body: []const u8 };
const Chunks = struct {
    b: []const u8,

    // A size past the end takes what is there:
    fn next(x: *Chunks) ?Chunk {
        if (x.b.len < 6) return null;
        const n = std.math.clamp(std.mem.readInt(u32, x.b[2..6], .little), 6, x.b.len);
        defer x.b = x.b[n..];
        return .{ .id = std.mem.readInt(u16, x.b[0..2], .little), .body = x.b[6..n] };
    }
};

fn word(b: []const u8, at: usize) u16 {
    return if (at + 2 <= b.len) std.mem.readInt(u16, b[at..][0..2], .little) else 0;
}
fn dword(b: []const u8, at: usize) u32 {
    return if (at + 4 <= b.len) std.mem.readInt(u32, b[at..][0..4], .little) else 0;
}
fn real(b: []const u8, at: usize) f32 {
    const v: f32 = @bitCast(dword(b, at));
    return if (std.math.isFinite(v)) v else 0;
}
fn text(b: []const u8) []const u8 {
    return b[0 .. std.mem.indexOfScalar(u8, b, 0) orelse b.len];
}

pub fn read(al: std.mem.Allocator, b: []const u8) Error!Scene {
    if (!is(b)) return error.Not3ds;
    var s = Scene.init(al);
    errdefer s.deinit();
    const a = s.arena.allocator();
    var top: Chunks = .{ .b = b[6..] };
    var tracks: []const u8 = "";
    while (top.next()) |c| switch (c.id) {
        id.editor => {
            // Meshes name materials, so those go first:
            var q: Chunks = .{ .b = c.body };
            while (q.next()) |m| if (m.id == id.material) try s.materials.append(a, try material(a, m.body));
            q = .{ .b = c.body };
            while (q.next()) |o| if (o.id == id.object) {
                const name = text(o.body);
                var in: Chunks = .{ .b = o.body[@min(o.body.len, name.len + 1)..] };
                while (in.next()) |x| switch (x.id) {
                    id.mesh => if (try mesh(&s, x.body)) |m| {
                        var named = m;
                        named.name = try a.dupe(u8, name);
                        try s.meshes.append(a, named);
                    },
                    id.light, id.camera => s.others = true,
                    else => {},
                };
            };
        },
        id.keyframer => tracks = c.body,
        else => {},
    };
    if (s.meshes.items.len == 0) return error.NoMesh;
    try movement(&s, tracks);
    return s;
}

fn color(b: []const u8) ?[3]f32 {
    var got: ?[3]f32 = null;
    var q: Chunks = .{ .b = b };
    while (q.next()) |c| switch (c.id) {
        // Skip the linear color; the other is the one shown:
        id.color_bytes, id.color_bytes_linear => if (c.body.len >= 3 and (got == null or c.id == id.color_bytes)) {
            var v: [3]f32 = undefined;
            for (&v, c.body[0..3]) |*o, x| o.* = @as(f32, @floatFromInt(x)) / 255;
            got = v;
        },
        id.color_float, id.color_float_linear => if (c.body.len >= 12 and (got == null or c.id == id.color_float)) {
            got = .{ real(c.body, 0), real(c.body, 4), real(c.body, 8) };
        },
        else => {},
    };
    return got;
}

fn percent(b: []const u8) ?f32 {
    var q: Chunks = .{ .b = b };
    while (q.next()) |c| switch (c.id) {
        id.percent => return std.math.clamp(@as(f32, @floatFromInt(@as(i16, @bitCast(word(c.body, 0))))) / 100, 0, 1),
        id.percent_float => return std.math.clamp(real(c.body, 0), 0, 1),
        else => {},
    };
    return null;
}

fn material(a: std.mem.Allocator, b: []const u8) !scene.Material {
    var m: scene.Material = .{};
    var strength: f32 = 1;
    var glow: f32 = 0;
    var q: Chunks = .{ .b = b };
    while (q.next()) |c| switch (c.id) {
        id.mat_name => m.name = try a.dupe(u8, text(c.body)),
        id.mat_diffuse => if (color(c.body)) |v| {
            m.diffuse[0..3].* = v;
        },
        id.mat_specular => if (color(c.body)) |v| {
            m.specular = v;
        },
        id.mat_shininess => m.power = (percent(c.body) orelse 0) * 128,
        id.mat_strength => strength = percent(c.body) orelse 1,
        id.mat_transparency => m.diffuse[3] = 1 - (percent(c.body) orelse 0),
        id.mat_glow => glow = percent(c.body) orelse 0,
        id.mat_texture => {
            var in: Chunks = .{ .b = c.body };
            while (in.next()) |x| if (x.id == id.map_name) {
                m.texture = try a.dupe(u8, text(x.body));
            };
        },
        else => {},
    };
    for (&m.specular) |*v| v.* *= strength;
    for (&m.emissive, m.diffuse[0..3]) |*v, d| v.* = d * glow;
    return m;
}

fn mesh(s: *Scene, b: []const u8) !?scene.Mesh {
    const a = s.arena.allocator();
    var points: []const u8 = "";
    var faces: []const u8 = "";
    var coords: []const u8 = "";
    var axes: []const u8 = "";
    var q: Chunks = .{ .b = b };
    while (q.next()) |c| switch (c.id) {
        id.points => points = c.body,
        id.faces => faces = c.body,
        id.coords => coords = c.body,
        id.axes => axes = c.body,
        else => {},
    };
    const np: usize = @min(word(points, 0), (points.len -| 2) / 12);
    const nf: usize = @min(word(faces, 0), (faces.len -| 2) / 8);
    if (np == 0 or nf == 0) return null;

    const p = try a.alloc([3]f32, np);
    for (p, 0..) |*o, i| o.* = .{ real(points, 2 + i * 12), real(points, 10 + i * 12), real(points, 6 + i * 12) };
    var uvs: [][2]f32 = &.{};
    const nc: usize = @min(word(coords, 0), (coords.len -| 2) / 8);
    if (nc > 0) {
        uvs = try a.alloc([2]f32, np);
        for (uvs, 0..) |*o, i| o.* = if (i < nc) .{ real(coords, 2 + i * 8), 1 - real(coords, 6 + i * 8) } else .{ 0, 0 };
    }

    const which = try a.alloc(?u32, nf);
    @memset(which, null);
    const smooth = try a.alloc(u32, nf);
    @memset(smooth, 0);
    q = .{ .b = faces[2 + nf * 8 ..] };
    while (q.next()) |c| switch (c.id) {
        id.face_material => {
            const name = text(c.body);
            const k: ?u32 = for (s.materials.items, 0..) |m, i| {
                if (std.mem.eql(u8, m.name, name)) break @intCast(i);
            } else null;
            const list = c.body[@min(c.body.len, name.len + 1)..];
            const n: usize = @min(word(list, 0), (list.len -| 2) / 2);
            for (0..n) |i| {
                const f = word(list, 2 + i * 2);
                if (f < nf) which[f] = k;
            }
        },
        id.smoothing => for (smooth, 0..) |*o, i| {
            o.* = dword(c.body, i * 4);
        },
        else => {},
    };

    var out: std.ArrayListUnmanaged(scene.Face) = .empty;
    var groups: std.ArrayListUnmanaged(u32) = .empty;
    for (0..nf) |i| {
        // Mirrored space flips the winding:
        const v = [3]u32{ word(faces, 2 + i * 8), word(faces, 6 + i * 8), word(faces, 4 + i * 8) };
        if (@max(v[0], v[1], v[2]) >= np) {
            s.broken += 1;
            continue;
        }
        try out.append(a, .{ .v = v, .n = undefined, .material = which[i] });
        try groups.append(a, smooth[i]);
    }
    if (out.items.len == 0) return null;
    try normals(a, p, out.items, groups.items);
    return .{ .name = "", .points = p, .uvs = uvs, .faces = out.items, .rest = axesOf(axes) };
}

// By place, not by point: a texture seam isn't an edge
fn normals(al: std.mem.Allocator, points: []const [3]f32, faces: []scene.Face, groups: []const u32) !void {
    var arena = std.heap.ArenaAllocator.init(al);
    defer arena.deinit();
    const a = arena.allocator();
    const at = try scene.places(a, points);
    const around = try scene.Around.of(a, at, faces);
    const flat = try a.alloc([3]f32, faces.len);
    for (faces, flat) |f, *o| o.* = scene.across(.{ points[f.v[0]], points[f.v[1]], points[f.v[2]] });

    // Thousands of triangles may meet here, but with few groups:
    const Sum = struct { groups: u32, n: [3]f32 };
    var sums: std.ArrayListUnmanaged(Sum) = .empty;
    for (0..at.count) |place| {
        sums.clearRetainingCapacity();
        const here = around.at(@intCast(place));
        for (here) |f| {
            for (sums.items) |*x| {
                if (x.groups != groups[f]) continue;
                x.n = scene.add(x.n, flat[f]);
                break;
            } else try sums.append(a, .{ .groups = groups[f], .n = flat[f] });
        }
        for (here) |f| {
            const own = scene.unit(flat[f]);
            var n: [3]f32 = .{ 0, 0, 0 };
            for (sums.items) |x| if (x.groups & groups[f] != 0) {
                n = scene.add(n, x.n);
            };
            n = scene.unit(n);
            // Opposite faces would cancel out:
            if (scene.dot(n, own) <= 0.01) n = own;
            for (faces[f].v, 0..) |v, k| if (at.of[v] == place) {
                faces[f].n[k] = n;
            };
        }
    }
}

// MOVEMENT

// The points in the file are already placed
fn axesOf(b: []const u8) Matrix {
    if (b.len < 48) return motion.one;
    var m = motion.one;
    const other = [3]usize{ 0, 2, 1 };
    for (0..4) |i| for (0..3) |j| {
        m[if (i < 3) other[i] else 3][other[j]] = real(b, (i * 3 + j) * 4);
    };
    return if (motion.inverse(&m) != null) m else motion.one;
}

const Track = struct {
    const Turn = struct { axis: [3]f32, angle: f32 };
    const K = struct {
        frame: f32,
        tension: f32 = 0,
        continuity: f32 = 0,
        bias: f32 = 0,
        ease_to: f32 = 0,
        ease_from: f32 = 0,
        v: [3]f32 = .{ 0, 0, 0 },
        angle: f32 = 0,
        whole: Matrix = motion.one,
    };
    keys: []K = &.{},

    fn read(a: std.mem.Allocator, b: []const u8, turns: bool) !Track {
        const n = @min(dword(b, 10), b.len / 18);
        const keys = try a.alloc(K, n);
        var i: usize = 14;
        const other = [3]usize{ 0, 2, 1 };
        for (keys, 0..) |*k, j| {
            k.* = .{ .frame = @floatFromInt(@min(dword(b, i), 1 << 20)) };
            const flags = word(b, i + 4);
            i += 6;
            inline for (.{ "tension", "continuity", "bias", "ease_to", "ease_from" }, 0..) |name, bit| if (flags >> bit & 1 != 0) {
                @field(k, name) = std.math.clamp(real(b, i), -1, 1);
                i += 4;
            };
            if (turns) {
                k.angle = real(b, i);
                i += 4;
            }
            for (other, 0..) |o, l| k.v[o] = real(b, i + l * 4);
            i += 12;
            // Key times must increase:
            if (j > 0 and k.frame <= keys[j - 1].frame) return .{ .keys = keys[0..j] };
            // Each turn is relative to the last:
            if (turns) {
                const by = turn(k.v, k.angle);
                k.whole = if (j == 0) by else motion.mul(&keys[j - 1].whole, &by);
            }
        }
        return .{ .keys = keys };
    }

    fn find(x: *const Track, frame: f32) struct { usize, f32 } {
        var lo: usize = 0;
        var hi = x.keys.len;
        while (hi - lo > 1) {
            const mid = (lo + hi) / 2;
            if (x.keys[mid].frame <= frame) lo = mid else hi = mid;
        }
        if (lo + 1 >= x.keys.len or frame <= x.keys[lo].frame) return .{ lo, 0 };
        const p = x.keys[lo];
        const q = x.keys[lo + 1];
        return .{ lo, eased((frame - p.frame) / (q.frame - p.frame), p.ease_from, q.ease_to) };
    }

    // Kochanek-Bartels spline, as in 3D Studio:
    fn value(x: *const Track, frame: f32, none: [3]f32) [3]f32 {
        if (x.keys.len == 0) return none;
        const i, const u = x.find(frame);
        if (u == 0) return x.keys[i].v;
        const p = x.keys[i];
        const q = x.keys[i + 1];
        const uu = u * u;
        const uuu = uu * u;
        var o: [3]f32 = undefined;
        for (&o, 0..) |*v, k| {
            const step = q.v[k] - p.v[k];
            var out = step;
            var in = step;
            if (i > 0) {
                const r = x.keys[i - 1];
                const fit = even(2 * (q.frame - p.frame) / (q.frame - r.frame), p.continuity);
                out = fit * (1 - p.tension) / 2 * ((1 + p.continuity) * (1 + p.bias) * (p.v[k] - r.v[k]) + (1 - p.continuity) * (1 - p.bias) * step);
            } else out *= 1 - p.tension;
            if (i + 2 < x.keys.len) {
                const r = x.keys[i + 2];
                const fit = even(2 * (q.frame - p.frame) / (r.frame - p.frame), q.continuity);
                in = fit * (1 - q.tension) / 2 * ((1 - q.continuity) * (1 + q.bias) * step + (1 + q.continuity) * (1 - q.bias) * (r.v[k] - q.v[k]));
            } else in *= 1 - q.tension;
            v.* = (2 * uuu - 3 * uu + 1) * p.v[k] + (3 * uu - 2 * uuu) * q.v[k] + (uuu - 2 * uu + u) * out + (uuu - uu) * in;
        }
        return o;
    }
    fn turned(x: *const Track, frame: f32) Matrix {
        if (x.keys.len == 0) return motion.one;
        const i, const u = x.find(frame);
        if (u == 0) return x.keys[i].whole;
        const by = turn(x.keys[i + 1].v, x.keys[i + 1].angle * u);
        return motion.mul(&x.keys[i].whole, &by);
    }
};
fn even(fit: f32, continuity: f32) f32 {
    const c = @abs(continuity);
    return fit + c - c * fit;
}
fn eased(u: f32, from0: f32, to0: f32) f32 {
    var from = @max(0, from0);
    var to = @max(0, to0);
    const sum = from + to;
    if (sum == 0) return u;
    if (sum > 1) {
        from /= sum;
        to /= sum;
    }
    const k = 1 / (2 - from - to);
    if (u < from) return k / from * u * u;
    if (u < 1 - to) return k * (2 * u - from);
    return 1 - k / to * (1 - u) * (1 - u);
}
fn turn(axis: [3]f32, angle: f32) Matrix {
    const v = scene.unit(axis);
    const s = @sin(-angle / 2);
    const p: motion.Pose = .{ .turn = motion.normal(.{ @cos(angle / 2), v[0] * s, v[1] * s, v[2] * s }) };
    return p.matrix();
}

const Node = struct {
    number: u16,
    name: []const u8 = "",
    parent: u16 = 0xFFFF,
    pivot: [3]f32 = .{ 0, 0, 0 },
    places: Track = .{},
    turns: Track = .{},
    sizes: Track = .{},

    fn at(n: *const Node, frame: f32) Matrix {
        const s = n.sizes.value(frame, .{ 1, 1, 1 });
        const p = n.places.value(frame, .{ 0, 0, 0 });
        var m = n.turns.turned(frame);
        for (0..3) |i| for (0..3) |j| {
            m[i][j] *= s[i];
        };
        m[3] = .{ p[0], p[1], p[2], 1 };
        return m;
    }
};

fn movement(s: *Scene, b: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(s.arena.child_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var nodes: std.ArrayListUnmanaged(Node) = .empty;
    var end: f32 = 0;
    var q: Chunks = .{ .b = b };
    while (q.next()) |c| {
        if (c.id <= id.keyframer or c.id > id.keyframer + 7) continue;
        var n: Node = .{ .number = @intCast(nodes.items.len & 0xFFFF) };
        const mesh_node = c.id == id.keyframer + 2;
        var in: Chunks = .{ .b = c.body };
        while (in.next()) |x| switch (x.id) {
            id.node_number => n.number = word(x.body, 0),
            id.node_name => {
                n.name = if (mesh_node) text(x.body) else "";
                n.parent = word(x.body, text(x.body).len + 5);
            },
            id.node_pivot => n.pivot = .{ real(x.body, 0), real(x.body, 8), real(x.body, 4) },
            id.places => n.places = try Track.read(a, x.body, false),
            id.turns => n.turns = try Track.read(a, x.body, true),
            id.sizes => n.sizes = try Track.read(a, x.body, false),
            else => {},
        };
        if (mesh_node) for ([_]Track{ n.places, n.turns, n.sizes }) |t| if (t.keys.len > 1) {
            end = @max(end, t.keys[t.keys.len - 1].frame);
        };
        try nodes.append(a, n);
    }
    if (end == 0) return;

    const step = @max(1, @ceil(end / 4000));
    const count: usize = @intFromFloat(@floor(end / step) + 1);
    for (s.meshes.items) |*m| {
        var chain: std.ArrayListUnmanaged(*const Node) = .empty;
        var next: ?*const Node = for (nodes.items) |*n| {
            if (n.name.len > 0 and std.mem.eql(u8, n.name, m.name)) break n;
        } else null;
        while (next) |n| {
            if (chain.items.len > 60) break;
            try chain.append(a, n);
            next = if (n.parent == 0xFFFF) null else for (nodes.items) |*p| {
                if (p.number == n.parent and p != n) break p;
            } else null;
        }
        if (chain.items.len == 0) continue;
        const keys = try a.alloc(motion.Key, count);
        const fine = for (keys, 0..) |*k, i| {
            k.time = @as(f32, @floatFromInt(i)) * step;
            var w = motion.one;
            for (chain.items) |n| w = motion.mul(&w, &n.at(k.time));
            if (!motion.finite(&w)) break false;
            k.pose = .of(&w);
        } else true;
        if (!fine) continue;
        // Nodes take points from the pivot; a mirrored mesh was mirrored
        // back when it was saved:
        var rest = m.rest;
        const x = rest[0][0..3].*;
        if (scene.dot(scene.cross(x, rest[1][0..3].*), rest[2][0..3].*) < 0) for (rest[0][0..3]) |*v| {
            v.* = -v.*;
        };
        var pivot = motion.one;
        pivot[3][0..3].* = chain.items[0].pivot;
        rest = motion.mul(&pivot, &rest);
        motion.settle(m, &rest, keys);
        const r = m.radius();
        const few = try motion.fewer(s.arena.allocator(), m.keys, r, @max(r, 1e-6) * 2e-4);
        m.keys = few;
        if (few.len == 1 and motion.apart(few[0].pose, .of(&m.rest), r) < @max(r, 1e-6) * 1e-3) m.keys = &.{};
    }
}

// WRITING

const Out = struct {
    b: std.ArrayListUnmanaged(u8) = .empty,
    a: std.mem.Allocator,

    fn begin(o: *Out, what: u16) !usize {
        const from = o.b.items.len;
        try o.int(u16, what);
        try o.int(u32, 0);
        return from;
    }
    fn end(o: *Out, from: usize) void {
        std.mem.writeInt(u32, o.b.items[from + 2 ..][0..4], @intCast(o.b.items.len - from), .little);
    }
    fn int(o: *Out, comptime T: type, v: T) !void {
        var x: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &x, v, .little);
        try o.b.appendSlice(o.a, &x);
    }
    fn float(o: *Out, v: f32) !void {
        try o.int(u32, @bitCast(v));
    }
    fn string(o: *Out, s: []const u8) !void {
        try o.b.appendSlice(o.a, s);
        try o.b.append(o.a, 0);
    }

    fn dwordChunk(o: *Out, what: u16, v: u32) !void {
        const c = try o.begin(what);
        try o.int(u32, v);
        o.end(c);
    }
    fn colorChunk(o: *Out, what: u16, v: [3]f32) !void {
        const c = try o.begin(what);
        const in = try o.begin(id.color_bytes);
        for (v) |x| try o.int(u8, @intFromFloat(@round(share(x) * 255)));
        o.end(in);
        o.end(c);
    }
    fn percentChunk(o: *Out, what: u16, v: f32) !void {
        const c = try o.begin(what);
        try o.percentOnly(v);
        o.end(c);
    }
    fn percentOnly(o: *Out, v: f32) !void {
        const in = try o.begin(id.percent);
        try o.int(u16, @intFromFloat(@round(share(v) * 100)));
        o.end(in);
    }
};
fn share(v: f32) f32 {
    return if (v > 0) @min(v, 1) else 0;
}

const object_name = 10;
const material_name = 16;
const most = 65535; // points or triangles per object

pub fn write(al: std.mem.Allocator, s: *const Scene) error{OutOfMemory}![]u8 {
    var arena = std.heap.ArenaAllocator.init(al);
    defer arena.deinit();
    const a = arena.allocator();
    var o: Out = .{ .a = al };
    errdefer o.b.deinit(al);

    const all = try o.begin(id.main);
    try o.dwordChunk(id.version, 3);
    const editor = try o.begin(id.editor);
    try o.dwordChunk(id.mesh_version, 3);
    var names: scene.Names = .{ .a = a };
    const materials = try a.alloc([]const u8, s.materials.items.len);
    for (s.materials.items, materials) |m, *name| {
        name.* = try names.unique(if (m.name.len > 0) m.name else "Material", material_name);
        try writeMaterial(&o, m, name.*);
    }
    const unit = try o.begin(id.scale);
    try o.float(1);
    o.end(unit);
    names = .{ .a = a };
    var moved: std.ArrayListUnmanaged(Moved) = .empty;
    for (s.meshes.items) |m| try writeMesh(&o, al, m, materials, &names, &moved, a);
    o.end(editor);
    if (s.length() > 0) try writeKeys(&o, a, s, moved.items);
    o.end(all);
    return o.b.toOwnedSlice(al);
}

fn writeMaterial(o: *Out, m: scene.Material, name: []const u8) !void {
    const c = try o.begin(id.material);
    const n = try o.begin(id.mat_name);
    try o.string(name);
    o.end(n);
    const diffuse = m.diffuse[0..3].*;
    try o.colorChunk(id.mat_ambient, diffuse);
    try o.colorChunk(id.mat_diffuse, diffuse);
    try o.colorChunk(id.mat_specular, m.specular);
    try o.percentChunk(id.mat_shininess, m.power / 128);
    try o.percentChunk(id.mat_strength, if (@max(m.specular[0], m.specular[1], m.specular[2]) > 0) 1 else 0);
    try o.percentChunk(id.mat_transparency, 1 - m.diffuse[3]);
    // Self-illumination:
    var glow: f32 = 0;
    for (m.emissive, diffuse) |e, d| glow = @max(glow, if (d > 0) e / d else e);
    try o.percentChunk(id.mat_glow, glow);
    const shading = try o.begin(id.mat_shading);
    try o.int(u16, 3); // Phong
    o.end(shading);
    if (m.texture.len > 0) {
        const map = try o.begin(id.mat_texture);
        try o.percentOnly(1);
        const file = try o.begin(id.map_name);
        try o.string(scene.baseName(m.texture));
        o.end(file);
        o.end(map);
    }
    o.end(c);
}

fn writeMesh(o: *Out, al: std.mem.Allocator, m: scene.Mesh, materials: []const []const u8, names: *scene.Names, moved: *std.ArrayListUnmanaged(Moved), ma: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(al);
    defer arena.deinit();
    const a = arena.allocator();
    const at = try scene.places(a, m.points);
    const groups = try smoothing(a, m, at);

    const Key = struct { place: u32, uv: [2]u32 };
    var index: std.AutoHashMapUnmanaged(Key, u16) = .empty;
    var points: std.ArrayListUnmanaged(u32) = .empty;
    var corners: std.ArrayListUnmanaged([3]u16) = .empty;
    var from: usize = 0;
    while (from < m.faces.len) {
        index.clearRetainingCapacity();
        points.clearRetainingCapacity();
        corners.clearRetainingCapacity();
        var to = from;
        while (to < m.faces.len and to - from < most and points.items.len + 3 <= most) : (to += 1) {
            var c: [3]u16 = undefined;
            for (m.faces[to].v, &c) |v, *x| {
                const uv: [2]u32 = if (m.uvs.len > 0) .{ scene.bits(m.uvs[v][0]), scene.bits(m.uvs[v][1]) } else .{ 0, 0 };
                const e = try index.getOrPut(a, .{ .place = at.of[v], .uv = uv });
                if (!e.found_existing) {
                    e.value_ptr.* = @intCast(points.items.len);
                    try points.append(a, v);
                }
                x.* = e.value_ptr.*;
            }
            try corners.append(a, c);
        }
        defer from = to;

        const object = try o.begin(id.object);
        const own = try names.unique(if (m.name.len > 0) m.name else "Object", object_name);
        try moved.append(ma, .{ .name = own, .mesh = m });
        try o.string(own);
        const mesh_ = try o.begin(id.mesh);
        const list = try o.begin(id.points);
        try o.int(u16, @intCast(points.items.len));
        for (points.items) |v| {
            const p = m.points[v];
            for ([3]f32{ p[0], p[2], p[1] }) |x| try o.float(x);
        }
        o.end(list);
        if (m.uvs.len > 0) {
            const coords = try o.begin(id.coords);
            try o.int(u16, @intCast(points.items.len));
            for (points.items) |v| {
                try o.float(m.uvs[v][0]);
                try o.float(1 - m.uvs[v][1]);
            }
            o.end(coords);
        }
        const axes = try o.begin(id.axes);
        for ([4]usize{ 0, 2, 1, 3 }) |i| for ([3]usize{ 0, 2, 1 }) |j| try o.float(m.rest[i][j]);
        o.end(axes);
        const faces = try o.begin(id.faces);
        try o.int(u16, @intCast(corners.items.len));
        for (corners.items) |c| {
            for ([3]u16{ c[0], c[2], c[1] }) |x| try o.int(u16, x);
            try o.int(u16, 7); // all three edges visible
        }
        for (materials, 0..) |name, k| {
            var n: usize = 0;
            for (m.faces[from..to]) |f| n += @intFromBool(f.material == @as(?u32, @intCast(k)));
            if (n == 0) continue;
            const c = try o.begin(id.face_material);
            try o.string(name);
            try o.int(u16, @intCast(n));
            for (m.faces[from..to], 0..) |f, i| if (f.material == @as(?u32, @intCast(k))) try o.int(u16, @intCast(i));
            o.end(c);
        }
        const smooth = try o.begin(id.smoothing);
        for (groups[from..to]) |g| try o.int(u32, g);
        o.end(smooth);
        o.end(faces);
        o.end(mesh_);
        o.end(object);
    }
}

const Moved = struct { name: []const u8, mesh: scene.Mesh };

fn writeKeys(o: *Out, a: std.mem.Allocator, s: *const Scene, all: []const Moved) !void {
    var last: f32 = 0;
    const keys = try a.alloc([]motion.Key, all.len);
    for (all, keys) |m, *k| {
        const still = [1]motion.Key{.{ .time = 0, .pose = .of(&m.mesh.rest) }};
        k.* = try motion.frames(a, if (m.mesh.keys.len > 0) m.mesh.keys else &still, s.rate);
        last = @max(last, k.*[k.*.len - 1].time);
    }
    const end: u32 = @intFromFloat(last);
    const top = try o.begin(id.keyframer);
    const head = try o.begin(id.key_header);
    try o.int(u16, 5);
    try o.string("");
    try o.int(u32, end);
    o.end(head);
    const part = try o.begin(id.key_segment);
    try o.int(u32, 0);
    try o.int(u32, end);
    o.end(part);
    try o.dwordChunk(id.key_now, 0);
    for (all, keys, 0..) |m, k, i| {
        const node = try o.begin(id.keyframer + 2);
        const number = try o.begin(id.node_number);
        try o.int(u16, @intCast(i & 0x7FFF));
        o.end(number);
        const name = try o.begin(id.node_name);
        try o.string(m.name);
        try o.int(u16, 0x4000);
        try o.int(u16, 0);
        try o.int(u16, 0xFFFF); // no parent
        o.end(name);
        const pivot = try o.begin(id.node_pivot);
        for (0..3) |_| try o.float(0);
        o.end(pivot);
        try writeTrack(o, id.places, k);
        try writeTrack(o, id.turns, k);
        try writeTrack(o, id.sizes, k);
        o.end(node);
    }
    o.end(top);
}

fn writeTrack(o: *Out, what: u16, keys: []const motion.Key) !void {
    const same = switch (what) {
        id.places => motion.still(keys, "place"),
        id.turns => motion.still(keys, "turn"),
        else => motion.still(keys, "size"),
    };
    const list = if (same) keys[0..1] else keys;
    const c = try o.begin(what);
    try o.int(u16, 0);
    try o.int(u32, 0);
    try o.int(u32, 0);
    try o.int(u32, @intCast(list.len));
    var was = motion.one;
    for (list) |k| {
        try o.int(u32, @intFromFloat(k.time));
        // Linear, not a spline:
        try o.int(u16, 2);
        try o.float(-1);
        switch (what) {
            id.places => for ([3]usize{ 0, 2, 1 }) |i| try o.float(k.pose.place[i]),
            id.sizes => for ([3]usize{ 0, 2, 1 }) |i| try o.float(k.pose.size[i]),
            else => {
                // Relative to the last turn:
                const now = (motion.Pose{ .turn = k.pose.turn }).matrix();
                const back = motion.inverse(&was).?;
                const by = motion.Pose.of(&motion.mul(&back, &now)).turn;
                was = now;
                const v = [3]f32{ by[1], by[2], by[3] };
                const long = @sqrt(scene.dot(v, v));
                const axis = if (long > 0) scene.unit(v) else [3]f32{ 0, 0, 1 };
                try o.float(-2 * std.math.atan2(long, by[0]));
                for ([3]usize{ 0, 2, 1 }) |i| try o.float(axis[i]);
            },
        }
    }
    o.end(c);
}

// Smoothing groups from normals: a smooth patch gets a group that no
// touching patch has
fn smoothing(a: std.mem.Allocator, m: scene.Mesh, at: scene.Places) ![]u32 {
    const alike = 0.999;
    const patch = try a.alloc(u32, m.faces.len);
    for (patch, 0..) |*p, i| p.* = @intCast(i);
    const root = struct {
        fn root(p: []u32, start: u32) u32 {
            var i = start;
            while (p[i] != i) {
                p[i] = p[p[i]];
                i = p[i];
            }
            return i;
        }
    }.root;

    const Edge = struct { a: u32, b: u32, face: u32, na: [3]f32, nb: [3]f32 };
    const edges = try a.alloc(Edge, m.faces.len * 3);
    for (m.faces, 0..) |f, i| for (0..3) |k| {
        const j = (k + 1) % 3;
        const p = at.of[f.v[k]];
        const q = at.of[f.v[j]];
        edges[i * 3 + k] = if (p <= q) .{ .a = p, .b = q, .face = @intCast(i), .na = f.n[k], .nb = f.n[j] } else .{ .a = q, .b = p, .face = @intCast(i), .na = f.n[j], .nb = f.n[k] };
    };
    std.sort.pdq(Edge, edges, {}, struct {
        fn less(_: void, x: Edge, y: Edge) bool {
            return if (x.a != y.a) x.a < y.a else if (x.b != y.b) x.b < y.b else x.face < y.face;
        }
    }.less);
    var i: usize = 0;
    while (i < edges.len) {
        var j = i + 1;
        while (j < edges.len and edges[j].a == edges[i].a and edges[j].b == edges[i].b) j += 1;
        for (i..j) |x| for (x + 1..@min(j, x + 8)) |y| {
            const p = edges[x];
            const q = edges[y];
            if (scene.dot(p.na, q.na) > alike and scene.dot(p.nb, q.nb) > alike) patch[root(patch, p.face)] = root(patch, q.face);
        };
        i = j;
    }

    const round = try a.alloc(bool, m.faces.len);
    @memset(round, false);
    for (m.faces, 0..) |f, k| {
        const n = scene.unit(scene.across(.{ m.points[f.v[0]], m.points[f.v[1]], m.points[f.v[2]] }));
        for (f.n) |c| if (scene.dot(n, c) < alike) {
            round[root(patch, @intCast(k))] = true;
        };
    }

    const order = try a.alloc(u32, m.faces.len);
    for (order, 0..) |*x, k| {
        x.* = @intCast(k);
        patch[k] = root(patch, @intCast(k));
    }
    std.sort.pdq(u32, order, patch, struct {
        fn less(p: []u32, x: u32, y: u32) bool {
            return if (p[x] != p[y]) p[x] < p[y] else x < y;
        }
    }.less);
    const taken = try a.alloc(u32, at.count);
    @memset(taken, 0);
    const out = try a.alloc(u32, m.faces.len);
    @memset(out, 0);
    i = 0;
    while (i < order.len) {
        var j = i + 1;
        while (j < order.len and patch[order[j]] == patch[order[i]]) j += 1;
        defer i = j;
        if (!round[patch[order[i]]]) continue;
        var not: u32 = 0;
        for (order[i..j]) |f| for (m.faces[f].v) |v| {
            not |= taken[at.of[v]];
        };
        // All 32 are taken around it, so it stays flat:
        if (~not == 0) continue;
        const group = @as(u32, 1) << @intCast(@ctz(~not));
        for (order[i..j]) |f| {
            out[f] = group;
            for (m.faces[f].v) |v| taken[at.of[v]] |= group;
        }
    }
    return out;
}
