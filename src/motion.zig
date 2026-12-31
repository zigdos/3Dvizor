// Row vectors: a point times its matrix
const std = @import("std");
const scene = @import("scene.zig");

pub const Matrix = [4][4]f32;
pub const one: Matrix = .{ .{ 1, 0, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 0, 0, 1 } };

pub const Pose = struct {
    turn: [4]f32 = .{ 1, 0, 0, 0 }, // w, x, y, z
    size: [3]f32 = .{ 1, 1, 1 },
    place: [3]f32 = .{ 0, 0, 0 },

    pub fn matrix(p: Pose) Matrix {
        const w, const x, const y, const z = p.turn;
        var m: Matrix = .{
            .{ 1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y), 0 },
            .{ 2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x), 0 },
            .{ 2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y), 0 },
            .{ p.place[0], p.place[1], p.place[2], 1 },
        };
        for (0..3) |i| for (0..3) |j| {
            m[i][j] *= p.size[i];
        };
        return m;
    }

    pub fn of(m: *const Matrix) Pose {
        var r: [3][3]f32 = undefined;
        var p: Pose = .{ .place = m[3][0..3].* };
        for (0..3) |i| {
            const v = m[i][0..3].*;
            p.size[i] = @sqrt(scene.dot(v, v));
            r[i] = if (p.size[i] > 1e-12) scene.unit(v) else one[i][0..3].*;
        }
        // Mirrored: one size is negative:
        if (scene.dot(scene.cross(r[0], r[1]), r[2]) < 0) {
            r[0] = .{ -r[0][0], -r[0][1], -r[0][2] };
            p.size[0] = -p.size[0];
        }
        const d = [3]f32{ r[0][0], r[1][1], r[2][2] };
        const sum = d[0] + d[1] + d[2];
        var q: [4]f32 = undefined;
        if (sum > 0) {
            const k = @sqrt(sum + 1) * 2;
            q = .{ k / 4, (r[2][1] - r[1][2]) / k, (r[0][2] - r[2][0]) / k, (r[1][0] - r[0][1]) / k };
        } else {
            const i: usize = if (d[0] > d[1] and d[0] > d[2]) 0 else if (d[1] > d[2]) 1 else 2;
            const j = (i + 1) % 3;
            const l = (i + 2) % 3;
            const k = @sqrt(@max(1e-12, 1 + d[i] - d[j] - d[l])) * 2;
            q[0] = (r[l][j] - r[j][l]) / k;
            q[1 + i] = k / 4;
            q[1 + j] = (r[j][i] + r[i][j]) / k;
            q[1 + l] = (r[l][i] + r[i][l]) / k;
        }
        p.turn = normal(q);
        return p;
    }

    pub fn between(p: Pose, q: Pose, k: f32) Pose {
        var o: Pose = undefined;
        for (0..3) |i| {
            o.size[i] = p.size[i] + (q.size[i] - p.size[i]) * k;
            o.place[i] = p.place[i] + (q.place[i] - p.place[i]) * k;
        }
        o.turn = slerp(p.turn, q.turn, k);
        return o;
    }
};

pub const Key = struct { time: f32, pose: Pose };

pub fn at(keys: []const Key, time: f32) Pose {
    var lo: usize = 0;
    var hi = keys.len;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (keys[mid].time <= time) lo = mid else hi = mid;
    }
    if (lo + 1 >= keys.len or time <= keys[lo].time) return keys[lo].pose;
    return keys[lo].pose.between(keys[lo + 1].pose, (time - keys[lo].time) / (keys[lo + 1].time - keys[lo].time));
}

