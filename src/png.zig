const std = @import("std");

// Pixels are 0x..RRGGBB; alpha is the coverage
pub fn encode(a: std.mem.Allocator, w: u32, h: u32, px: []const u32, alpha: ?[]const u8) error{OutOfMemory}![]u8 {
    const n: usize = if (alpha != null) 4 else 3;
    const row = w * n;
    // Sub filter:
    const raw = try a.alloc(u8, h * (row + 1));
    defer a.free(raw);
    for (0..h) |y| {
        const o = raw[y * (row + 1) ..][0 .. row + 1];
        o[0] = 1;
        var was: [4]u8 = @splat(0);
        for (0..w) |x| {
            const c = px[y * w + x];
            const now = [4]u8{ @truncate(c >> 16), @truncate(c >> 8), @truncate(c), if (alpha) |q| q[y * w + x] else 255 };
            for (0..n) |i| o[1 + x * n + i] = now[i] -% was[i];
            was = now;
        }
    }
    var z: std.ArrayListUnmanaged(u8) = .empty;
    defer z.deinit(a);
    var from = std.io.fixedBufferStream(raw);
    std.compress.zlib.compress(from.reader(), z.writer(a), .{}) catch return error.OutOfMemory;

    var o: std.ArrayListUnmanaged(u8) = .empty;
    errdefer o.deinit(a);
    try o.appendSlice(a, "\x89PNG\r\n\x1a\n");
    var head: [13]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 8, if (n == 4) 6 else 2, 0, 0, 0 };
    std.mem.writeInt(u32, head[0..4], w, .big);
    std.mem.writeInt(u32, head[4..8], h, .big);
    try chunk(a, &o, "IHDR", &head);
    try chunk(a, &o, "IDAT", z.items);
    try chunk(a, &o, "IEND", "");
    return o.toOwnedSlice(a);
}
fn chunk(a: std.mem.Allocator, o: *std.ArrayListUnmanaged(u8), name: *const [4]u8, b: []const u8) !void {
    const w = o.writer(a);
    try w.writeInt(u32, @intCast(b.len), .big);
    const from = o.items.len;
    try w.writeAll(name);
    try w.writeAll(b);
    try w.writeInt(u32, std.hash.Crc32.hash(o.items[from..]), .big);
}
