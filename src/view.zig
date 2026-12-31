const std = @import("std");
const scene = @import("scene.zig");
const motion = @import("motion.zig");
const V3 = [3]f32;

pub const Camera = struct {
    at: V3 = .{ 0, 0, 0 },
    yaw: f32 = 30, // degrees
    pitch: f32 = 18,
    roll: f32 = 0,
    far: f32 = 250,

    pub const tangent = 0.41421356; // of half the 45-degree field of view

    pub fn axes(c: *const Camera) [3]V3 {
        const a = std.math.degreesToRadians(c.yaw);
        const b = std.math.degreesToRadians(c.pitch);
        const f = V3{ @sin(a) * @cos(b), -@sin(b), @cos(a) * @cos(b) };
        const level = V3{ @cos(a), 0, -@sin(a) };
        const w = std.math.degreesToRadians(c.roll);
        const r = along(.{ level[0] * @cos(w), 0, level[2] * @cos(w) }, scene.cross(f, level), @sin(w));
        return .{ r, scene.cross(f, r), f };
    }
    pub fn aimed(c: Camera, r: V3, f: V3) Camera {
        var o = c;
        const flat = std.math.hypot(f[0], f[2]);
        const a = if (flat > 1e-5) std.math.atan2(f[0], f[2]) else std.math.atan2(-r[2], r[0]);
        o.pitch = std.math.radiansToDegrees(std.math.atan2(-f[1], flat));
        o.yaw = @mod(std.math.radiansToDegrees(a), 360);
        const level = V3{ @cos(a), 0, -@sin(a) };
        o.roll = std.math.radiansToDegrees(std.math.atan2(scene.dot(r, scene.cross(f, level)), scene.dot(r, level)));
        if (@abs(o.roll) < 1e-4) o.roll = 0;
        return o;
    }
    pub fn from(c: Camera, side: V3) Camera {
        const n = scene.unit(side);
        const x = c.axes();
        const b = V3{ -x[2][0], -x[2][1], -x[2][2] };
        const by = scene.dot(b, n);
        const axis = scene.cross(b, n);
        const long = @sqrt(scene.dot(axis, axis));
        const up = if (long < 1e-4 or by < -0.999) x[1] else rotated(x[1], scene.unit(axis), std.math.atan2(long, by));
        const straight = @max(@abs(n[0]), @abs(n[1]), @abs(n[2])) > 0.99;
        var best = up;
        var most: f32 = -2;
        for (0..27) |i| {
            const v = V3{ @as(f32, @floatFromInt(i % 3)) - 1, @as(f32, @floatFromInt(i / 3 % 3)) - 1, @as(f32, @floatFromInt(i / 9)) - 1 };
            const size = scene.dot(v, v);
            if (size < 0.5 or size > @as(f32, if (straight) 1.1 else 2.1) or @abs(scene.dot(v, n)) > 1e-4) continue;
            const q = scene.unit(v);
            const fits = scene.dot(q, up) + q[1] * 2e-3 + q[2] * std.math.sign(n[1]) * 1e-3;
            if (fits > most) {
                most = fits;
                best = q;
            }
        }
        const f = V3{ -n[0], -n[1], -n[2] };
        return c.aimed(scene.cross(best, f), f);
    }
    pub fn place(c: *const Camera) V3 {
        return along(c.at, c.axes()[2], -c.far);
    }
    pub fn seen(c: *const Camera, p: V3) V3 {
        const d = scene.sub(p, c.place());
        const x = c.axes();
        return .{ scene.dot(d, x[0]), scene.dot(d, x[1]), scene.dot(d, x[2]) };
    }
    pub fn ray(c: *const Camera, x: f32, y: f32) V3 {
        const a = c.axes();
        return scene.unit(along(along(a[2], a[0], x * tangent), a[1], y * tangent));
    }

    pub fn turn(c: *Camera, dx: f32, dy: f32, about: V3) void {
        const v = c.seen(about);
        const by = std.math.hypot(dx, dy);
        if (by == 0) return;
        const w = c.axes();
        const axis = scene.unit(along(.{ w[1][0] * dx, w[1][1] * dx, w[1][2] * dx }, w[0], dy));
        const angle = std.math.degreesToRadians(by);
        c.* = c.aimed(rotated(w[0], axis, angle), rotated(w[2], axis, angle));
        const x = c.axes();
        var p = about;
        for (0..3) |i| p = along(p, x[i], -v[i]);
        c.at = along(p, x[2], c.far);
    }
    pub fn zoom(c: *Camera, by: f32, to: V3) void {
        const far = std.math.clamp(c.far * by, 0.5, 4000);
        const k = far / c.far;
        c.far = far;
        for (&c.at, to) |*v, q| v.* = q + (v.* - q) * k;
    }
    pub fn move(c: *Camera, x: f32, y: f32, away: f32) void {
        const a = c.axes();
        const k = 2 * tangent * @max(away, 0.1);
        c.at = along(along(c.at, a[0], -x * k), a[1], y * k);
    }

    pub fn between(c: Camera, d: Camera, k: f32) Camera {
        var o: Camera = undefined;
        for (0..3) |i| o.at[i] = c.at[i] + (d.at[i] - c.at[i]) * k;
        o.far = c.far * std.math.pow(f32, d.far / c.far, k);
        const p: motion.Pose = .{ .turn = motion.slerp(turnOf(c), turnOf(d), k) };
        const q = p.matrix();
        return o.aimed(q[0][0..3].*, q[2][0..3].*);
    }
};

