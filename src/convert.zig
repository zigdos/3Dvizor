const std = @import("std");
const scene = @import("scene.zig");
const threeds = @import("threeds.zig");
const x = @import("x.zig");
const obj = @import("obj.zig");
const stl = @import("stl.zig");
const gltf = @import("gltf.zig");
const files = @import("files.zig");
pub const Disk = files.Disk;
pub const File = files.File;

pub const Format = enum {
    x,
    threeds,
    obj,
    stl,
    glb,
    gltf,

    pub const all = std.enums.values(Format);
    pub const list = ".x, .3ds, .obj, .stl, .glb, or .gltf";

    pub fn extension(f: Format) []const u8 {
        return switch (f) {
            .threeds => ".3ds",
            inline else => |k| "." ++ @tagName(k),
        };
    }
    pub fn ofName(name: []const u8) ?Format {
        return for (all) |f| {
            if (std.ascii.endsWithIgnoreCase(name, f.extension())) break f;
        } else null;
    }
    pub fn ofData(b: []const u8) ?Format {
        if (x.is(b)) return .x;
        if (gltf.isBinary(b)) return .glb;
        if (gltf.isText(b)) return .gltf;
        if (threeds.is(b)) return .threeds;
        if (stl.is(b)) return .stl;
        return if (obj.is(b)) .obj else null;
    }
    pub fn second(f: Format) ?[]const u8 {
        return switch (f) {
            .obj => ".mtl",
            .gltf => ".bin",
            else => null,
        };
    }
};

pub const Error = error{ Unknown, Broken, Missing, Packed, NoMesh, OutOfMemory };

pub fn read(a: std.mem.Allocator, b: []const u8) Error!scene.Scene {
    return readWith(a, b, null);
}
pub fn readWith(a: std.mem.Allocator, b: []const u8, disk: ?Disk) Error!scene.Scene {
    return switch (Format.ofData(b) orelse return error.Unknown) {
        .x => x.read(a, b),
        .threeds => threeds.read(a, b),
        .obj => obj.read(a, b, disk),
        .stl => stl.read(a, b),
        .glb, .gltf => gltf.read(a, b, disk),
    } catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.NoMesh => error.NoMesh,
        error.Missing => error.Missing,
        error.Packed => error.Packed,
        else => error.Broken,
    };
}

pub const Saved = struct {
    files: []File,
    missing: usize = 0,
    textures: bool,
};

// To its own format, the file stays byte for byte the same
pub fn save(a: std.mem.Allocator, s: *const scene.Scene, original: []const u8, to: Format, stem: []const u8, disk: ?Disk) error{OutOfMemory}!Saved {
    const name = try std.mem.concat(a, u8, &.{ stem, to.extension() });
    if (Format.ofData(original) == to) {
        var out: std.ArrayListUnmanaged(File) = .empty;
        try out.append(a, .{ .name = name, .data = original });
        var missing: usize = 0;
        for (s.beside.items) |q| {
            const seen = for (out.items[1..]) |o| {
                if (std.mem.eql(u8, o.name, q.name)) break true;
            } else false;
            if (seen or !files.safe(q.name)) continue;
            if (Disk.read(disk, a, q.name)) |b| {
                try out.append(a, .{ .name = q.name, .data = b, .texture = q.texture, .keep = true });
            } else missing += 1;
        }
        return .{ .files = out.items, .missing = missing, .textures = to == .x or to == .threeds };
    }
    var missing: usize = 0;
    const out: []File = switch (to) {
        .obj => try obj.write(a, s, stem),
        .glb, .gltf => try gltf.write(a, s, stem, disk, to == .glb, &missing),
        else => blk: {
            const one = try a.alloc(File, 1);
            one[0] = .{ .name = name, .data = switch (to) {
                .x => try x.write(a, s),
                .threeds => try threeds.write(a, s),
                else => try stl.write(a, s),
            } };
            break :blk one;
        },
    };
    return .{ .files = out, .missing = missing, .textures = to == .x or to == .threeds or to == .obj };
}

pub fn write(a: std.mem.Allocator, s: *const scene.Scene, original: []const u8, to: Format) error{OutOfMemory}![]u8 {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    return a.dupe(u8, (try save(arena.allocator(), s, original, to, "model", null)).files[0].data);
}

pub fn why(e: Error) []const u8 {
    return switch (e) {
        error.Unknown => "it is not a model in a format that is known here",
        error.Broken => "the file is damaged",
        error.Missing => "the .bin file that belongs to it isn't there",
        error.Packed => "its triangles are compressed (Draco or Meshopt), which isn't supported",
        error.NoMesh => "there is no mesh in it",
        error.OutOfMemory => "out of memory",
    };
}

// What the other format loses, as a sentence
pub fn lost(s: *const scene.Scene, to: Format, b: []u8) []const u8 {
    var parts: [12][]const u8 = undefined;
    var n: usize = 0;
    for ([_]struct { bool, []const u8 }{
        .{ to == .stl and s.materials.items.len > 0, "colors and textures" },
        .{ to == .stl and s.meshes.items.len > 1, "its division into parts" },
        .{ (to == .stl or to == .obj) and s.length() > 0, "the animation" },
        .{ s.bent, "the animation of bones" },
        .{ s.morphs, "the animation of its shape" },
        .{ s.more, "all animations but the first" },
        .{ s.skinned, "bone weights" },
        .{ s.colored, "vertex colors" },
        .{ s.maps, "textures other than color" },
        .{ s.others, "lights and cameras" },
        .{ s.broken > 0, "broken triangles" },
    }) |p| if (p[0]) {
        parts[n] = p[1];
        n += 1;
    };
    if (n == 0) return "";
    var f = std.io.fixedBufferStream(b);
    f.writer().writeAll("Left out: ") catch {};
    for (parts[0..n], 0..) |p, i| f.writer().print("{s}{s}", .{ if (i == 0) "" else ", ", p }) catch {};
    return f.getWritten();
}
