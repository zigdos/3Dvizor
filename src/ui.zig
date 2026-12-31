// Sizes are in points of 96 DPI, times s
const std = @import("std");
const bz = @import("basicz").bz;

pub fn mix(a: u32, b: u32, k: f32) u32 {
    const t: u32 = @intFromFloat(std.math.clamp(k, 0, 1) * 256);
    const rb = ((a & 0xFF00FF) * (256 - t) + (b & 0xFF00FF) * t) >> 8;
    const g = ((a & 0xFF00) * (256 - t) + (b & 0xFF00) * t) >> 8;
    return (rb & 0xFF00FF) | (g & 0xFF00);
}

pub const theme = struct {
    pub const bar = 0x23272E;
    pub const panel = 0x2A2F37;
    pub const raised = 0x363C46;
    pub const line = 0x3D444F;
    pub const field = 0x1C2026;
    pub const text = 0xE8EBEF;
    pub const dim = 0x98A1AE;
    pub const accent = 0x3B8EEA;
    pub const green = 0x3FB37F;
    pub const red = 0xE0605A;
    pub const orange = 0xF0A040;
};

pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,

    pub fn has(r: Rect, x: f32, y: f32) bool {
        return x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h;
    }
    pub fn inset(r: Rect, d: f32) Rect {
        return .{ .x = r.x + d, .y = r.y + d, .w = r.w - 2 * d, .h = r.h - 2 * d };
    }
};

pub const Font = @typeInfo(@typeInfo(@TypeOf(bz.picture.ownFont)).@"fn".return_type.?).optional.child;

