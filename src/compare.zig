const std = @import("std");
const scene = @import("scene.zig");
const motion = @import("motion.zig");
const t = std.testing;

pub const cube =
    \\xof 0303txt 0032
    \\Material red { 1.0;0.0;0.0;0.5;; 64.0; 1.0;1.0;1.0;; 0.5;0.0;0.0;; TextureFilename { "red.jpg"; } }
    \\Frame Box {
    \\ FrameTransformMatrix { 1,0,0,0, 0,1,0,0, 0,0,1,0, 10,20,30,1;; }
    \\ Mesh {
    \\  8; -1;-1;-1;, 1;-1;-1;, 1;1;-1;, -1;1;-1;, -1;-1;1;, 1;-1;1;, 1;1;1;, -1;1;1;;
    \\  6; 4;0,3,2,1;, 4;4,5,6,7;, 4;0,4,7,3;, 4;1,2,6,5;, 4;3,7,6,2;, 4;0,1,5,4;;
    \\  MeshTextureCoords { 8; 0;0;, 1;0;, 1;1;, 0;1;, 0;0;, 1;0;, 1;1;, 0;0.25;; }
    \\  MeshMaterialList { 1; 6; 0,0,0,0,0,0; { red } }
    \\ }
    \\}
;

pub const arm =
    \\xof 0303txt 0032
    \\Frame Body {
    \\ FrameTransformMatrix { -2,0,0,0, 0,2,0,0, 0,0,2,0, 5,0,0,1;; }
    \\ Mesh { 4; 0;0;0;, 1;0;0;, 0;1;0;, 0;0;1;; 4; 3;0,2,1;, 3;0,1,3;, 3;0,3,2;, 3;1,2,3;; }
    \\ Frame Arm {
    \\  FrameTransformMatrix { 1,0,0,0, 0,1,0,0, 0,0,1,0, 0,3,0,1;; }
    \\  Mesh { 4; 0;0;0;, 1;0;0;, 0;1;0;, 0;0;1;; 4; 3;0,2,1;, 3;0,1,3;, 3;0,3,2;, 3;1,2,3;; }
    \\ }
    \\}
    \\AnimationSet {
    \\ Animation { { Body }
    \\  AnimationKey { 0; 3; 0;4;1,0,0,0;;, 2400;4;0.7071068,0,0.7071068,0;;, 4800;4;0,0,1,0;;; }
    \\  AnimationKey { 1; 1; 0;3;-2,2,2;;; }
    \\  AnimationKey { 2; 2; 0;3;5,0,0;;, 4800;3;5,8,0;;; }
    \\ }
    \\ Animation { { Arm }
    \\  AnimationKey { 0; 3; 0;4;1,0,0,0;;, 1600;4;0.7071068,0.7071068,0,0;;, 4800;4;1,0,0,0;;; }
    \\  AnimationKey { 1; 2; 0;3;1,1,1;;, 4800;3;1,3,1;;; }
    \\ }
    \\}
;

pub fn near(p: anytype, q: @TypeOf(p), by: f32) !void {
    for (p, q) |v, w| try t.expectApproxEqAbs(v, w, by);
}

pub fn same(p: *const scene.Scene, q: *const scene.Scene, normals: ?f32) !void {
    try t.expectEqual(p.triangles(), q.triangles());
    const size = scene.sub(p.bounds().hi, p.bounds().lo);
    const by = (@max(size[0], size[1], size[2]) + 1e-20) * 1e-5;
    var i: usize = 0;
    var j: usize = 0;
    var off: usize = 0;
    for (p.meshes.items) |m| for (m.faces) |f| {
        while (j == q.meshes.items[i].faces.len) {
            i += 1;
            j = 0;
        }
        const n = q.meshes.items[i];
        const g = n.faces[j];
        j += 1;
        for (f.v, g.v) |v, w| {
            try near(m.points[v], n.points[w], by);
            if (m.uvs.len > 0 and n.uvs.len > 0) try near(m.uvs[v], n.uvs[w], 1e-4);
        }
        for (f.n, g.n) |v, w| off += @intFromBool(scene.dot(v, w) < 0.99 and scene.dot(v, v) > 0 and scene.dot(w, w) > 0);
        const mm: scene.Material = if (f.material) |k| p.materials.items[k] else .{};
        const mq: scene.Material = if (g.material) |k| q.materials.items[k] else .{};
        try near(mm.diffuse, mq.diffuse, 0.006);
        try t.expectEqualStrings(scene.baseName(mm.texture), scene.baseName(mq.texture));
    };
    if (normals) |most| {
        const part = @as(f32, @floatFromInt(off)) / @as(f32, @floatFromInt(@max(1, p.triangles() * 3)));
        if (part > most) {
            std.debug.print("{d} of {d} normals differ\n", .{ off, p.triangles() * 3 });
            return error.Normals;
        }
    }
}