pub fn mul(x: *const Matrix, y: *const Matrix) Matrix {
    var o: Matrix = undefined;
    for (0..4) |i| for (0..4) |j| {
        o[i][j] = 0;
        for (0..4) |k| o[i][j] += x[i][k] * y[k][j];
    };
    return o;
}
pub fn point(p: [3]f32, m: *const Matrix) [3]f32 {
    var o: [3]f32 = undefined;
    for (&o, 0..) |*v, i| v.* = p[0] * m[0][i] + p[1] * m[1][i] + p[2] * m[2][i] + m[3][i];
    return o;
}
pub fn direction(p: [3]f32, m: *const Matrix) [3]f32 {
    var o: [3]f32 = undefined;
    for (&o, 0..) |*v, i| v.* = p[0] * m[0][i] + p[1] * m[1][i] + p[2] * m[2][i];
    return o;
}
pub fn inverse(m: *const Matrix) ?Matrix {
    const x = m[0][0..3].*;
    const y = m[1][0..3].*;
    const z = m[2][0..3].*;
    const c = [3][3]f32{ scene.cross(y, z), scene.cross(z, x), scene.cross(x, y) };
    const d = scene.dot(x, c[0]);
    if (!std.math.isFinite(d) or @abs(d) < 1e-30) return null;
    var o = one;
    for (0..3) |i| for (0..3) |j| {
        o[i][j] = c[j][i] / d;
    };
    const t = direction(m[3][0..3].*, &o);
    for (0..3) |i| o[3][i] = -t[i];
    return o;
}
pub fn finite(m: *const Matrix) bool {
    for (m) |r| for (r) |v| if (!std.math.isFinite(v)) return false;
    return true;
}

pub fn normal(q: [4]f32) [4]f32 {
    const l = @sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
    if (!(l > 0) or !std.math.isFinite(l)) return .{ 1, 0, 0, 0 };
    return .{ q[0] / l, q[1] / l, q[2] / l, q[3] / l };
}
pub fn slerp(p: [4]f32, q0: [4]f32, k: f32) [4]f32 {
    var q = q0;
    var c = p[0] * q[0] + p[1] * q[1] + p[2] * q[2] + p[3] * q[3];
    if (c < 0) {
        c = -c;
        for (&q) |*v| v.* = -v.*;
    }
    var a = 1 - k;
    var b = k;
    if (c < 0.9995) {
        const w = std.math.acos(c);
        a = @sin((1 - k) * w) / @sin(w);
        b = @sin(k * w) / @sin(w);
    }
    var o: [4]f32 = undefined;
    for (&o, p, q) |*v, x, y| v.* = a * x + b * y;
    return normal(o);
}

// Rest only turns and places; sizes are in the keys
pub fn settle(m: *scene.Mesh, rest: *const Matrix, keys: []Key) void {
    const p = Pose.of(rest);
    for (keys) |*k| for (&k.pose.size, p.size) |*v, s| {
        v.* = if (@abs(s) > 1e-12) v.* / s else 1;
    };
    // q and -q are the same turn; take the nearer one:
    for (1..keys.len) |i| {
        const q = &keys[i].pose.turn;
        const b = keys[i - 1].pose.turn;
        if (q[0] * b[0] + q[1] * b[1] + q[2] * b[2] + q[3] * b[3] < 0) for (q) |*v| {
            v.* = -v.*;
        };
    }
    m.rest = p.matrix();
    const turned: Pose = .{ .turn = p.turn, .place = p.place };
    m.rest = turned.matrix();
    m.keys = keys;
}