pub const Canvas = struct {
    px: []u32,
    w: i32,
    h: i32,
    font: Font,

    const Box = struct { x0: usize, x1: usize, y0: usize, y1: usize };
    fn box(c: *const Canvas, x0: f32, y0: f32, x1: f32, y1: f32) ?Box {
        const w: f32 = @floatFromInt(c.w);
        const h: f32 = @floatFromInt(c.h);
        const b: Box = .{
            .x0 = @intFromFloat(std.math.clamp(@floor(x0), 0, w)),
            .x1 = @intFromFloat(std.math.clamp(@ceil(x1), 0, w)),
            .y0 = @intFromFloat(std.math.clamp(@floor(y0), 0, h)),
            .y1 = @intFromFloat(std.math.clamp(@ceil(y1), 0, h)),
        };
        return if (b.x0 < b.x1 and b.y0 < b.y1) b else null;
    }
    fn row(c: *Canvas, y: usize) []u32 {
        const w: usize = @intCast(c.w);
        return c.px[y * w ..][0..w];
    }

    pub fn fill(c: *Canvas, r: Rect, color: u32) void {
        const b = c.box(@round(r.x), @round(r.y), @round(r.x + r.w), @round(r.y + r.h)) orelse return;
        for (b.y0..b.y1) |y| @memset(c.row(y)[b.x0..b.x1], color);
    }
    pub fn round(c: *Canvas, r: Rect, radius: f32, color: u32, alpha: f32) void {
        const b = c.box(r.x, r.y, r.x + r.w, r.y + r.h) orelse return;
        const hw = r.w / 2;
        const hh = r.h / 2;
        const q = @min(radius, hw, hh);
        for (b.y0..b.y1) |y| {
            const dy = @abs(@as(f32, @floatFromInt(y)) + 0.5 - r.y - hh) - hh + q;
            const line_ = c.row(y);
            for (b.x0..b.x1) |x| {
                const dx = @abs(@as(f32, @floatFromInt(x)) + 0.5 - r.x - hw) - hw + q;
                const d = if (dx > 0 and dy > 0) @sqrt(dx * dx + dy * dy) - q else @max(dx, dy) - q;
                const cover = std.math.clamp(0.5 - d, 0, 1) * alpha;
                if (cover > 0) line_[x] = mix(line_[x], color, cover);
            }
        }
    }
    pub fn line(c: *Canvas, x0: f32, y0: f32, x1: f32, y1: f32, half: f32, color: u32, alpha: f32) void {
        const r = half + 1;
        const b = c.box(@min(x0, x1) - r, @min(y0, y1) - r, @max(x0, x1) + r, @max(y0, y1) + r) orelse return;
        const dx = x1 - x0;
        const dy = y1 - y0;
        const long = @sqrt(dx * dx + dy * dy);
        const over = 1 / @max(long * long, 1e-9);
        for (b.y0..b.y1) |y| {
            const py = @as(f32, @floatFromInt(y)) + 0.5;
            var from: usize = b.x0;
            var to: usize = b.x1;
            if (@abs(dy) > 0.01) {
                const x = x0 + (py - y0) * dx / dy;
                const side = r * long / @abs(dy);
                from = @max(from, @as(usize, @intFromFloat(std.math.clamp(@floor(x - side), 0, @as(f32, @floatFromInt(c.w))))));
                to = @min(to, @as(usize, @intFromFloat(std.math.clamp(@ceil(x + side), 0, @as(f32, @floatFromInt(c.w))))));
            }
            if (from >= to) continue;
            const line_ = c.row(y);
            for (from..to) |x| {
                const px = @as(f32, @floatFromInt(x)) + 0.5;
                const t = std.math.clamp(((px - x0) * dx + (py - y0) * dy) * over, 0, 1);
                const ex = px - x0 - dx * t;
                const ey = py - y0 - dy * t;
                const cover = half + 0.5 - @sqrt(ex * ex + ey * ey);
                if (cover > 0) line_[x] = mix(line_[x], color, @min(1, cover) * alpha);
            }
        }
    }
    pub fn dot(c: *Canvas, x: f32, y: f32, r: f32, color: u32) void {
        c.round(.{ .x = x - r, .y = y - r, .w = r * 2, .h = r * 2 }, r, color, 1);
    }
    pub fn text(c: *Canvas, x: f32, y: f32, size: f32, s: []const u8, color: u32) void {
        _ = c.write(x, y, size, s, color, false, c.w);
    }
    pub fn textIn(c: *Canvas, r: Rect, size: f32, s: []const u8, color: u32) void {
        _ = c.write(r.x, r.y + (r.h - size) / 2, size, s, color, false, @intFromFloat(r.x + r.w));
    }
    pub fn centered(c: *Canvas, r: Rect, size: f32, s: []const u8, color: u32) void {
        c.text(r.x + @max(0, (r.w - c.width(size, s)) / 2), r.y + (r.h - size) / 2, size, s, color);
    }
    pub fn bold(c: *Canvas, x: f32, y: f32, size: f32, s: []const u8, color: u32) void {
        _ = c.write(x, y, size, s, color, true, c.w);
    }
    fn write(c: *Canvas, x: f32, y: f32, size: f32, s: []const u8, color: u32, heavy: bool, limit: i32) f32 {
        var pen = x;
        const top: i32 = @intFromFloat(@round(y));
        var it = (std.unicode.Utf8View.init(s) catch return 0).iterator();
        while (it.nextCodepoint()) |u| {
            const g = c.font.get(u, @intFromFloat(@round(size)), heavy, false);
            const gx = @as(i32, @intFromFloat(@round(pen))) + g.x;
            if (gx + g.w > limit) break;
            const gw: usize = @intCast(g.w);
            for (0..@intCast(g.h)) |i| {
                const py = top + g.y + @as(i32, @intCast(i));
                if (py < 0 or py >= c.h) continue;
                const line_ = c.row(@intCast(py));
                for (g.cover[i * gw ..][0..gw], 0..) |v, j| {
                    const px = gx + @as(i32, @intCast(j));
                    if (v == 0 or px < 0 or px >= c.w) continue;
                    const q = &line_[@intCast(px)];
                    q.* = mix(q.*, color, @as(f32, @floatFromInt(v)) / 255);
                }
            }
            pen += g.advance;
        }
        return pen - x;
    }
    pub fn width(c: *Canvas, size: f32, s: []const u8) f32 {
        var w: f32 = 0;
        var it = (std.unicode.Utf8View.init(s) catch return 0).iterator();
        while (it.nextCodepoint()) |u| w += c.font.get(u, @intFromFloat(@round(size)), false, false).advance;
        return w;
    }
};

