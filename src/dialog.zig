const std = @import("std");
const bz = @import("basicz").bz;
const ui = @import("ui.zig");
const scene = @import("scene.zig");
const convert = @import("convert.zig");
const Key = ui.Key;
const theme = ui.theme;
const Entry = bz.system.Entry;

pub const Dialog = struct {
    sys: *bz.system.System,
    save: bool,
    arena: std.heap.ArenaAllocator,
    entries: []Entry = &.{},
    chosen: ?usize = null,
    top: usize = 0,
    name: ui.Text = .{},
    last: ui.Text = .{},
    format: usize = 0,
    textures: bool = true,
    folder: ui.Text = .{},
    problem: []const u8 = "",
    replacing: bool = false,
    several: bool = false,

    pub const formats = convert.Format.all;
    const endings = blk: {
        var o: [formats.len][]const u8 = undefined;
        for (&o, formats) |*e, f| e.* = f.extension();
        break :blk o;
    };
    const field = 800;
    pub const Done = union(enum) { no, cancel, others, file: []const u8 };

    pub fn init(a: std.mem.Allocator, sys: *bz.system.System, u: *ui.Ui, name: ?[]const u8, format: convert.Format) Dialog {
        var d: Dialog = .{ .sys = sys, .save = name != null, .arena = .init(a), .format = @intFromEnum(format) };
        d.read();
        if (name) |n| {
            d.name.set(n);
            d.last.set(n);
            u.focusOn(field, n);
        }
        return d;
    }
    pub fn deinit(d: *Dialog) void {
        d.arena.deinit();
    }

    fn read(d: *Dialog) void {
        _ = d.arena.reset(.retain_capacity);
        const al = d.arena.allocator();
        const sys = d.sys;
        d.chosen = null;
        d.top = 0;
        var b: [512]u8 = undefined;
        const here = sys.folder(sys.ctx, &b);
        d.folder.set(here);
        var out: std.ArrayListUnmanaged(Entry) = .empty;
        const root = here.len <= 1 or (here.len <= 3 and here[1] == ':');
        if (!root) out.append(al, .{ .name = "..", .folder = true }) catch {};
        const from = out.items.len;
        for (sys.list(sys.ctx, al)) |e| {
            if (e.name.len == 0 or e.name[0] == '.') continue;
            if (e.folder or convert.Format.ofName(e.name) != null) out.append(al, e) catch break;
        }
        std.sort.block(Entry, out.items[from..], {}, struct {
            fn less(_: void, x: Entry, y: Entry) bool {
                return if (x.folder != y.folder) x.folder else std.ascii.lessThanIgnoreCase(x.name, y.name);
            }
        }.less);
        if (root and here.len > 1) for ('A'..'Z' + 1) |c| {
            const drive = [3]u8{ @intCast(c), ':', '\\' };
            if (std.ascii.toUpper(here[0]) == c or (c < 'C' and @import("builtin").os.tag == .windows) or sys.kind(sys.ctx, &drive) != .folder) continue;
            out.append(al, .{ .name = al.dupe(u8, &drive) catch break, .folder = true }) catch break;
        };
        d.entries = out.items;
    }

    fn enter(d: *Dialog, to: []const u8) void {
        var b: [512]u8 = undefined;
        var from: ui.Text = .{};
        from.set(scene.baseName(d.folder.get()));
        const up = std.mem.eql(u8, to, "..");
        const n = @min(to.len, b.len);
        @memcpy(b[0..n], to[0..n]);
        if (!d.sys.change(d.sys.ctx, .set_folder, b[0..n], "")) {
            d.problem = "This folder can't be opened";
            return;
        }
        d.problem = "";
        d.replacing = false;
        d.read();
        if (up) for (d.entries, 0..) |e, i| if (e.folder and std.mem.eql(u8, e.name, from.get())) {
            if (!d.save) d.chosen = i;
            d.top = i -| 5;
        };
    }

    fn accept(d: *Dialog, u: *ui.Ui) Done {
        const al = d.arena.allocator();
        const typed = al.dupe(u8, std.mem.trim(u8, d.name.get(), " ")) catch return .no;
        if (typed.len == 0) return .no;
        const sys = d.sys;
        if (sys.kind(sys.ctx, typed) == .folder) {
            d.enter(typed);
            d.name.set(d.last.get());
            u.focusOn(field, d.name.get());
            return .no;
        }
        if (!d.save) return .{ .file = typed };
        const f = convert.Format.ofName(typed) orelse formats[d.format];
        d.format = @intFromEnum(f);
        const full = if (convert.Format.ofName(typed) == f) typed else std.mem.concat(al, u8, &.{ typed, f.extension() }) catch return .no;
        if (!d.replacing) {
            d.problem = "";
            if (sys.kind(sys.ctx, full) == .file) d.problem = "This file is there already. Replace it?";
            // An existing companion file may belong to another model:
            if (f.second()) |e| {
                const other = std.mem.concat(al, u8, &.{ full[0 .. full.len - f.extension().len], e }) catch return .no;
                if (d.problem.len == 0 and sys.kind(sys.ctx, other) == .file) d.problem = std.fmt.allocPrint(al, "A {s} file is there. Replace it?", .{e}) catch "";
            }
            d.replacing = d.problem.len > 0;
            if (d.replacing) return .no;
        }
        return .{ .file = full };
    }

    pub fn frame(d: *Dialog, u: *ui.Ui) Done {
        const s = u.s;
        const wide: f32 = @floatFromInt(u.c.w);
        const high: f32 = @floatFromInt(u.c.h);
        const gives = d.save and d.sys.give != null;
        const w = @min(640 * s, wide - 24 * s);
        const h = @min(if (gives) 182 * s else 560 * s, high - 24 * s);
        const r: ui.Rect = .{ .x = @round((wide - w) / 2), .y = @round((high - h) / 2), .w = w, .h = h };
        u.c.round(r.inset(-1), 9 * s, theme.line, 1);
        u.c.round(r, 8 * s, theme.panel, 1);
        const x = r.x + 18 * s;
        const inner = w - 36 * s;
        u.c.bold(x, r.y + 14 * s, 18 * s, if (d.save) "Save as" else "Open a model", theme.text);
        const folder = if (d.sys.give == null) d.folder.get() else "";
        var from: usize = 0;
        while (from < folder.len and u.c.width(13 * s, folder[from..]) > inner) {
            from += 1;
            while (from < folder.len and folder[from] & 0xC0 == 0x80) from += 1;
        }
        u.c.text(x, r.y + 42 * s, 13 * s, folder[from..], theme.dim);

        const foot: f32 = if (d.save) 134 else 100;
        if (!gives) if (d.files(u, .{ .x = x, .y = r.y + 64 * s, .w = inner, .h = h - (64 + foot) * s })) |i| {
            if (!d.entries[i].folder) return d.accept(u);
            d.enter(d.entries[i].name);
            return .no;
        };
        var y = r.y + h - (foot - 10) * s;
        const choice = @min(300 * s, @round(inner * 0.55));
        if (u.textField(field, .{ .x = x, .y = y, .w = if (d.save) inner - choice - 10 * s else inner, .h = 32 * s }, &d.name)) {
            d.asked();
            if (convert.Format.ofName(d.name.get())) |f| d.format = @intFromEnum(f);
        }
        if (d.save) {
            if (u.choice(.{ .x = x + inner - choice, .y = y, .w = choice, .h = 32 * s }, &endings, &d.format)) {
                if (convert.Format.ofName(d.name.get())) |f| d.name.n -= f.extension().len;
                _ = d.name.insert(d.name.n, formats[d.format].extension());
                u.focus = 0;
                d.asked();
            }
            y += 38 * s;
            _ = u.check(.{ .x = x, .y = y, .w = 260 * s, .h = 26 * s }, "Copy its textures there too", &d.textures);
            y += 32 * s;
        } else y += 42 * s;
        u.c.textIn(.{ .x = x, .y = y, .w = inner - 230 * s, .h = 34 * s }, 14 * s, d.problem, theme.orange);
        if (u.button(.{ .x = x + inner - 220 * s, .y = y, .w = 104 * s, .h = 34 * s }, "Cancel", .plain) or u.in.key(Key.esc)) return .cancel;
        const into = u.focus != field and d.chosen != null and d.entries[d.chosen.?].folder;
        if (d.several and u.button(.{ .x = x + inner - 350 * s, .y = y, .w = 120 * s, .h = 34 * s }, "Other files...", .plain)) return .others;
        const ok = u.button(.{ .x = x + inner - 106 * s, .y = y, .w = 106 * s, .h = 34 * s }, if (d.replacing) "Replace" else if (d.save and !into) "Save" else "Open", if (d.replacing) .danger else .main) or u.in.key(Key.enter) or u.in.key(Key.pad_enter);
        if (ok and into) {
            d.enter(d.entries[d.chosen.?].name);
            return .no;
        }
        return if (ok) d.accept(u) else .no;
    }
    fn files(d: *Dialog, u: *ui.Ui, list: ui.Rect) ?usize {
        const s = u.s;
        u.c.round(list, 5 * s, theme.field, 1);
        const row = @round(28 * s);
        const fits: usize = @intFromFloat(@max(1, @floor((list.h - 8 * s) / row)));
        d.keys(u, fits);
        const most = d.entries.len -| fits;
        d.top = @min(u.scrolled(d.top, row), most);
        var go: ?usize = null;
        for (d.entries[d.top..@min(d.entries.len, d.top + fits)], d.top..) |e, i| {
            const q: ui.Rect = .{ .x = list.x + 4 * s, .y = list.y + 4 * s + row * @as(f32, @floatFromInt(i - d.top)), .w = list.w - 14 * s, .h = row };
            if (d.chosen == i) u.c.round(q, 4 * s, theme.accent, 0.5) else if (u.over(q)) u.c.round(q, 4 * s, theme.raised, 1);
            const up = std.mem.eql(u8, e.name, "..");
            const sign: ui.Icon = if (up) .up else if (!e.folder) .file else if (e.name.len == 3 and e.name[1] == ':') .drive else .folder;
            ui.icon(&u.c, sign, q.x + 6 * s, q.y + 5 * s, 18 * s, if (e.folder) theme.orange else theme.accent);
            u.c.textIn(.{ .x = q.x + 32 * s, .y = q.y, .w = q.w - 130 * s, .h = q.h }, 15 * s, if (up) "Up one folder" else e.name, theme.text);
            if (!e.folder) {
                var b: [32]u8 = undefined;
                const t = std.fmt.bufPrint(&b, "{d} KB", .{(e.size + 1023) / 1024}) catch "";
                u.c.textIn(.{ .x = q.x + q.w - u.c.width(13 * s, t) - 8 * s, .y = q.y, .w = 100 * s, .h = q.h }, 13 * s, t, theme.dim);
            }
            if (u.clicked(q)) {
                if (u.in.double) go = i;
                d.pick(i);
            }
        }
        if (d.entries.len > fits) {
            const all: f32 = @floatFromInt(d.entries.len);
            u.c.round(.{ .x = list.x + list.w - 7 * s, .y = list.y + 3 * s + (list.h - 6 * s) * @as(f32, @floatFromInt(d.top)) / all, .w = 4 * s, .h = (list.h - 6 * s) * @as(f32, @floatFromInt(fits)) / all }, 2 * s, theme.dim, 0.6);
        }
        if (d.entries.len == 0 or (d.entries.len == 1 and std.mem.eql(u8, d.entries[0].name, ".."))) u.c.centered(list, 15 * s, "No folders or models here", theme.dim);
        return go;
    }
    fn asked(d: *Dialog) void {
        d.replacing = false;
        d.problem = "";
    }
    fn pick(d: *Dialog, i: usize) void {
        d.chosen = i;
        d.asked();
        if (!d.entries[i].folder) {
            d.name.set(d.entries[i].name);
            if (d.save) d.last.set(d.entries[i].name);
            if (d.save) d.format = @intFromEnum(convert.Format.ofName(d.entries[i].name).?);
        }
    }
    fn keys(d: *Dialog, u: *ui.Ui, fits: usize) void {
        if (u.in.key(Key.back) and u.focus == 0 and d.entries.len > 0 and std.mem.eql(u8, d.entries[0].name, "..")) d.enter("..");
        const n = d.entries.len;
        if (n == 0) return;
        const was = d.chosen;
        var i = was orelse n;
        if (u.in.key(Key.down)) i = if (i >= n) 0 else @min(n - 1, i + 1);
        if (u.in.key(Key.up)) i = if (i >= n) n - 1 else i -| 1;
        if (u.in.key(Key.page_down)) i = if (i >= n) 0 else @min(n - 1, i + fits);
        if (u.in.key(Key.page_up)) i = if (i >= n) 0 else i -| fits;
        if (i >= n or i == was) return;
        u.focus = 0;
        d.pick(i);
        d.top = std.math.clamp(d.top, (i + 1) -| fits, i);
    }
};
