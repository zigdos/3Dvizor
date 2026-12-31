const std = @import("std");
const convert = @import("convert.zig");
const threeds = @import("threeds.zig");
const cube = @import("compare.zig").cube;
const arm = @import("compare.zig").arm;
const t = std.testing;
const a = std.heap.smp_allocator;

test "damaged files are errors, not crashes" {
    var s = try convert.read(a, cube);
    defer s.deinit();
    const b = try threeds.write(a, &s);
    defer a.free(b);
    var m = try convert.read(a, arm);
    defer m.deinit();
    const c = try threeds.write(a, &m);
    defer a.free(c);
    var random = std.Random.DefaultPrng.init(1);
    const r = random.random();
    var extra: [6][]u8 = undefined;
    for (&extra, [_]convert.Format{ .obj, .stl, .glb, .gltf, .glb, .gltf }, 0..) |*o, f, i| o.* = try convert.write(a, if (i < 4) &s else &m, "", f);
    defer for (extra) |q| a.free(q);
    for ([_][]const u8{ b, cube, c, arm } ++ extra) |file| {
        for (0..file.len) |n| if (convert.read(a, file[0..n])) |got| {
            var q = got;
            q.deinit();
        } else |_| {};
        const bad = try a.dupe(u8, file);
        defer a.free(bad);
        for (0..@as(usize, if (file.ptr == b.ptr or file.ptr == cube.ptr) 20000 else 5000)) |_| {
            @memcpy(bad, file);
            for (0..1 + r.uintLessThan(usize, 6)) |_| bad[r.uintLessThan(usize, bad.len)] = r.int(u8);
            // A .gltf without its .bin only reports that:
            const disk: convert.Disk = .{ .ctx = @constCast(@ptrCast(&extra[2])), .get = numbers };
            if (convert.readWith(a, bad, disk)) |got| {
                var q = got;
                defer q.deinit();
                for (convert.Format.all) |f| a.free(try convert.write(a, &q, "", f));
            } else |_| {}
        }
    }
    try t.expectError(error.Unknown, convert.read(a, "hello"));
}
fn numbers(ctx: *anyopaque, al: std.mem.Allocator, _: []const u8) ?[]u8 {
    const glb: *const []u8 = @ptrCast(@alignCast(ctx));
    const n = std.mem.readInt(u32, glb.*[12..16], .little);
    return al.dupe(u8, glb.*[28 + n ..]) catch null;
}