pub const Icon = enum {
    open,
    save,
    fit,
    turn,
    move,
    wire,
    sides,
    parts,
    done,
    eye,
    hidden,
    folder,
    file,
    up,
    drive,
    play,
    pause,
    settings,
    about,

    // In a 24 x 24 square: M moves, L or nothing draws, O is a ring,
    // A an arc: its radius first, negative for the other way
    fn path(i: Icon) []const u8 {
        return switch (i) {
            .open => "M3 19 L3 5 9 5 11 8 19 8 19 11 M3 19 L6 11 22 11 19 19 3 19",
            .save => "M4 4 L17 4 20 7 20 20 4 20 4 4 M8 4 L8 9 15 9 15 4 M7 20 L7 13 17 13 17 20",
            .fit => "M3 8 L3 3 8 3 M16 3 L21 3 21 8 M21 16 L21 21 16 21 M8 21 L3 21 3 16 M8 8 L16 8 16 16 8 16 8 8",
            .turn => "M20 12 A8 12 20 A8 4 12 A8 12 4 A8 18.93 8 M19 3 L19 8 14 8",
            .move => "M12 2 L12 22 M2 12 L22 12 M9 5 L12 2 15 5 M9 19 L12 22 15 19 M5 9 L2 12 5 15 M19 9 L22 12 19 15",
            .wire => "M12 2 L21 7 21 17 12 22 3 17 3 7 12 2 M3 7 L12 12 21 7 M12 12 L12 22 M3 7 L12 22 M12 2 L12 12",
            .sides => "M4 7 L12 3 12 17 4 21 4 7 M12 6 L20 3 20 17 12 20",
            .parts => "M4 6 L6 6 M10 6 L20 6 M4 12 L6 12 M10 12 L20 12 M4 18 L6 18 M10 18 L20 18",
            .done => "M4 13 L9 18 20 6",
            .eye => "M2 12 A10.94 22 12 A10.94 2 12 O12 12 3",
            .hidden => "M2 12 A10.94 22 12 A10.94 2 12 O12 12 3 M4 20 L20 4",
            .folder => "M3 19 L3 5 9 5 11 8 21 8 21 19 3 19",
            .file => "M12 3 L20 7.5 20 16.5 12 21 4 16.5 4 7.5 12 3 M4 7.5 L12 12 20 7.5 M12 12 L12 21",
            .up => "M12 20 L12 4 M6 10 L12 4 18 10",
            .drive => "M3 8 L21 8 21 17 3 17 3 8 M16 12.5 L18 12.5",
            .play => "M7 4 L19 12 7 20 7 4",
            .settings => "M3 7 L12 7 M18 7 L21 7 O15 7 3 M3 17 L6 17 M12 17 L21 17 O9 17 3",
            .about => "O12 12 9 M12 11 L12 17 M12 7 L12 7.6",
            .pause => "M8 5 L8 19 M9 5 L9 19 M15 5 L15 19 M16 5 L16 19",
        };
    }
};

