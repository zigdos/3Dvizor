const std = @import("std");
const scene = @import("scene.zig");
const show = @import("show.zig");
const png = @import("png.zig");
const pic = @import("basicz").bz.picture;
const A = std.mem.Allocator;

pub const Disk = struct {
    ctx: *anyopaque,
    get: *const fn (ctx: *anyopaque, a: A, name: []const u8) ?[]u8,
    // Base name for embedded textures that have none
    stem: []const u8 = "texture",

    pub fn read(d: ?Disk, a: A, name: []const u8) ?[]u8 {
        const q = d orelse return null;
        return if (name.len > 0) q.get(q.ctx, a, name) else null;
    }
};

pub const File = struct {
    name: []const u8,
    data: []const u8,
    texture: bool = false,
    keep: bool = false, // don't overwrite an existing file
};

pub fn texture(s: *scene.Scene, disk: ?Disk, path0: []const u8) ![]const u8 {
    const a = s.arena.allocator();
    const path = std.mem.trim(u8, path0, " \t\"");
    const base = scene.baseName(path);
    if (base.len == path.len) return a.dupe(u8, path);
    for (s.images.items) |q| if (std.mem.eql(u8, q.from, path)) return q.name;
    const b = Disk.read(disk, a, path) orelse return a.dupe(u8, base);
    return image(s, base, path, b);
}

pub fn image(s: *scene.Scene, wanted: []const u8, from: []const u8, data: []const u8) ![]const u8 {
    const a = s.arena.allocator();
    const clean = try a.dupe(u8, if (wanted.len > 0) wanted else "texture");
    for (clean) |*c| switch (c.*) {
        0...31, '/', '\\', ':', '*', '?', '"', '<', '>', '|' => c.* = '_',
        else => {},
    };
    const dot = std.mem.lastIndexOfScalar(u8, clean, '.') orelse clean.len;
    var name: []const u8 = clean;
    var n: usize = 2;
    while (taken(s, name)) : (n += 1) name = try std.fmt.allocPrint(a, "{s}_{d}{s}", .{ clean[0..dot], n, clean[dot..] });
    try s.images.append(a, .{ .name = name, .data = data, .from = try a.dupe(u8, from) });
    return name;
}
fn taken(s: *const scene.Scene, name: []const u8) bool {
    for (s.images.items) |q| if (std.ascii.eqlIgnoreCase(q.name, name)) return true;
    for (s.materials.items) |q| if (std.ascii.eqlIgnoreCase(q.texture, name)) return true;
    return false;
}

pub fn bytes(a: A, s: *const scene.Scene, disk: ?Disk, name: []const u8) ?[]const u8 {
    if (s.image(name)) |b| return b;
    return Disk.read(disk, a, scene.baseName(name)) orelse Disk.read(disk, a, name);
}

// glTF allows only .png and .jpg
pub fn common(a: A, name0: []const u8, b: []const u8) !?File {
    const name = try modern(a, scene.baseName(name0));
    const stem = name[0 .. std.mem.lastIndexOfScalar(u8, name, '.') orelse name.len];
    if (kind(b)) |ending| {
        const fits = std.ascii.endsWithIgnoreCase(name, ending) or (ending[1] == 'j' and std.ascii.endsWithIgnoreCase(name, ".jpeg"));
        return .{ .name = if (fits) name else try std.mem.concat(a, u8, &.{ stem, ending }), .data = b, .texture = true, .keep = true };
    }
    const p = pic.read(a, b) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else null;
    return .{ .name = try std.mem.concat(a, u8, &.{ stem, ".png" }), .data = try png.encode(a, @intCast(p.w), @intCast(p.h), p.px, p.alpha), .texture = true, .keep = true };
}
pub fn kind(b: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, b, "\x89PNG\r\n\x1a\n")) return ".png";
    if (std.mem.startsWith(u8, b, "\xFF\xD8\xFF")) return ".jpg";
    return null;
}

pub fn modern(a: A, name: []const u8) ![]const u8 {
    if (std.unicode.utf8ValidateSlice(name)) return name;
    const b = try a.alloc(u8, name.len * 3 + 4);
    return show.modern(b, name, 0) orelse "name";
}

pub fn unescape(a: A, uri: []const u8) ![]const u8 {
    return std.Uri.percentDecodeInPlace(try a.dupe(u8, uri));
}
pub fn escape(a: A, name: []const u8) ![]const u8 {
    var o: std.ArrayListUnmanaged(u8) = .empty;
    for (name) |c| if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-_.~()!", c) != null) try o.append(a, c) else try o.writer(a).print("%{X:0>2}", .{c});
    return o.items;
}

// Rejects names that would leave the folder of the model
pub fn safe(name: []const u8) bool {
    if (name.len == 0 or name[0] == '/' or name[0] == '\\' or std.mem.indexOfScalar(u8, name, ':') != null) return false;
    var it = std.mem.tokenizeAny(u8, name, "/\\");
    while (it.next()) |w| if (std.mem.eql(u8, w, "..")) return false;
    return true;
}