pub fn sameShape(p: *const scene.Scene, q: *const scene.Scene, normals: f32) !void {
    try t.expectEqual(p.triangles(), q.triangles());
    const a = std.heap.smp_allocator;
    const x = try corners(a, p);
    defer a.free(x);
    const y = try corners(a, q);
    defer a.free(y);
    const size = scene.sub(p.bounds().hi, p.bounds().lo);
    const by = (@max(size[0], size[1], size[2]) + 1e-20) * 1e-5;
    var off: usize = 0;
    for (x, y) |v, *w| {
        for (0..2) |_| {
            if (for (v.p, w.p) |g, h| {
                if (@abs(g[0] - h[0]) > by or @abs(g[1] - h[1]) > by or @abs(g[2] - h[2]) > by) break false;
            } else true) break;
            std.mem.rotate([3]f32, &w.p, 1);
            std.mem.rotate([3]f32, &w.n, 1);
        }
        for (0..3) |i| try near(v.p[i], w.p[i], by);
        for (v.n, w.n) |g, h| off += @intFromBool(scene.dot(g, h) < 0.99 and scene.dot(g, g) > 0 and scene.dot(h, h) > 0);
    }
    const part = @as(f32, @floatFromInt(off)) / @as(f32, @floatFromInt(@max(1, x.len * 3)));
    if (part > normals) {
        std.debug.print("{d} of {d} normals differ\n", .{ off, x.len * 3 });
        return error.Normals;
    }
}
pub fn sameBody(p: *const scene.Scene, q: *const scene.Scene) !void {
    try t.expectEqual(p.triangles(), q.triangles());
    try near(p.bounds().lo, q.bounds().lo, 1e-4);
    try near(p.bounds().hi, q.bounds().hi, 1e-4);
    const x = measured(p);
    const y = measured(q);
    for (x, y) |v, w| try t.expectApproxEqRel(v, w, 1e-4);
}
fn measured(s: *const scene.Scene) [2]f64 {
    var o: [2]f64 = .{ 0, 0 };
    for (s.meshes.items) |m| for (m.faces) |f| {
        const c = [3][3]f32{ m.points[f.v[0]], m.points[f.v[1]], m.points[f.v[2]] };
        const n = scene.across(c);
        o[0] += @sqrt(scene.dot(n, n));
        o[1] += scene.dot(n, c[0]);
    };
    return o;
}
const Corners = struct { p: [3][3]f32, n: [3][3]f32 };
fn corners(a: std.mem.Allocator, s: *const scene.Scene) ![]Corners {
    var o: std.ArrayListUnmanaged(Corners) = .empty;
    for (s.meshes.items) |m| for (0..s.materials.items.len + 1) |k| for (m.faces) |f| {
        if ((f.material orelse s.materials.items.len) != k) continue;
        var c: Corners = .{ .p = undefined, .n = f.n };
        for (&c.p, f.v) |*v, i| v.* = m.points[i];
        try o.append(a, c);
    };
    return o.toOwnedSlice(a);
}

// At whole frames only: .3ds has no keys between them
pub fn moved(p: *const scene.Scene, q: *const scene.Scene) f32 {
    return movedBy(p, q, 1);
}
pub fn movedBy(p: *const scene.Scene, q: *const scene.Scene, frame: f32) f32 {
    const size = scene.sub(p.bounds().hi, p.bounds().lo);
    const by = @max(size[0], size[1], size[2], 1e-20);
    var worst: f32 = 0;
    const step = frame * p.rate / 30;
    const steps: usize = @intFromFloat(@min(600, @floor(p.length() / step + 0.01)));
    for (0..steps + 1) |k| {
        const time = @as(f32, @floatFromInt(k)) * step;
        var i: usize = 0;
        var j: usize = 0;
        var first = true;
        var y = motion.one;
        for (p.meshes.items) |*m| {
            const x = m.place(time);
            for (m.faces) |f| {
                while (j == q.meshes.items[i].faces.len) {
                    i += 1;
                    j = 0;
                }
                const n = &q.meshes.items[i];
                if (j == 0 or first) y = n.place(time / p.rate * q.rate);
                first = false;
                for (f.v, n.faces[j].v) |v, w| {
                    const d = scene.sub(motion.point(m.points[v], &x), motion.point(n.points[w], &y));
                    worst = @max(worst, @sqrt(scene.dot(d, d)) / by);
                }
                j += 1;
            }
        }
    }
    return worst;
}