const Stroke = struct {
    const most = 192;
    var cover: [most * most]u8 = undefined;
    side: usize,
    half: f32,

    fn begin(size: f32, half: f32) Stroke {
        const side: usize = @min(most, @as(usize, @intFromFloat(@ceil(size))) + 5);
        @memset(cover[0 .. side * side], 0);
        return .{ .side = side, .half = half };
    }
    fn mark(t: *const Stroke, shape: anytype, lo: [2]f32, hi: [2]f32) void {
        const r = t.half + 1;
        const end: f32 = @floatFromInt(t.side);
        var a: [2]usize = undefined;
        var b: [2]usize = undefined;
        for (0..2) |i| {
            a[i] = @intFromFloat(std.math.clamp(@floor(lo[i] - r), 0, end));
            b[i] = @intFromFloat(std.math.clamp(@ceil(hi[i] + r), 0, end));
        }
        for (a[1]..@max(a[1], b[1])) |y| for (a[0]..@max(a[0], b[0])) |x| {
            const d = shape.far(.{ @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5 });
            const q = &cover[y * t.side + x];
            q.* = @max(q.*, @as(u8, @intFromFloat(255 * std.math.clamp(t.half + 0.5 - d, 0, 1))));
        };
    }
    fn line(t: *const Stroke, a: [2]f32, b: [2]f32) void {
        t.mark(Straight{ .a = a, .b = b }, .{ @min(a[0], b[0]), @min(a[1], b[1]) }, .{ @max(a[0], b[0]), @max(a[1], b[1]) });
    }
    fn circle(t: *const Stroke, o: [2]f32, r: f32) void {
        t.mark(Round{ .o = o, .r = r }, .{ o[0] - r, o[1] - r }, .{ o[0] + r, o[1] + r });
    }
    fn arc(t: *const Stroke, a: [2]f32, b: [2]f32, radius: f32) void {
        const r = @abs(radius);
        const dx = b[0] - a[0];
        const dy = b[1] - a[1];
        const long = @sqrt(dx * dx + dy * dy);
        const h = std.math.copysign(@sqrt(@max(0, r * r - long * long / 4)), radius) / long;
        const o = [2]f32{ (a[0] + b[0]) / 2 - dy * h, (a[1] + b[1]) / 2 + dx * h };
        const from = std.math.atan2(a[1] - o[1], a[0] - o[0]);
        var turn = @mod(std.math.atan2(b[1] - o[1], b[0] - o[0]) - from, std.math.tau);
        if (radius < 0) turn -= std.math.tau;
        const n: usize = @intFromFloat(@ceil(@abs(turn) * 4 * @sqrt(r)));
        var last = a;
        for (1..n + 1) |i| {
            const w = from + turn * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
            const p = [2]f32{ o[0] + r * @cos(w), o[1] + r * @sin(w) };
            t.line(last, p);
            last = p;
        }
    }
    fn draw(t: *const Stroke, c: *Canvas, x: i32, y: i32, color: u32) void {
        for (0..t.side) |v| for (0..t.side) |h| {
            const px = x + @as(i32, @intCast(h));
            const py = y + @as(i32, @intCast(v));
            const k = cover[v * t.side + h];
            if (k == 0 or px < 0 or py < 0 or px >= c.w or py >= c.h) continue;
            const q = &c.row(@intCast(py))[@intCast(px)];
            q.* = mix(q.*, color, @as(f32, @floatFromInt(k)) / 255);
        };
    }
};
const Straight = struct {
    a: [2]f32,
    b: [2]f32,
    fn far(q: Straight, p: [2]f32) f32 {
        const dx = q.b[0] - q.a[0];
        const dy = q.b[1] - q.a[1];
        const t = std.math.clamp(((p[0] - q.a[0]) * dx + (p[1] - q.a[1]) * dy) / @max(dx * dx + dy * dy, 1e-9), 0, 1);
        return std.math.hypot(p[0] - q.a[0] - dx * t, p[1] - q.a[1] - dy * t);
    }
};
const Round = struct {
    o: [2]f32,
    r: f32,
    fn far(q: Round, p: [2]f32) f32 {
        return @abs(std.math.hypot(p[0] - q.o[0], p[1] - q.o[1]) - q.r);
    }
};