pub const Hub = struct {
    middle: V3 = .{ 0, 0, 0 },
    reach: f32 = 0,
    at: V3 = .{ 0, 0, 0 },
    turned: ?Camera = null,

    pub fn kept(h: *const Hub, c: *const Camera, wide: f32) ?V3 {
        if (h.turned) |t| if (std.meta.eql(t, c.*)) return h.at;
        const v = c.seen(h.middle);
        const edge = Camera.tangent * v[2];
        return if (v[2] > 0 and h.reach < 2 * edge and @abs(v[0]) < edge * wide and @abs(v[1]) < edge) h.middle else null;
    }
    pub fn ahead(h: *const Hub, c: *const Camera) V3 {
        const z = c.seen(h.middle)[2];
        return along(c.place(), c.axes()[2], if (z > 0) z else c.far);
    }
    pub fn turn(h: *Hub, c: *Camera, x: f32, y: f32, about: V3) void {
        c.turn(x, y, about);
        h.at = about;
        h.turned = c.*;
    }
};

fn turnOf(c: Camera) [4]f32 {
    var q = motion.one;
    for (c.axes(), q[0..3]) |v, *r| r[0..3].* = v;
    return motion.Pose.of(&q).turn;
}
fn rotated(v: V3, axis: V3, angle: f32) V3 {
    const c = @cos(angle);
    const k = scene.dot(axis, v) * (1 - c);
    return along(along(.{ v[0] * c, v[1] * c, v[2] * c }, scene.cross(axis, v), @sin(angle)), axis, k);
}

pub fn along(p: V3, d: V3, k: f32) V3 {
    return .{ p[0] + d[0] * k, p[1] + d[1] * k, p[2] + d[2] * k };
}

pub fn meets(from: V3, way: V3, p: [3]V3) ?f32 {
    const e = scene.sub(p[1], p[0]);
    const f = scene.sub(p[2], p[0]);
    const h = scene.cross(way, f);
    const d = scene.dot(e, h);
    if (@abs(d) < 1e-20) return null;
    const s = scene.sub(from, p[0]);
    const u = scene.dot(s, h) / d;
    if (u < 0 or u > 1) return null;
    const q = scene.cross(s, e);
    const v = scene.dot(way, q) / d;
    if (v < 0 or u + v > 1) return null;
    const t = scene.dot(f, q) / d;
    return if (t > 0) t else null;
}

test "what is held stays in its place" {
    const near = @import("compare.zig").near;
    var c: Camera = .{ .at = .{ 1, 2, 3 }, .far = 50 };
    const p = V3{ 7, -4, 9 };
    const was = c.seen(p);
    c.turn(40, 25, p);
    try near(c.seen(p), was, 1e-3);
    c.zoom(0.5, p);
    const now = c.seen(p);
    try near([2]f32{ now[0] / now[2], now[1] / now[2] }, .{ was[0] / was[2], was[1] / was[2] }, 1e-4);
    const w = c.ray(now[0] / now[2] / Camera.tangent, now[1] / now[2] / Camera.tangent);
    try near(w, scene.unit(scene.sub(p, c.place())), 1e-4);
}

test "turning keeps its center until the view moves" {
    const near = @import("compare.zig").near;
    var c: Camera = .{ .far = 240 };
    var h: Hub = .{ .reach = 100 };
    const was = c.seen(h.middle);
    for (0..50) |_| h.turn(&c, 31, -17, h.kept(&c, 1.5).?);
    try near(c.seen(h.middle), was, 0.01);
    c.move(0.1, 0.1, 240);
    try near(h.kept(&c, 1.5).?, h.middle, 0);

    c.zoom(0.1, .{ 60, 10, 20 });
    try std.testing.expect(h.kept(&c, 1.5) == null);
    const p = V3{ 60, 10, 20 };
    h.turn(&c, 180, 0, p);
    try near(h.kept(&c, 1.5).?, p, 0);
    c.move(0.1, 0, 20);
    try std.testing.expect(h.kept(&c, 1.5) == null);
}

test "it turns all the way round, both ways" {
    const near = @import("compare.zig").near;
    for ([2][2]f32{ .{ 7, 0 }, .{ 0, 7 } }) |by| {
        var c: Camera = .{};
        const from = c.place();
        for (0..360) |_| {
            const was = c.axes()[2];
            c.turn(by[0], by[1], .{ 0, 0, 0 });
            const l = scene.sub(c.axes()[2], was);
            try std.testing.expect(@sqrt(scene.dot(l, l)) > 0.1);
        }
        try near(c.place(), from, 0.05);
    }
}

test "a side of the wheel turns the view by the least angle" {
    const near = @import("compare.zig").near;
    var c: Camera = .{ .yaw = 0, .pitch = 0 };
    c = c.from(.{ 1, 0, 0 });
    try near(c.axes()[1], .{ 0, 1, 0 }, 1e-5);
    c = c.from(.{ 0, 1, 0 });
    try near(c.axes()[1], .{ -1, 0, 0 }, 1e-5);
    c = c.from(.{ 0, 0, 1 });
    try near(c.axes()[1], .{ -1, 0, 0 }, 1e-5);
    c = c.from(.{ 0, 1, 1 });
    try near(c.axes()[1], .{ -1, 0, 0 }, 1e-5);
    const a: Camera = .{};
    const b = a.from(.{ 0, -1, 0 });
    try near(a.between(b, 0).axes()[0], a.axes()[0], 1e-4);
    try near(a.between(b, 1).axes()[0], b.axes()[0], 1e-4);
}
