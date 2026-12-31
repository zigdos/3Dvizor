// Compares each .3ds in 3DVIZOR_TWINS=folder with the .x beside it
const std = @import("std");
const convert = @import("convert.zig");
const scene = @import("scene.zig");
const motion = @import("motion.zig");
const a = std.heap.smp_allocator;

test "twins" {
    const folder = std.process.getEnvVarOwned(a, "3DVIZOR_TWINS") catch return;
    var d = try std.fs.cwd().openDir(folder, .{ .iterate = true });
    defer d.close();
    var it = try d.walk(a);
    while (try it.next()) |e| {
        if (convert.Format.ofName(e.basename) != .threeds) continue;
        const twin = try std.mem.concat(a, u8, &.{ std.fs.path.stem(e.basename), ".x" });
        const xb = e.dir.readFileAlloc(a, twin, 1 << 30) catch continue;
        const p = try convert.read(a, try e.dir.readFileAlloc(a, e.basename, 1 << 30));
        const q = try convert.read(a, xb);
        const size = scene.sub(p.bounds().hi, p.bounds().lo);
        const by = @max(size[0], size[1], size[2]);
        std.debug.print("{s}: {d}/{d} meshes, length {d}/{d}, size {d:.2}", .{ e.path, p.meshes.items.len, q.meshes.items.len, p.length(), q.length(), by });
        var worst: f32 = 0;
        var where: []const u8 = "";
        var first: f32 = 0;
        for (p.meshes.items) |m| {
            const n = for (q.meshes.items) |n| {
                if (alike(n.name, m.name) and n.points.len > 0) break n;
            } else {
                std.debug.print(" no {s}", .{m.name});
                continue;
            };
            var said = false;
            var t: f32 = 0;
            while (t <= @min(p.length(), q.length())) : (t += 1) {
                const x = m.place(t);
                const y = n.place(t);
                const u = around(m, &x);
                const v = around(n, &y);
                for (u, v) |g, h| {
                    if (@abs(g - h) / by > worst) {
                        worst = @abs(g - h) / by;
                        where = m.name;
                    }
                    if (@abs(g - h) / by > 0.01 and !said) {
                        said = true;
                        std.debug.print("\n  {s} at {d}: {any} not {any}\n", .{ m.name, t, u, v });
                    }
                    if (t == 0) first = @max(first, @abs(g - h) / by);
                }
            }
        }
        std.debug.print("  apart {d:.4} at first, {d:.4} at most ({s})\n", .{ first, worst, where });
    }
}
// The .x names have an x3ds_ prefix, and _ for invalid characters
fn alike(x: []const u8, name: []const u8) bool {
    if (x.len < name.len) return false;
    for (x[x.len - name.len ..], name) |p, q| if (p != q and p != '_') return false;
    return true;
}
fn around(m: scene.Mesh, x: *const motion.Matrix) [6]f32 {
    var b = [6]f32{ 1e30, 1e30, 1e30, -1e30, -1e30, -1e30 };
    for (m.faces) |f| for (f.v) |i| {
        const p = motion.point(m.points[i], x);
        for (0..3) |k| {
            b[k] = @min(b[k], p[k]);
            b[k + 3] = @max(b[k + 3], p[k]);
        }
    };
    return b;
}