pub fn icon(c: *Canvas, which: Icon, x: f32, y: f32, size: f32, color: u32) void {
    const u = size / 24;
    const t = Stroke.begin(size, @max(0.6, u * 0.8));
    const left = @floor(x) - 2;
    const top = @floor(y) - 2;
    var it = std.mem.tokenizeScalar(u8, which.path(), ' ');
    var pen = [2]f32{ 0, 0 };
    while (it.next()) |word| {
        const kind = word[0];
        const first = number(if (std.ascii.isAlphabetic(kind)) word[1..] else word);
        const radius = if (kind == 'A') first * u else 0;
        const to = [2]f32{ x - left + (if (kind == 'A') number(it.next().?) else first) * u, y - top + number(it.next().?) * u };
        switch (kind) {
            'M' => {},
            'O' => {
                t.circle(to, number(it.next().?) * u);
                continue;
            },
            'A' => t.arc(pen, to, radius),
            else => t.line(pen, to),
        }
        pen = to;
    }
    t.draw(c, @intFromFloat(left), @intFromFloat(top), color);
}
fn number(t: []const u8) f32 {
    return std.fmt.parseFloat(f32, t) catch unreachable;
}
pub fn ring(c: *Canvas, x: f32, y: f32, r: f32, half: f32, color: u32, alpha: f32) void {
    const out = r + half + 1;
    const b = c.box(x - out, y - out, x + out, y + out) orelse return;
    const q: Round = .{ .o = .{ x, y }, .r = r };
    for (b.y0..b.y1) |v| {
        const line = c.row(v);
        for (b.x0..b.x1) |h| {
            const k = std.math.clamp(half + 0.5 - q.far(.{ @as(f32, @floatFromInt(h)) + 0.5, @as(f32, @floatFromInt(v)) + 0.5 }), 0, 1);
            if (k > 0) line[h] = mix(line[h], color, k * alpha);
        }
    }
}

pub fn spinner(c: *Canvas, x: f32, y: f32, r: f32, now: u64) void {
    const n = 40;
    const turn = @as(f32, @floatFromInt(now % 1000)) / 1000 * std.math.tau;
    var last: ?[2]f32 = null;
    for (0..n + 1) |i| {
        const t = @as(f32, @floatFromInt(i)) / n;
        const w = turn + t * std.math.tau * 0.85;
        const p = [2]f32{ x + r * @cos(w), y + r * @sin(w) };
        if (last) |q| c.line(q[0], q[1], p[0], p[1], r * 0.13, theme.accent, t);
        last = p;
    }
}
pub fn progress(c: *Canvas, r: Rect, done: ?f32, now: u64) void {
    c.round(r, r.h / 2, theme.field, 1);
    const swing = 0.5 - 0.5 * @cos(@as(f32, @floatFromInt(now % 2400)) / 2400 * std.math.tau);
    if (done) |d| c.round(.{ .x = r.x, .y = r.y, .w = @max(r.h, r.w * d), .h = r.h }, r.h / 2, theme.accent, 1);
    const long = r.w * @as(f32, if (done == null) 0.28 else 0.1);
    c.round(.{ .x = r.x + (r.w - long) * swing, .y = r.y, .w = long, .h = r.h }, r.h / 2, if (done == null) theme.accent else 0xFFFFFF, if (done == null) 1 else 0.28);
}

pub const Key = struct {
    pub const esc = 1;
    pub const back = 14;
    pub const tab = 15;
    pub const enter = 28;
    pub const up = 200;
    pub const down = 208;
    pub const page_up = 201;
    pub const page_down = 209;
    pub const pad_enter = 156;
    pub const home = 199;
    pub const left = 203;
    pub const right = 205;
    pub const end = 207;
    pub const delete = 211;
};

