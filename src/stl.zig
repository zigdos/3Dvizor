// STL: Z up, counterclockwise triangles
const std = @import("std");
const scene = @import("scene.zig");
const Scene = scene.Scene;

pub const Error = error{ NoMesh, OutOfMemory };
const sharp = 0.86; // cosine of about 30 degrees

pub fn is(b: []const u8) bool {
    return isText(b) or isBinary(b);
}
fn isText(b: []const u8) bool {
    const t = std.mem.trimLeft(u8, b[0..@min(b.len, 200)], " \t\r\n");
    if (!std.ascii.startsWithIgnoreCase(t, "solid")) return false;
    // Some binary files begin with this word, too:
    if (exact(b)) return false;
    const head = b[0..@min(b.len, 2000)];
    return std.ascii.indexOfIgnoreCase(head, "facet") != null or std.ascii.indexOfIgnoreCase(head, "endsolid") != null;
}
fn count(b: []const u8) usize {
    return if (b.len < 84) 0 else std.mem.readInt(u32, b[80..84], .little);
}
fn size(b: []const u8) u64 {
    return 84 + 50 * @as(u64, count(b));
}
fn exact(b: []const u8) bool {
    return b.len >= 84 and b.len == size(b);
}
fn isBinary(b: []const u8) bool {
    // Extra bytes may follow:
    return count(b) > 0 and size(b) <= b.len and b.len - size(b) < 512;
}

// READING

pub fn read(al: std.mem.Allocator, b: []const u8) Error!Scene {
    var s = Scene.init(al);
    errdefer s.deinit();
    var p: Part = .{ .al = al };
    defer p.deinit();
    if (isText(b)) try words(&s, &p, b) else {
        for (0..count(b)) |i| {
            const t = b[84 + 50 * i ..][0..50];
            var c: [3][3]f32 = undefined;
            for (&c, 0..) |*q, j| for (q, 0..) |*v, k| {
                v.* = @bitCast(std.mem.readInt(u32, t[12 + j * 12 + k * 4 ..][0..4], .little));
            };
            try p.triangle(&s, c);
        }
        try p.done(&s, "");
    }
    if (s.meshes.items.len == 0) return error.NoMesh;
    return s;
}

const Part = struct {
    al: std.mem.Allocator,
    known: std.AutoHashMapUnmanaged([3]u32, u32) = .empty,
    points: std.ArrayListUnmanaged([3]f32) = .empty,
    faces: std.ArrayListUnmanaged(scene.Face) = .empty,

    fn deinit(p: *Part) void {
        p.known.deinit(p.al);
        p.points.deinit(p.al);
        p.faces.deinit(p.al);
    }

    fn triangle(p: *Part, s: *Scene, c: [3][3]f32) !void {
        for (c) |q| for (q) |v| if (!std.math.isFinite(v)) {
            s.broken += 1;
            return;
        };
        var f: scene.Face = .{ .v = undefined, .n = undefined };
        // Swapping Y and Z mirrors it, so the winding flips:
        for (&f.v, [3]usize{ 0, 2, 1 }) |*v, i| {
            const at = [3]f32{ c[i][0], c[i][2], c[i][1] };
            const e = try p.known.getOrPut(p.al, .{ scene.bits(at[0]), scene.bits(at[1]), scene.bits(at[2]) });
            if (!e.found_existing) {
                e.value_ptr.* = @intCast(p.points.items.len);
                try p.points.append(p.al, at);
            }
            v.* = e.value_ptr.*;
        }
        try p.faces.append(p.al, f);
    }

    fn done(p: *Part, s: *Scene, name: []const u8) !void {
        if (p.faces.items.len == 0) return;
        const a = s.arena.allocator();
        // Stored normals are often wrong or missing, so use the shape:
        const points = try a.dupe([3]f32, p.points.items);
        const faces = try a.dupe(scene.Face, p.faces.items);
        try scene.smooth(p.al, points, faces, null, sharp);
        try s.meshes.append(a, .{ .name = try a.dupe(u8, name), .points = points, .faces = faces });
        p.known.clearRetainingCapacity();
        p.points.clearRetainingCapacity();
        p.faces.clearRetainingCapacity();
    }
};

fn words(s: *Scene, p: *Part, b: []const u8) !void {
    var lines = std.mem.tokenizeAny(u8, b, "\r\n");
    var name: []const u8 = "";
    var corners: [3][3]f32 = undefined;
    var n: usize = 0;
    while (lines.next()) |l| {
        var it = std.mem.tokenizeAny(u8, l, " \t");
        while (it.next()) |w| {
            if (std.ascii.eqlIgnoreCase(w, "vertex")) {
                var v: [3]f32 = undefined;
                for (&v) |*o| o.* = std.fmt.parseFloat(f32, it.next() orelse "") catch std.math.nan(f32);
                if (n >= 3) corners[1] = corners[2];
                corners[@min(n, 2)] = v;
                n += 1;
                if (n >= 3) try p.triangle(s, corners);
            } else if (std.ascii.eqlIgnoreCase(w, "facet")) {
                n = 0;
            } else if (std.ascii.eqlIgnoreCase(w, "solid")) {
                try p.done(s, name);
                name = std.mem.trim(u8, it.rest(), " \t");
                break;
            } else if (std.ascii.eqlIgnoreCase(w, "endsolid")) break;
        }
    }
    try p.done(s, name);
}

// WRITING

pub fn write(al: std.mem.Allocator, s: *const Scene) error{OutOfMemory}![]u8 {
    const n = s.triangles();
    const b = try al.alloc(u8, 84 + 50 * n);
    @memset(b, 0);
    const head = "3Dvizor, binary STL";
    @memcpy(b[0..head.len], head);
    std.mem.writeInt(u32, b[80..84], @intCast(n), .little);
    var at: usize = 84;
    for (s.meshes.items) |m| for (m.faces) |f| {
        const c = [3][3]f32{ m.points[f.v[0]], m.points[f.v[2]], m.points[f.v[1]] };
        const flat = scene.unit(scene.across(.{ c[0], c[2], c[1] }));
        for ([4][3]f32{ flat, c[0], c[1], c[2] }, 0..) |q, i| for ([3]f32{ q[0], q[2], q[1] }, 0..) |v, k| {
            std.mem.writeInt(u32, b[at + i * 12 + k * 4 ..][0..4], @bitCast(v), .little);
        };
        at += 50;
    };
    return b;
}