// Samples nested frames; adds keys where turns follow curves
pub fn follow(al: std.mem.Allocator, all: std.mem.Allocator, m: *scene.Mesh, rest: *const Matrix, from: anytype, frame: u32, times: []f32, curves: bool) !void {
    if (times.len == 0 or inverse(rest) == null) return;
    std.sort.pdq(f32, times, {}, std.sort.asc(f32));
    m.rest = rest.*;
    const radius = m.radius();
    const by = @max(radius, 1e-6) * 5e-4;
    var keys: std.ArrayListUnmanaged(Key) = .empty;
    defer keys.deinit(al);
    for (times) |t| {
        if (keys.items.len > 0 and keys.getLast().time == t) continue;
        const p = try from.pose(frame, t) orelse {
            m.rest = one;
            return;
        };
        if (curves and keys.items.len > 0) try fill(al, from, &keys, frame, .{ .time = t, .pose = p }, radius, by, 0);
        try keys.append(al, .{ .time = t, .pose = p });
    }
    settle(m, rest, try all.dupe(Key, keys.items));
    if (m.keys.len > 1) {
        for (m.keys[1..]) |k| {
            if (apart(k.pose, m.keys[0].pose, radius) > by * 0.01) break;
        } else m.keys.len = 1;
    }
}
fn fill(al: std.mem.Allocator, x: anytype, keys: *std.ArrayListUnmanaged(Key), frame: u32, to: Key, radius: f32, by: f32, deep: u32) !void {
    const from = keys.getLast();
    const mid = (from.time + to.time) / 2;
    if (deep > 5 or x.full() or mid <= from.time or mid >= to.time) return;
    const p = try x.pose(frame, mid) orelse return;
    if (apart(p, from.pose.between(to.pose, 0.5), radius) <= by) return;
    const k: Key = .{ .time = mid, .pose = p };
    try fill(al, x, keys, frame, k, radius, by, deep + 1);
    try keys.append(al, k);
    try fill(al, x, keys, frame, to, radius, by, deep + 1);
}

pub fn apart(p: Pose, q: Pose, radius: f32) f32 {
    const x = p.matrix();
    const y = q.matrix();
    var d: f32 = 0;
    for (0..3) |i| {
        d = @max(d, @abs(x[3][i] - y[3][i]));
        for (0..3) |j| d = @max(d, @abs(x[i][j] - y[i][j]) * radius);
    }
    return d;
}

// Drops the keys that interpolation gives anyway
pub fn fewer(a: std.mem.Allocator, keys: []const Key, radius: f32, by: f32) ![]Key {
    var o: std.ArrayListUnmanaged(Key) = .empty;
    if (keys.len == 0) return o.items;
    try o.append(a, keys[0]);
    var from: usize = 0;
    while (from + 1 < keys.len) {
        var to = from + 1;
        grow: while (to + 1 < keys.len and to - from < 60) {
            const next = to + 1;
            for (from + 1..next) |i| {
                const k = (keys[i].time - keys[from].time) / (keys[next].time - keys[from].time);
                if (apart(keys[from].pose.between(keys[next].pose, k), keys[i].pose, radius) > by) break :grow;
            }
            to = next;
        }
        try o.append(a, keys[to]);
        from = to;
    }
    if (o.items.len == 2 and apart(o.items[0].pose, o.items[1].pose, radius) <= by) o.items.len = 1;
    return o.items;
}

// .3ds has keys only at whole 30ths of a second
pub fn frames(a: std.mem.Allocator, keys: []const Key, rate: f32) ![]Key {
    var o: std.ArrayListUnmanaged(Key) = .empty;
    if (keys.len == 0) return o.items;
    const k = 30 / rate;
    const whole = for (keys) |q| {
        if (@abs(q.time * k - @round(q.time * k)) > 0.02) break false;
    } else true;
    if (whole) {
        if (@round(keys[0].time * k) > 0) try o.append(a, .{ .time = 0, .pose = keys[0].pose });
        for (keys) |q| {
            const t = @max(0, @round(q.time * k));
            if (o.items.len > 0 and o.getLast().time >= t) o.items.len -= 1;
            try o.append(a, .{ .time = t, .pose = q.pose });
        }
        return o.items;
    }
    const end = @min(200000, @ceil(keys[keys.len - 1].time * k));
    var t: f32 = 0;
    while (t <= end) : (t += 1) try o.append(a, .{ .time = t, .pose = at(keys, t / k) });
    return o.items;
}

pub fn still(keys: []const Key, comptime part: []const u8) bool {
    const first = @field(keys[0].pose, part);
    var most: f32 = 0;
    for (first) |v| most = @max(most, @abs(v));
    for (keys) |k| for (@field(k.pose, part), first) |v, w| if (@abs(v - w) > most * 2e-6) return false;
    return true;
}