pub const Input = struct {
    x: f32 = 0,
    y: f32 = 0,
    left: bool = false,
    right: bool = false,
    middle: bool = false,
    pressed: bool = false,
    released: bool = false,
    double: bool = false,
    wheel: f32 = 0,
    pan: [2]f32 = .{ 0, 0 },
    pinch: f32 = 1,
    shift: bool = false,
    space: bool = false,
    ctrl: bool = false,
    keys: []const bz.system.Press = &.{},
    typed: []const u21 = &.{},

    pub fn key(in: *const Input, code: u8) bool {
        for (in.keys) |p| if (p.code == code) return true;
        return false;
    }
};

pub const Text = struct {
    b: [512]u8 = undefined,
    n: usize = 0,

    pub fn get(t: *const Text) []const u8 {
        return t.b[0..t.n];
    }
    pub fn set(t: *Text, s: []const u8) void {
        t.n = @min(s.len, t.b.len);
        @memcpy(t.b[0..t.n], s[0..t.n]);
    }
    pub fn insert(t: *Text, at: usize, s: []const u8) usize {
        if (t.n + s.len > t.b.len) return at;
        std.mem.copyBackwards(u8, t.b[at + s.len .. t.n + s.len], t.b[at..t.n]);
        @memcpy(t.b[at..][0..s.len], s);
        t.n += s.len;
        return at + s.len;
    }
    fn before(t: *const Text, at: usize) usize {
        var i = at;
        while (i > 0) {
            i -= 1;
            if (t.b[i] & 0xC0 != 0x80) break;
        }
        return i;
    }
    fn after(t: *const Text, at: usize) usize {
        var i = at;
        while (i < t.n) {
            i += 1;
            if (i == t.n or t.b[i] & 0xC0 != 0x80) break;
        }
        return i;
    }
    fn remove(t: *Text, from: usize, to: usize) void {
        std.mem.copyForwards(u8, t.b[from .. t.n - (to - from)], t.b[to..t.n]);
        t.n -= to - from;
    }
};

