const std = @import("std");
const ui = @import("ui.zig");
const theme = ui.theme;

pub const Look = struct {
    background: u32 = 0x2F353F,
    light: u32 = 0xFFFFFF,
    ambient: u32 = 0xFFFFFF,
    from: From = .shoulder,
    light_strength: f32 = 0.65,
    ambient_strength: f32 = 0.35,

    pub const From = enum { shoulder, camera, top, front };

    pub fn write(l: Look, b: []u8) []const u8 {
        return std.fmt.bufPrint(b, "{X:0>6} {X:0>6} {X:0>6} {s} {d:.0} {d:.0}", .{ l.background, l.light, l.ambient, @tagName(l.from), l.light_strength * 100, l.ambient_strength * 100 }) catch "";
    }
    pub fn read(t: []const u8) ?Look {
        var it = std.mem.tokenizeScalar(u8, t, ' ');
        var l: Look = .{};
        inline for (.{ "background", "light", "ambient" }) |n| @field(l, n) = colorOf(it.next() orelse return null) orelse return null;
        l.from = std.meta.stringToEnum(From, it.next() orelse return null) orelse return null;
        inline for (.{ "light_strength", "ambient_strength" }, .{ most_light, most_ambient }) |n, most| {
            const v = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
            @field(l, n) = @min(most, @as(f32, @floatFromInt(@min(v, 1000))) / 100);
        }
        return l;
    }
};

// Interface size in percent; 0: the system default
pub const Size = struct {
    percent: u32 = 0,
    system: f32 = 1,
    most: f32 = 4,

    const smallest = 75;
    const largest = 400;

    pub fn scale(z: Size) f32 {
        return @min(z.most, if (z.percent == 0) z.system else @as(f32, @floatFromInt(z.percent)) / 100);
    }
    pub fn room(z: *Size, wide: i32, high: i32) void {
        z.most = @max(0.75, @min(@as(f32, @floatFromInt(wide)) / 600, @as(f32, @floatFromInt(high)) / 440));
    }
    pub fn step(z: *Size, up: bool) void {
        const at = z.scale() * 4;
        const to = if (up) @floor(at + 0.01) + 1 else @ceil(at - 0.01) - 1;
        z.percent = @intFromFloat(std.math.clamp(to * 25, smallest, largest));
    }
    pub fn write(z: Size, b: []u8) []const u8 {
        return std.fmt.bufPrint(b, "{d}", .{z.percent}) catch "";
    }
    pub fn read(t: []const u8) u32 {
        const v = std.fmt.parseInt(u32, t, 10) catch return 0;
        return if (v == 0) 0 else std.math.clamp(v, smallest, largest);
    }
};
pub const most_light = 1.5;
pub const most_ambient = 1.0;

pub fn colorOf(t: []const u8) ?u32 {
    const s = std.mem.trimLeft(u8, std.mem.trim(u8, t, " "), "#");
    if (s.len != 6) return null;
    for (s) |c| if (!std.ascii.isHex(c)) return null;
    return std.fmt.parseInt(u32, s, 16) catch null;
}
pub fn parts(c: u32) [3]f32 {
    return .{ @as(f32, @floatFromInt(c >> 16 & 255)) / 255, @as(f32, @floatFromInt(c >> 8 & 255)) / 255, @as(f32, @floatFromInt(c & 255)) / 255 };
}
fn whole(p: [3]f32) u32 {
    var c: u32 = 0;
    for (p) |v| c = c << 8 | @as(u32, @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255)));
    return c;
}
pub fn bright(c: u32) bool {
    const p = parts(c);
    return p[0] * 0.3 + p[1] * 0.59 + p[2] * 0.11 > 0.5;
}

// HSV, each from 0 to 1
pub fn toHsv(c: u32) [3]f32 {
    const p = parts(c);
    const hi = @max(p[0], p[1], p[2]);
    const d = hi - @min(p[0], p[1], p[2]);
    if (d == 0) return .{ 0, 0, hi };
    const h = if (hi == p[0]) (p[1] - p[2]) / d else if (hi == p[1]) (p[2] - p[0]) / d + 2 else (p[0] - p[1]) / d + 4;
    return .{ @mod(h / 6, 1), d / hi, hi };
}
pub fn ofHsv(v: [3]f32) u32 {
    var p: [3]f32 = undefined;
    for (&p, [3]f32{ 5, 3, 1 }) |*o, n| {
        const k = @mod(n + v[0] * 6, 6);
        o.* = v[2] - v[2] * v[1] * std.math.clamp(@min(k, 4 - k), 0, 1);
    }
    return whole(p);
}

