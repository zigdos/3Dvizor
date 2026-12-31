// One space for all formats, as in .x files: Y up, Z away from the
// viewer, clockwise triangles
const std = @import("std");
const motion = @import("motion.zig");

pub const Material = struct {
    name: []const u8 = "",
    diffuse: [4]f32 = .{ 1, 1, 1, 1 },
    specular: [3]f32 = .{ 0, 0, 0 },
    emissive: [3]f32 = .{ 0, 0, 0 },
    power: f32 = 0,
    texture: []const u8 = "",
};

pub const Face = struct {
    v: [3]u32,
    n: [3][3]f32,
    material: ?u32 = null,
};

pub const Mesh = struct {
    name: []const u8,
    points: [][3]f32,
    uvs: [][2]f32 = &.{}, // empty, or one per point; V down
    faces: []Face,
    // The points are stored where they are at rest; keys replace this pose
    rest: motion.Matrix = motion.one,
    keys: []motion.Key = &.{},

    pub fn place(m: *const Mesh, time: f32) motion.Matrix {
        if (m.keys.len == 0) return motion.one;
        const back = motion.inverse(&m.rest) orelse return motion.one;
        return motion.mul(&back, &motion.at(m.keys, time).matrix());
    }
    pub fn radius(m: *const Mesh) f32 {
        const c = m.rest[3][0..3].*;
        var r: f32 = 0;
        for (m.points) |p| r = @max(r, dot(sub(p, c), sub(p, c)));
        return @sqrt(r);
    }
};

pub const Image = struct { name: []const u8, data: []const u8, from: []const u8 = "" };

pub const Scene = struct {
    arena: std.heap.ArenaAllocator,
    materials: std.ArrayListUnmanaged(Material) = .empty,
    meshes: std.ArrayListUnmanaged(Mesh) = .empty,
    rate: f32 = 30, // key time units per second
    images: std.ArrayListUnmanaged(Image) = .empty,
    beside: std.ArrayListUnmanaged(struct { name: []const u8, texture: bool }) = .empty,
    by_engine: bool = false, // skinned: only the engine can show it
    // Not converted, only reported as lost:
    bent: bool = false, // skin animation
    skinned: bool = false,
    colored: bool = false, // vertex colors
    others: bool = false, // lights, cameras
    morphs: bool = false,
    more: bool = false, // further animations
    maps: bool = false, // bump, metal, ...
    broken: usize = 0, // triangles with missing points

    pub fn init(a: std.mem.Allocator) Scene {
        return .{ .arena = .init(a) };
    }
    pub fn deinit(s: *Scene) void {
        s.arena.deinit();
    }

    pub fn image(s: *const Scene, name: []const u8) ?[]const u8 {
        for (s.images.items) |q| if (std.mem.eql(u8, q.name, name)) return q.data;
        return null;
    }

    pub fn length(s: *const Scene) f32 {
        var t: f32 = 0;
        for (s.meshes.items) |m| if (m.keys.len > 1) {
            t = @max(t, m.keys[m.keys.len - 1].time);
        };
        return t;
    }

    pub fn triangles(s: *const Scene) usize {
        var n: usize = 0;
        for (s.meshes.items) |m| n += m.faces.len;
        return n;
    }
    pub fn vertices(s: *const Scene) usize {
        var n: usize = 0;
        for (s.meshes.items) |m| n += m.points.len;
        return n;
    }

    pub const Bounds = struct { lo: [3]f32, hi: [3]f32 };
    pub fn bounds(s: *const Scene) Bounds {
        var b: Bounds = .{ .lo = @splat(std.math.inf(f32)), .hi = @splat(-std.math.inf(f32)) };
        for (s.meshes.items) |m| for (m.faces) |f| for (f.v) |v| for (0..3) |i| {
            b.lo[i] = @min(b.lo[i], m.points[v][i]);
            b.hi[i] = @max(b.hi[i], m.points[v][i]);
        };
        if (b.lo[0] > b.hi[0]) return .{ .lo = @splat(0), .hi = @splat(0) };
        return b;
    }
};

// VECTORS

pub fn sub(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}
pub fn add(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}
pub fn dot(a: [3]f32, b: [3]f32) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}
pub fn cross(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}
pub fn unit(a: [3]f32) [3]f32 {
    const m = @max(@abs(a[0]), @abs(a[1]), @abs(a[2]));
    if (!(m > 0) or !std.math.isFinite(m)) return .{ 0, 0, 0 };
    // Scaled first, since squares of tiny numbers underflow:
    const b = [3]f32{ a[0] / m, a[1] / m, a[2] / m };
    const l = @sqrt(dot(b, b));
    return .{ b[0] / l, b[1] / l, b[2] / l };
}
pub fn across(p: [3][3]f32) [3]f32 {
    return cross(sub(p[1], p[0]), sub(p[2], p[0]));
}

