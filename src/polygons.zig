const std = @import("std");
const scene = @import("scene.zig");
const motion = @import("motion.zig");

pub const Corner = struct { v: u32, n: u32 };
pub const Polygon = struct { c: []Corner, material: ?u32 };

pub const Shape = struct {
    points: [][3]f32,
    normals: [][3]f32,
    all: []Polygon,
    digits: usize,
};

// Flat, convex pieces of triangles become one polygon, if its normals
// and texture stay the same however a reader cuts it up again
pub fn of(a: std.mem.Allocator, m: *const scene.Mesh, back: ?*const motion.Matrix) !Shape {
    const points = try a.alloc([3]f32, m.points.len);
    var size: f32 = 0;
    for (points, m.points) |*o, p| {
        o.* = if (back) |b| motion.point(p, b) else p;
        for (o) |*v| {
            if (!std.math.isFinite(v.*)) v.* = 0;
            size = @max(size, @abs(v.*));
        }
    }
    const large: i32 = if (size > 0) @intFromFloat(@floor(@log10(size))) else 0;

    var known: std.AutoArrayHashMapUnmanaged([3]i32, void) = .empty;
    const which = try a.alloc([3]u32, m.faces.len);
    for (m.faces, which) |f, *o| for (f.n, o) |n0, *k| {
        const n = if (back) |b| scene.unit(motion.direction(n0, b)) else n0;
        var q: [3]i32 = undefined;
        for (&q, n) |*to, v| to.* = if (std.math.isFinite(v)) @intFromFloat(@round(std.math.clamp(v, -1, 1) * 1e4)) else 0;
        k.* = @intCast((try known.getOrPut(a, q)).index);
    };
    const normals = try a.alloc([3]f32, known.count());
    for (normals, known.keys()) |*o, q| for (o, q) |*v, w| {
        v.* = @as(f32, @floatFromInt(w)) / 1e4;
    };

    const Beside = struct { f: [2]u32, n: u32 };
    var edges: std.AutoHashMapUnmanaged([2]u32, Beside) = .empty;
    for (m.faces, 0..) |f, i| for (0..3) |j| {
        const p = f.v[j];
        const q = f.v[(j + 1) % 3];
        const e = try edges.getOrPut(a, .{ @min(p, q), @max(p, q) });
        if (!e.found_existing) e.value_ptr.* = .{ .f = undefined, .n = 0 };
        if (e.value_ptr.n < 2) e.value_ptr.f[e.value_ptr.n] = @intCast(i);
        e.value_ptr.n += 1;
    };
    const used = try a.alloc(bool, m.faces.len);
    @memset(used, false);
    var all: std.ArrayListUnmanaged(Polygon) = .empty;
    const off = @as(f64, size) * 1e-6;
    for (m.faces, which, 0..) |f, n, i| {
        if (used[i]) continue;
        used[i] = true;
        var c: std.ArrayListUnmanaged(Corner) = .empty;
        for (f.v, n) |v, w| try c.append(a, .{ .v = v, .n = w });
        const up = turn(points[f.v[0]], points[f.v[1]], points[f.v[2]]);
        const long = @sqrt(up[0] * up[0] + up[1] * up[1] + up[2] * up[2]);
        if (long > 0) {
            const flat = [3]f64{ up[0] / long, up[1] / long, up[2] / long };
            var at: usize = 0;
            while (at < c.items.len and c.items.len < 200) {
                const p = c.items[at];
                const q = c.items[(at + 1) % c.items.len];
                const e = edges.get(.{ @min(p.v, q.v), @max(p.v, q.v) }).?;
                const t = if (e.n != 2) null else if (!used[e.f[0]]) e.f[0] else if (!used[e.f[1]]) e.f[1] else null;
                const new = if (t) |x| joined(m, which, points, normals, c.items, at, x, i, flat, off) else null;
                if (new) |r| {
                    used[t.?] = true;
                    try c.insert(a, at + 1, r);
                } else at += 1;
            }
        }
        try all.append(a, .{ .c = c.items, .material = f.material });
    }
    return .{ .points = points, .normals = normals, .all = all.items, .digits = @intCast(std.math.clamp(6 - large, 0, 12)) };
}
fn joined(m: *const scene.Mesh, which: []const [3]u32, points: []const [3]f32, normals: []const [3]f32, c: []const Corner, at: usize, t: u32, first: usize, flat: [3]f64, off: f64) ?Corner {
    const g = m.faces[t];
    if (g.material != m.faces[first].material) return null;
    const p = c[at];
    const q = c[(at + 1) % c.len];
    const j = for (0..3) |j| {
        if (g.v[j] == q.v and g.v[(j + 1) % 3] == p.v) break j;
    } else return null;
    if (which[t][j] != q.n or which[t][(j + 1) % 3] != p.n) return null;
    const new: Corner = .{ .v = g.v[(j + 2) % 3], .n = which[t][(j + 2) % 3] };
    for (c) |x| if (x.v == new.v) return null;
    const o = points[p.v];
    const r = points[new.v];
    var away: f64 = 0;
    for (0..3) |i| away += (@as(f64, r[i]) - o[i]) * flat[i];
    if (@abs(away) > off) return null;
    if (!even(m, which, points, normals, first, new)) return null;
    const before = points[c[(at + c.len - 1) % c.len].v];
    const after = points[c[(at + 2) % c.len].v];
    const end = points[q.v];
    for ([_][3][3]f32{ .{ before, o, r }, .{ o, r, end }, .{ r, end, after } }) |x| {
        const d = turn(x[0], x[1], x[2]);
        if (d[0] * flat[0] + d[1] * flat[1] + d[2] * flat[2] < 1e-3 * far(x[0], x[1]) * far(x[1], x[2])) return null;
    }
    return new;
}
fn even(m: *const scene.Mesh, which: []const [3]u32, points: []const [3]f32, normals: []const [3]f32, first: usize, new: Corner) bool {
    const f = m.faces[first].v;
    const all = turn(points[f[0]], points[f[1]], points[f[2]]);
    const size = all[0] * all[0] + all[1] * all[1] + all[2] * all[2];
    if (!(size > 0)) return false;
    var part: [3]f64 = undefined;
    for (&part, 0..) |*v, i| {
        const a = turn(points[new.v], points[f[(i + 1) % 3]], points[f[(i + 2) % 3]]);
        v.* = (a[0] * all[0] + a[1] * all[1] + a[2] * all[2]) / size;
    }
    for (0..3) |i| {
        var sum: f64 = 0;
        for (part, which[first]) |w, n| sum += w * normals[n][i];
        if (@abs(sum - normals[new.n][i]) > 2e-3) return false;
    }
    if (m.uvs.len > 0) for (0..2) |i| {
        var sum: f64 = 0;
        for (part, f) |w, v| sum += w * m.uvs[v][i];
        if (!(@abs(sum - m.uvs[new.v][i]) <= 2e-4)) return false;
    };
    return true;
}
fn turn(a: [3]f32, b: [3]f32, c: [3]f32) [3]f64 {
    var u: [3]f64 = undefined;
    var v: [3]f64 = undefined;
    for (0..3) |i| {
        u[i] = @as(f64, b[i]) - a[i];
        v[i] = @as(f64, c[i]) - b[i];
    }
    return .{ u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0] };
}
fn far(a: [3]f32, b: [3]f32) f64 {
    var s: f64 = 0;
    for (0..3) |i| s += (@as(f64, b[i]) - a[i]) * (@as(f64, b[i]) - a[i]);
    return @sqrt(s);
}

pub fn number(b: []u8, v: f32, digits: usize) []const u8 {
    var t: []const u8 = std.fmt.bufPrint(b, "{d:.[1]}", .{ v, digits }) catch return "0";
    if (std.mem.indexOfScalar(u8, t, '.') != null) t = std.mem.trimRight(u8, std.mem.trimRight(u8, t, "0"), ".");
    return if (std.mem.eql(u8, t, "-0")) "0" else t;
}