pub const Panel = struct {
    which: enum { background, light, ambient } = .background,
    hsv: [3]f32 = toHsv(0x2F353F),
    hex: ui.Text = .{},
    held: u32 = 0,

    const swatches = [_]u32{ 0x2F353F, 0x000000, 0x808080, 0xFFFFFF, 0xBFD4EA, 0x4A78B0, 0x4F7F5A, 0xFFD9A0, 0xE0605A };
    const field = 900;

    pub fn init(l: *const Look) Panel {
        var p: Panel = .{};
        p.take(l.background);
        return p;
    }
    fn take(p: *Panel, c: u32) void {
        p.hsv = toHsv(c);
        p.name(c);
    }
    fn name(p: *Panel, c: u32) void {
        var b: [8]u8 = undefined;
        p.hex.set(std.fmt.bufPrint(&b, "{X:0>6}", .{c}) catch "");
    }
    fn color(p: *Panel, l: *Look) *u32 {
        return switch (p.which) {
            .background => &l.background,
            .light => &l.light,
            .ambient => &l.ambient,
        };
    }

    const width = 300;
    const height = 530;

    pub fn rect(s: f32, below: f32, wide: f32, high: f32) ui.Rect {
        const k = @max(0.3, @min(s, (wide - 20 * s) / width, (high - below - 20 * s) / height));
        return .{ .x = 10 * s, .y = below + 10 * s, .w = width * k, .h = height * k };
    }

    pub fn frame(p: *Panel, u: *ui.Ui, r: ui.Rect, l: *Look, size: *Size) bool {
        const whole_ = u.s;
        defer u.s = whole_;
        const s = r.w / width;
        u.s = s;
        if (!u.in.left) p.held = 0;
        u.c.round(r.inset(-1), 9 * s, theme.line, 1);
        u.c.round(r, 8 * s, theme.panel, 1);
        const x = r.x + 16 * s;
        const w = r.w - 32 * s;
        u.c.bold(x, r.y + 14 * s, 17 * s, "Settings", theme.text);

        var y = r.y + 46 * s;
        const third = w / 3;
        inline for (.{ "background", "light", "ambient" }, .{ "Background", "Light", "Ambient" }, 0..) |n, label, i| {
            const q: ui.Rect = .{ .x = x + third * i, .y = y, .w = third - 6 * s, .h = 58 * s };
            const this = @field(@TypeOf(p.which), n);
            if (p.which == this) u.c.round(q, 5 * s, theme.accent, 0.4) else if (u.over(q)) u.c.round(q, 5 * s, theme.raised, 1);
            const box: ui.Rect = .{ .x = q.x + 7 * s, .y = q.y + 7 * s, .w = q.w - 14 * s, .h = 24 * s };
            u.c.round(box.inset(-1), 4 * s, theme.dim, 1);
            u.c.round(box, 3 * s, @field(l, n), 1);
            u.c.centered(.{ .x = q.x, .y = q.y + 35 * s, .w = q.w, .h = 18 * s }, 13 * s, label, theme.text);
            if (u.clicked(q)) {
                p.which = this;
                p.take(@field(l, n));
            }
        }
        y += 68 * s;
        const step = w / swatches.len;
        for (swatches, 0..) |c, i| {
            const q: ui.Rect = .{ .x = x + step * @as(f32, @floatFromInt(i)), .y = y, .w = step - 5 * s, .h = 22 * s };
            u.c.round(q.inset(-1), 4 * s, if (p.color(l).* == c) theme.accent else theme.line, 1);
            u.c.round(q.inset(s), 3 * s, c, 1);
            if (u.clicked(q)) {
                p.color(l).* = c;
                p.take(c);
            }
        }
        y += 32 * s;
        var changed = false;
        inline for (.{ "Hue", "Saturation", "Brightness" }, 0..) |label, i| {
            if (p.slider(u, i + 1, x, y, w, label, &p.hsv[i], 1, "")) changed = true;
            y += 28 * s;
        }
        if (changed) {
            p.color(l).* = ofHsv(p.hsv);
            p.name(p.color(l).*);
        }
        u.c.textIn(.{ .x = x, .y = y, .w = 90 * s, .h = 28 * s }, 14 * s, "Color code", theme.dim);
        if (u.textField(field, .{ .x = x + 92 * s, .y = y, .w = 90 * s, .h = 28 * s }, &p.hex)) {
            if (colorOf(p.hex.get())) |c| {
                p.color(l).* = c;
                p.hsv = toHsv(c);
            }
        }

        y += 42 * s;
        u.c.line(x, y, x + w, y, 0.6 * s, theme.line, 1);
        y += 10 * s;
        u.c.textIn(.{ .x = x, .y = y, .w = w, .h = 20 * s }, 14 * s, "Light comes from", theme.dim);
        y += 24 * s;
        var at: usize = @intFromEnum(l.from);
        if (u.choice(.{ .x = x, .y = y, .w = w, .h = 30 * s }, &.{ "Shoulder", "Camera", "Top", "Front" }, &at)) l.from = @enumFromInt(at);
        y += 40 * s;
        _ = p.slider(u, 4, x, y, w, "Light", &l.light_strength, most_light, "%");
        y += 28 * s;
        _ = p.slider(u, 5, x, y, w, "Ambient", &l.ambient_strength, most_ambient, "%");

        y += 34 * s;
        u.c.line(x, y, x + w, y, 0.6 * s, theme.line, 1);
        y += 10 * s;
        u.c.textIn(.{ .x = x, .y = y, .w = 100 * s, .h = 28 * s }, 14 * s, "Interface size", theme.dim);
        if (u.button(.{ .x = x + 100 * s, .y = y, .w = 28 * s, .h = 28 * s }, "-", .plain)) size.step(false);
        var b: [8]u8 = undefined;
        u.c.centered(.{ .x = x + 128 * s, .y = y, .w = 50 * s, .h = 28 * s }, 13 * s, std.fmt.bufPrint(&b, "{d:.0}%", .{size.scale() * 100}) catch "", theme.text);
        if (u.button(.{ .x = x + 178 * s, .y = y, .w = 28 * s, .h = 28 * s }, "+", .plain)) size.step(true);
        if (u.button(.{ .x = x + 214 * s, .y = y, .w = w - 214 * s, .h = 28 * s }, "Auto", if (size.percent == 0) .main else .plain)) size.percent = 0;

        const half = (w - 10 * s) / 2;
        const foot = r.y + r.h - 46 * s;
        if (u.button(.{ .x = x, .y = foot, .w = half, .h = 32 * s }, "Defaults", .plain)) {
            l.* = .{};
            size.percent = 0;
            p.take(p.color(l).*);
        }
        return u.button(.{ .x = x + half + 10 * s, .y = foot, .w = half, .h = 32 * s }, "Close", .main) or u.in.key(ui.Key.esc);
    }

    fn slider(p: *Panel, u: *ui.Ui, id: u32, x: f32, y: f32, w: f32, label: []const u8, v: *f32, most: f32, unit: []const u8) bool {
        const s = u.s;
        const h = 24 * s;
        u.c.textIn(.{ .x = x, .y = y, .w = 90 * s, .h = h }, 14 * s, label, theme.dim);
        const line: ui.Rect = .{ .x = x + 92 * s, .y = y, .w = @max(20, w - 140 * s), .h = h };
        if (u.clicked(.{ .x = line.x - 8 * s, .y = y, .w = line.w + 16 * s, .h = h })) p.held = id;
        const was = v.*;
        if (p.held == id) v.* = @round(std.math.clamp((u.in.x - line.x) / line.w, 0, 1) * most * 100) / 100;
        const m = y + h / 2;
        const at = line.x + line.w * std.math.clamp(v.* / most, 0, 1);
        u.c.line(line.x, m, line.x + line.w, m, 2 * s, theme.field, 1);
        u.c.line(line.x, m, at, m, 2 * s, theme.accent, 1);
        u.c.dot(at, m, 7 * s, theme.text);
        var b: [16]u8 = undefined;
        const t = std.fmt.bufPrint(&b, "{d:.0}{s}", .{ v.* * 100, unit }) catch "";
        u.c.textIn(.{ .x = x + w - u.c.width(13 * s, t), .y = y, .w = 40 * s, .h = h }, 13 * s, t, theme.text);
        return v.* != was;
    }
};