// One number per place: files repeat a point where its texture or
// normal differs
pub const Places = struct { of: []u32, count: u32 };

pub fn places(a: std.mem.Allocator, points: []const [3]f32) !Places {
    var map: std.AutoHashMapUnmanaged([3]u32, u32) = .empty;
    defer map.deinit(a);
    const of = try a.alloc(u32, points.len);
    for (points, of) |p, *o| {
        const e = try map.getOrPut(a, .{ bits(p[0]), bits(p[1]), bits(p[2]) });
        if (!e.found_existing) e.value_ptr.* = map.count() - 1;
        o.* = e.value_ptr.*;
    }
    return .{ .of = of, .count = map.count() };
}
// -0 to 0:
pub fn bits(v: f32) u32 {
    return if (v == 0) 0 else @bitCast(v);
}

pub const Around = struct {
    from: []u32,
    faces: []u32,

    pub fn at(x: *const Around, place: u32) []const u32 {
        return x.faces[x.from[place]..x.from[place + 1]];
    }

    pub fn of(a: std.mem.Allocator, p: Places, faces: []const Face) !Around {
        const from = try a.alloc(u32, p.count + 1);
        @memset(from, 0);
        for (faces) |f| for (f.v) |v| {
            from[p.of[v] + 1] += 1;
        };
        for (1..from.len) |i| from[i] += from[i - 1];
        const next = try a.dupe(u32, from);
        defer a.free(next);
        const out = try a.alloc(u32, faces.len * 3);
        for (faces, 0..) |f, i| for (f.v) |v| {
            out[next[p.of[v]]] = @intCast(i);
            next[p.of[v]] += 1;
        };
        return .{ .from = from, .faces = out };
    }
};

// Averages, by area, the triangles that meet at less than the edge
// angle (given as its cosine); group 0 is flat
pub fn smooth(al: std.mem.Allocator, points: []const [3]f32, faces: []Face, groups: ?[]const u32, edge: f32) !void {
    var arena = std.heap.ArenaAllocator.init(al);
    defer arena.deinit();
    const a = arena.allocator();
    const at = try places(a, points);
    const around = try Around.of(a, at, faces);
    const whole = try a.alloc([3]f32, faces.len);
    const flat = try a.alloc([3]f32, faces.len);
    for (faces, whole, flat) |f, *w, *o| {
        w.* = across(.{ points[f.v[0]], points[f.v[1]], points[f.v[2]] });
        o.* = unit(w.*);
    }
    for (faces, 0..) |*f, i| for (f.v, &f.n) |v, *n| {
        n.* = flat[i];
        const here = around.at(at.of[v]);
        // A cone tip of thousands of triangles would take too long:
        if (here.len > 2000 or (groups != null and groups.?[i] == 0)) continue;
        var sum: [3]f32 = .{ 0, 0, 0 };
        for (here) |k| if (dot(flat[k], flat[i]) > edge and (groups == null or groups.?[k] == groups.?[i])) {
            sum = add(sum, whole[k]);
        };
        sum = unit(sum);
        if (dot(sum, flat[i]) > 0.01) n.* = sum;
    };
}

// NAMES
pub const Names = struct {
    a: std.mem.Allocator,
    used: std.StringHashMapUnmanaged(void) = .empty,

    // Some programs ignore case:
    pub fn take(x: *Names, name: []const u8) !bool {
        const e = try x.used.getOrPut(x.a, try std.ascii.allocLowerString(x.a, name));
        return !e.found_existing;
    }

    pub fn unique(x: *Names, name: []const u8, most: usize) ![]const u8 {
        if (try x.take(cut(name, most))) return cut(name, most);
        var n: usize = 2;
        while (true) : (n += 1) {
            var b: [24]u8 = undefined;
            const tail = std.fmt.bufPrint(&b, "_{d}", .{n}) catch unreachable;
            const whole = try std.mem.concat(x.a, u8, &.{ cut(name, most -| tail.len), tail });
            if (try x.take(whole)) return whole;
        }
    }
};
// Never cuts a UTF-8 character
fn cut(s: []const u8, most: usize) []const u8 {
    if (s.len <= most) return s;
    var n = most;
    if (std.unicode.utf8ValidateSlice(s)) while (n > 0 and s[n] & 0xC0 == 0x80) {
        n -= 1;
    };
    return s[0..n];
}

pub fn baseName(path: []const u8) []const u8 {
    return if (std.mem.lastIndexOfAny(u8, path, "\\/:")) |i| path[i + 1 ..] else path;
}