pub const Ui = struct {
    c: Canvas,
    s: f32 = 1,
    in: Input = .{},
    rolled: f32 = 0,
    focus: u32 = 0,
    had: u32 = 0,
    hid: usize = 0,
    edit: Text = .{},
    caret: usize = 0,
    all: bool = false,
    tab: enum { no, next, back } = .no,
    last: u32 = 0,
    want: u32 = 0,
    blocked: bool = false,

    pub fn begin(u: *Ui) void {
        u.last = 0;
        u.tab = .no;
        for (u.in.keys) |p| if (p.code == Key.tab and u.focus != 0) {
            u.tab = if (p.shift) .back else .next;
        };
        u.had = u.focus;
        if (u.in.pressed) u.focus = 0;
    }
    pub fn typing(u: *const Ui) bool {
        return u.focus != 0;
    }
    pub fn over(u: *const Ui, r: Rect) bool {
        return !u.blocked and r.has(u.in.x, u.in.y);
    }
    pub fn clicked(u: *const Ui, r: Rect) bool {
        return u.in.pressed and u.over(r);
    }

    pub const Look = enum { plain, main, danger, chosen, off };
    pub fn button(u: *Ui, r: Rect, label: []const u8, look: Look) bool {
        const hot = u.over(r) and look != .off;
        const base: u32 = switch (look) {
            .plain, .off => theme.raised,
            .main, .chosen => theme.accent,
            .danger => theme.red,
        };
        u.c.round(r, 5 * u.s, if (hot) mix(base, 0xFFFFFF, 0.12) else base, if (look == .off) 0.5 else 1);
        u.c.centered(r, 15 * u.s, label, if (look == .off) theme.dim else theme.text);
        return hot and u.in.pressed;
    }
    pub fn tool(u: *Ui, r: Rect, which: Icon, label: []const u8, on: bool, usable: bool) bool {
        const hot = u.over(r) and usable;
        if (on) u.c.round(r, 6 * u.s, theme.accent, 0.35) else if (hot) u.c.round(r, 6 * u.s, theme.raised, 1);
        const color: u32 = if (usable) theme.text else mix(theme.bar, theme.dim, 0.45);
        const size = 24 * u.s;
        icon(&u.c, which, r.x + (r.w - size) / 2, r.y + 7 * u.s, size, color);
        u.c.centered(.{ .x = r.x, .y = r.y + 34 * u.s, .w = r.w, .h = 16 * u.s }, 13 * u.s, label, if (usable) theme.dim else color);
        return hot and u.in.pressed;
    }
    pub fn check(u: *Ui, r: Rect, label: []const u8, on: *bool) bool {
        const side = 18 * u.s;
        const box: Rect = .{ .x = r.x, .y = r.y + (r.h - side) / 2, .w = side, .h = side };
        u.c.round(box, 4 * u.s, if (on.*) theme.accent else theme.field, 1);
        if (on.*) icon(&u.c, .done, box.x + 2 * u.s, box.y + 2 * u.s, side - 4 * u.s, theme.text);
        u.c.textIn(.{ .x = r.x + side + 8 * u.s, .y = r.y, .w = r.w - side - 8 * u.s, .h = r.h }, 15 * u.s, label, theme.text);
        if (!u.clicked(r)) return false;
        on.* = !on.*;
        return true;
    }
    pub fn scrolled(u: *Ui, top: usize, row: f32) usize {
        if (u.in.wheel != 0) return if (u.in.wheel > 0) top -| 3 else top + 3;
        if (u.in.pan[1] == 0) return top;
        u.rolled += u.in.pan[1] * u.s / row;
        const n = @trunc(u.rolled);
        u.rolled -= n;
        const by: usize = @intFromFloat(@min(1000, @abs(n)));
        return if (n > 0) top -| by else top + by;
    }

    pub fn choice(u: *Ui, r: Rect, labels: []const []const u8, at: *usize) bool {
        u.c.round(r, 5 * u.s, theme.field, 1);
        const w = r.w / @as(f32, @floatFromInt(labels.len));
        var changed = false;
        for (labels, 0..) |l, i| {
            const q: Rect = .{ .x = r.x + w * @as(f32, @floatFromInt(i)), .y = r.y, .w = w, .h = r.h };
            if (i == at.*) u.c.round(q.inset(2 * u.s), 4 * u.s, theme.accent, 1) else if (u.over(q)) u.c.round(q.inset(2 * u.s), 4 * u.s, theme.raised, 1);
            u.c.centered(q, 14 * u.s, l, theme.text);
            if (u.clicked(q) and i != at.*) {
                at.* = i;
                changed = true;
            }
        }
        return changed;
    }

    pub fn textField(u: *Ui, id: u32, r: Rect, t: *Text) bool {
        if (!u.input(id, r, t.get(), "")) return false;
        t.* = u.edit;
        return true;
    }
    pub fn focusOn(u: *Ui, id: u32, now: []const u8) void {
        u.focus = id;
        u.edit.set(now);
        u.caret = u.edit.n;
        u.all = true;
    }
    fn outline(u: *Ui, r: Rect, color: u32) void {
        const h = @max(0.6, 0.7 * u.s);
        u.c.line(r.x, r.y, r.x + r.w, r.y, h, color, 1);
        u.c.line(r.x, r.y + r.h, r.x + r.w, r.y + r.h, h, color, 1);
        u.c.line(r.x, r.y, r.x, r.y + r.h, h, color, 1);
        u.c.line(r.x + r.w, r.y, r.x + r.w, r.y + r.h, h, color, 1);
    }
    fn input(u: *Ui, id: u32, r: Rect, now: []const u8, unit: []const u8) bool {
        if (u.clicked(r)) {
            if (u.had != id or u.in.double) u.focusOn(id, now) else {
                u.focus = id;
                u.caret = u.pointed(r.x + 8 * u.s, if (u.all) 0 else u.hid);
                u.all = false;
            }
        }
        if (u.tab == .next and u.last == u.focus and u.last != 0) {
            u.focusOn(id, now);
            u.tab = .no;
        } else if (u.tab == .back and u.focus == id and u.last != 0) {
            u.focus = 0;
            u.want = u.last;
            u.tab = .no;
        } else if (u.want == id) {
            u.focusOn(id, now);
            u.want = 0;
        }
        u.last = id;
        const mine = u.focus == id;
        const changed = mine and u.typeInto();
        u.c.round(r, 4 * u.s, theme.field, 1);
        if (mine) u.outline(r, theme.accent);
        const size = 15 * u.s;
        const inside: Rect = .{ .x = r.x + 8 * u.s, .y = r.y, .w = r.w - 16 * u.s, .h = r.h };
        var shown = if (mine) u.edit.get() else now;
        var hid: usize = 0;
        if (mine and !u.all) while (hid < u.caret and u.c.width(size, shown[hid..@min(u.caret, shown.len)]) > inside.w) {
            hid = u.edit.after(hid);
        };
        if (mine) u.hid = hid;
        shown = shown[@min(hid, shown.len)..];
        if (mine and u.all and shown.len > 0) u.c.round(.{ .x = inside.x - 2 * u.s, .y = r.y + 4 * u.s, .w = @min(inside.w, u.c.width(size, shown)) + 4 * u.s, .h = r.h - 8 * u.s }, 2 * u.s, theme.accent, 0.5);
        u.c.textIn(inside, size, shown, theme.text);
        if (mine and !u.all) {
            const x = inside.x + u.c.width(size, shown[0..@min(u.caret - @min(hid, u.caret), shown.len)]);
            u.c.line(x, r.y + 5 * u.s, x, r.y + r.h - 5 * u.s, 0.6 * u.s, theme.text, 1);
        }
        if (unit.len > 0) u.c.text(r.x + r.w - u.c.width(13 * u.s, unit) - 8 * u.s, r.y + (r.h - 13 * u.s) / 2, 13 * u.s, unit, theme.dim);
        return changed;
    }
    fn pointed(u: *Ui, left: f32, hid: usize) usize {
        const t = &u.edit;
        const size = 15 * u.s;
        var at = @min(hid, t.n);
        const from = at;
        while (at < t.n) {
            const next = t.after(at);
            const middle = (u.c.width(size, t.b[from..at]) + u.c.width(size, t.b[from..next])) / 2;
            if (u.in.x < left + middle) break;
            at = next;
        }
        return at;
    }
    fn typeInto(u: *Ui) bool {
        const t = &u.edit;
        var changed = false;
        u.caret = @min(u.caret, t.n);
        for (u.in.keys) |p| {
            if (p.ctrl and p.code == 30) {
                u.all = true;
                continue;
            }
            switch (p.code) {
                Key.back, Key.delete => {
                    if (u.all) {
                        t.n = 0;
                        u.caret = 0;
                    } else if (p.code == Key.back and u.caret > 0) {
                        const from = t.before(u.caret);
                        t.remove(from, u.caret);
                        u.caret = from;
                    } else if (p.code == Key.delete and u.caret < t.n) {
                        t.remove(u.caret, t.after(u.caret));
                    } else continue;
                    changed = true;
                },
                Key.left => u.caret = if (u.all) 0 else t.before(u.caret),
                Key.right => u.caret = if (u.all) t.n else t.after(u.caret),
                Key.home => u.caret = 0,
                Key.end => u.caret = t.n,
                else => continue,
            }
            u.all = false;
        }
        if (u.in.ctrl) return changed;
        for (u.in.typed) |ch| {
            if (ch < 32 or ch == 127) continue;
            if (u.all) {
                t.n = 0;
                u.caret = 0;
                u.all = false;
            }
            var b: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(ch, &b) catch continue;
            u.caret = t.insert(u.caret, b[0..n]);
            changed = true;
        }
        return changed;
    }
};
