const std = @import("std");
const scene = @import("scene.zig");
const motion = @import("motion.zig");
const polygons = @import("polygons.zig");
const xf = @import("basicz").bz.xfile;
const Model = @import("basicz").bz.model.Model;
const Scene = scene.Scene;
const Object = xf.Object;
const Matrix = motion.Matrix;
const mul = motion.mul;
const one = motion.one;

pub const Error = error{ NotX, BadMesh, NoMesh, OutOfMemory };

pub fn is(b: []const u8) bool {
    return std.mem.startsWith(u8, b, "xof ");
}

// READING

pub fn read(al: std.mem.Allocator, b: []const u8) Error!Scene {
    var f = xf.File.init(al);
    defer f.deinit();
    f.read(xf.standard) catch return error.OutOfMemory;
    f.read(b) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.NotX;
    var r: Reader = .{ .s = .init(al), .known = .init(al) };
    defer r.known.deinit();
    defer r.from.deinit(al);
    errdefer r.s.deinit();
    for (f.objects.items) |o| try r.object(o, &one, "", null, 0);
    if (r.s.meshes.items.len == 0) return error.NoMesh;
    if (r.animated) if (r.skinned) {
        r.s.bent = true;
        r.s.by_engine = true;
    } else try r.movement(al, &f);
    return r.s;
}

const Reader = struct {
    s: Scene,
    known: std.AutoHashMap(*const Object, u32),
    from: std.ArrayListUnmanaged(From) = .empty,
    animated: bool = false,
    skinned: bool = false,

    const From = struct { frame: ?*const Object, rest: Matrix };

    fn object(r: *Reader, o: *const Object, m: *const Matrix, name: []const u8, frame: ?*const Object, depth: usize) Error!void {
        if (depth > 60) return;
        if (o.is("Frame")) {
            var own = one;
            for (o.children) |c| if (c.object.is("FrameTransformMatrix")) {
                for (0..16) |i| own[i / 4][i % 4] = c.object.f(i * 4);
            };
            const here = mul(&own, m);
            for (o.children) |c| try r.object(c.object, &here, if (o.name.len > 0) o.name else name, o, depth + 1);
        } else if (o.is("Mesh")) {
            const n = r.s.meshes.items.len;
            try r.mesh(o, m, name);
            if (r.s.meshes.items.len > n) try r.from.append(r.known.allocator, .{ .frame = frame, .rest = m.* });
        } else if (o.is("AnimationSet")) {
            for (o.children) |c| r.animated = r.animated or c.object.is("Animation");
        }
    }

    fn mesh(r: *Reader, o: *const Object, m: *const Matrix, frame: []const u8) Error!void {
        const a = r.s.arena.allocator();
        const from = o.member("vertices") orelse return error.BadMesh;
        const np: usize = o.u(0);
        if (np > o.data.len / 12) return error.BadMesh;
        const nf = o.u(o.member("nFaces") orelse return error.BadMesh);
        var at = o.member("faces") orelse return error.BadMesh;
        if (nf > o.data.len / 4) return error.BadMesh;

        var normals: ?*const Object = null;
        var coords: ?*const Object = null;
        var list: ?*const Object = null;
        for (o.children) |c| {
            const x = c.object;
            if (x.is("MeshNormals")) normals = x;
            if (x.is("MeshTextureCoords")) coords = x;
            if (x.is("MeshMaterialList")) list = x;
            if (x.is("MeshVertexColors")) r.s.colored = true;
            if (x.is("SkinWeights")) {
                r.s.skinned = true;
                r.skinned = true;
            }
        }

        const points = try a.alloc([3]f32, np);
        for (points, 0..) |*p, i| p.* = place(three(o, from + i * 12), m);
        var uvs: [][2]f32 = &.{};
        if (coords) |q| if (q.u(0) > 0) {
            uvs = try a.alloc([2]f32, np);
            for (uvs, 0..) |*x, i| x.* = if (i < q.u(0)) .{ finite(q.f(4 + i * 8)), finite(q.f(8 + i * 8)) } else .{ 0, 0 };
        };
        var own: std.ArrayListUnmanaged(u32) = .empty;
        var which: usize = 0;
        var which_count: u32 = 0;
        if (list) |l| {
            for (l.children) |c| if (c.object.is("Material")) try own.append(a, try r.material(c.object));
            which = l.member("faceIndexes") orelse 0;
            which_count = l.u(l.member("nFaceIndexes") orelse 0);
        }

        // Normals turn with the space, but don't scale:
        const x = [3]f32{ m[0][0], m[0][1], m[0][2] };
        const y = [3]f32{ m[1][0], m[1][1], m[1][2] };
        const z = [3]f32{ m[2][0], m[2][1], m[2][2] };
        const mirrored = scene.dot(scene.cross(x, y), z) < 0;
        const turn = [3][3]f32{ scene.cross(y, z), scene.cross(z, x), scene.cross(x, y) };

        var nat: usize = 0;
        var nfrom: usize = 0;
        if (normals) |q| {
            nfrom = q.member("normals") orelse 0;
            nat = q.member("faceNormals") orelse 0;
        }
        var faces: std.ArrayListUnmanaged(scene.Face) = .empty;
        var asked: usize = 0;
        var against: usize = 0;
        for (0..nf) |i| {
            const n: usize = o.u(at);
            const nn: usize = if (normals) |q| q.u(nat) else 0;
            at += 4;
            nat += 4;
            if (n > o.data.len / 4) return error.BadMesh;
            defer {
                at += n * 4;
                nat += nn * 4;
            }
            const k: ?u32 = if (own.items.len == 0) null else own.items[@min(own.items.len - 1, if (which_count == 0) 0 else list.?.u(which + 4 * @min(i, which_count - 1)))];
            for (2..@max(2, n)) |j| {
                var f: scene.Face = .{ .v = undefined, .n = undefined, .material = k };
                const c = if (mirrored) [3]usize{ 0, j, j - 1 } else [3]usize{ 0, j - 1, j };
                for (&f.v, c) |*v, q| v.* = o.u(at + 4 * q);
                if (@max(f.v[0], f.v[1], f.v[2]) >= np) {
                    r.s.broken += 1;
                    continue;
                }
                const flat = scene.unit(scene.across(.{ points[f.v[0]], points[f.v[1]], points[f.v[2]] }));
                for (&f.n, c) |*v, q| {
                    v.* = flat;
                    if (nn != n) continue;
                    const e = three(normals.?, nfrom + 12 * @as(usize, normals.?.u(nat + 4 * q)));
                    var w: [3]f32 = undefined;
                    for (&w, 0..) |*u, l| u.* = e[0] * turn[0][l] + e[1] * turn[1][l] + e[2] * turn[2][l];
                    if (mirrored) w = .{ -w[0], -w[1], -w[2] };
                    asked += 1;
                    against += @intFromBool(scene.dot(w, flat) < 0);
                    w = scene.unit(w);
                    if (scene.dot(w, w) > 0) v.* = w;
                }
                try faces.append(a, f);
            }
        }
        if (faces.items.len == 0) return;
        // Exporters disagree on the winding in mirrored frames, so trust
        // the normals:
        if (against * 2 > asked) for (faces.items) |*f| {
            std.mem.swap(u32, &f.v[1], &f.v[2]);
            std.mem.swap([3]f32, &f.n[1], &f.n[2]);
        };
        const name = if (frame.len > 0) frame else o.name;
        try r.s.meshes.append(a, .{ .name = try a.dupe(u8, name), .points = points, .uvs = uvs, .faces = faces.items });
    }

    fn movement(r: *Reader, al: std.mem.Allocator, f: *const xf.File) !void {
        var arena = std.heap.ArenaAllocator.init(al);
        defer arena.deinit();
        const a = arena.allocator();
        var m = Model.load(al, f) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else {};
        defer m.deinit();
        if (m.length <= 0) return;
        // Ticks per second, or the usual value if missing:
        r.s.rate = for (f.objects.items) |o| {
            if (o.is("AnimTicksPerSecond") and o.u(0) > 0) break @floatFromInt(o.u(0));
        } else if (m.length > 1000) 4800 else 30;

        var seen: Seen = .{ .a = a, .m = &m };
        for (r.s.meshes.items, r.from.items) |*mesh_, from| {
            const node = m.named.get(from.frame orelse continue) orelse continue;
            var times: std.ArrayListUnmanaged(f32) = .empty;
            var movers: usize = 0;
            var up: ?u32 = node;
            while (up) |n| : (up = m.nodes.items[n].parent) for (m.animations.items) |*an| if (an.node == n) {
                movers += 1;
                inline for (.{ "rotation", "scale", "position", "matrix" }) |k| for (@field(an, k)) |q| try times.append(a, q.time);
            };
            try motion.follow(a, r.s.arena.allocator(), mesh_, &from.rest, &seen, node, times.items, movers > 1);
        }
    }

    const Seen = struct {
        a: std.mem.Allocator,
        m: *Model,
        known: std.AutoHashMapUnmanaged(u32, []Matrix) = .empty,

        pub fn pose(x: *Seen, node: u32, time: f32) !?motion.Pose {
            const e = try x.known.getOrPut(x.a, @bitCast(time));
            if (!e.found_existing) {
                const out = try x.a.alloc(@TypeOf(x.m.nodes.items[0].local), x.m.nodes.items.len);
                x.m.poseAt(time);
                x.m.places(out);
                e.value_ptr.* = try x.a.alloc(Matrix, out.len);
                for (out, e.value_ptr.*) |v, *w| for (v, w) |p, *q| {
                    q.* = p;
                };
            }
            const w = &e.value_ptr.*[node];
            return if (motion.finite(w)) .of(w) else null;
        }
        pub fn full(x: *const Seen) bool {
            return x.known.count() > 20000;
        }
    };

    fn material(r: *Reader, o: *const Object) !u32 {
        if (r.known.get(o)) |k| return k;
        const a = r.s.arena.allocator();
        var m: scene.Material = .{
            .name = o.name,
            .diffuse = .{ finite(o.f(0)), finite(o.f(4)), finite(o.f(8)), finite(o.f(12)) },
            .power = finite(o.f(16)),
            .specular = three(o, 20),
            .emissive = three(o, 32),
        };
        for (o.children) |c| if (c.object.is("TextureFilename") or c.object.is("TextureFileName")) {
            m.texture = c.object.string(0);
        };
        const k: u32 = for (r.s.materials.items, 0..) |q, i| {
            if (std.mem.eql(u8, q.name, m.name) and std.mem.eql(u8, q.texture, m.texture) and std.meta.eql(q.diffuse, m.diffuse) and std.meta.eql(q.specular, m.specular) and std.meta.eql(q.emissive, m.emissive) and q.power == m.power) break @intCast(i);
        } else blk: {
            m.name = try a.dupe(u8, m.name);
            m.texture = try a.dupe(u8, m.texture);
            try r.s.materials.append(a, m);
            break :blk @intCast(r.s.materials.items.len - 1);
        };
        try r.known.put(o, k);
        return k;
    }
};

fn finite(v: f32) f32 {
    return if (std.math.isFinite(v)) v else 0;
}
fn three(o: *const Object, at: usize) [3]f32 {
    return .{ finite(o.f(at)), finite(o.f(at + 4)), finite(o.f(at + 8)) };
}
fn place(p: [3]f32, m: *const Matrix) [3]f32 {
    var o: [3]f32 = undefined;
    for (&o, 0..) |*v, i| v.* = finite(p[0] * m[0][i] + p[1] * m[1][i] + p[2] * m[2][i] + m[3][i]);
    return o;
}

// WRITING

const W = std.ArrayListUnmanaged(u8).Writer;

pub fn write(al: std.mem.Allocator, s: *const Scene) error{OutOfMemory}![]u8 {
    var arena = std.heap.ArenaAllocator.init(al);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(al);
    const w = out.writer(al);
    try w.writeAll("xof 0303txt 0032\n\nHeader {\n 1;\n 0;\n 1;\n}\n");

    // Reserved words can't be names:
    var names: scene.Names = .{ .a = a };
    for ([_][]const u8{ "Header", "Material", "Mesh", "Frame", "Animation", "AnimationSet", "AnimationKey", "MeshNormals", "MeshTextureCoords", "MeshMaterialList", "MeshFace", "MeshVertexColors", "TextureFilename", "AnimTicksPerSecond", "FrameTransformMatrix", "Matrix4x4", "Vector", "Coords2d", "Quaternion", "ColorRGB", "ColorRGBA", "IndexedColor", "Boolean", "Boolean2d", "SkinWeights", "template", "array", "word", "dword", "float", "double", "char", "uchar", "byte", "sword", "sdword", "string", "lpstr", "cstring", "unicode", "void" }) |n| _ = try names.take(n);

    const materials = try a.alloc([]const u8, s.materials.items.len + 1);
    for (s.materials.items, materials[0..s.materials.items.len]) |m, *n| {
        n.* = try names.unique(try word(a, m.name, "Mat"), 200);
        try writeMaterial(w, n.*, m);
    }
    materials[s.materials.items.len] = "";
    for (s.meshes.items) |m| for (m.faces) |f| if (f.material == null) {
        const n = &materials[s.materials.items.len];
        if (n.len == 0) {
            n.* = try names.unique("Default", 200);
            try writeMaterial(w, n.*, .{});
        }
    };
    const frames = try a.alloc([]const u8, s.meshes.items.len);
    for (s.meshes.items, frames) |m, *n| n.* = try writeMesh(w, al, m, materials, &names);
    if (s.length() > 0) {
        // Older readers need the template:
        try w.print("\ntemplate AnimTicksPerSecond {{\n <9e415a43-7ba6-4a73-8743-b73d47e88476>\n DWORD AnimTicksPerSecond;\n}}\n\nAnimTicksPerSecond {{\n {d};\n}}\n\nAnimationSet {{\n", .{@as(u32, @intFromFloat(std.math.clamp(@round(s.rate), 1, 4e9)))});
        for (s.meshes.items, frames) |m, n| if (m.keys.len > 0) try writeKeys(w, n, m.keys);
        try w.writeAll("}\n");
    }
    return out.toOwnedSlice(al);
}

// Letters, digits, and _, not starting with a digit
fn word(a: std.mem.Allocator, s: []const u8, other: []const u8) ![]const u8 {
    var o: std.ArrayListUnmanaged(u8) = .empty;
    var some = false;
    for (s) |c| {
        const fine = std.ascii.isAlphanumeric(c) or c == '_';
        some = some or fine;
        if (o.items.len == 0 and !std.ascii.isAlphabetic(c)) try o.append(a, '_');
        if (fine) try o.append(a, c) else if (o.items[o.items.len - 1] != '_') try o.append(a, '_');
    }
    return if (some) o.items else other;
}

// Always with a point: some readers take 1 for an integer
fn num(w: W, v0: f32) !void {
    const v: f32 = if (std.math.isFinite(v0) and v0 != 0) v0 else 0;
    try w.print("{d}", .{v});
    if (v == @trunc(v)) try w.writeAll(".0");
}
fn nums(w: W, v: []const f32) !void {
    for (v) |x| {
        try num(w, x);
        try w.writeAll(";");
    }
}
fn short(w: W, p: [3]f32, digits: usize) !void {
    var b: [80]u8 = undefined;
    for (p) |v| {
        const n = polygons.number(&b, v, digits);
        try w.writeAll(n);
        try w.writeAll(if (std.mem.indexOfScalar(u8, n, '.') == null) ".0;" else ";");
    }
}
fn next(w: W, i: usize, n: usize) !void {
    try w.writeAll(if (i + 1 < n) ",\n" else ";\n");
}

fn writeMaterial(w: W, name: []const u8, m: scene.Material) !void {
    try w.print("\nMaterial {s} {{\n ", .{name});
    try nums(w, &m.diffuse);
    try w.writeAll(";\n ");
    try nums(w, &.{m.power});
    try w.writeAll("\n ");
    try nums(w, &m.specular);
    try w.writeAll(";\n ");
    try nums(w, &m.emissive);
    try w.writeAll(";\n");
    if (m.texture.len > 0) {
        try w.writeAll(" TextureFilename {\n  \"");
        for (m.texture) |c| switch (c) {
            '\\' => try w.writeAll("\\\\"),
            '"', '\n', '\r' => {},
            else => try w.writeByte(c),
        };
        try w.writeAll("\";\n }\n");
    }
    try w.writeAll("}\n");
}

fn writeMesh(w: W, al: std.mem.Allocator, m: scene.Mesh, materials: []const []const u8, names: *scene.Names) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(al);
    defer arena.deinit();
    const a = arena.allocator();
    const name = try names.unique(try word(names.a, m.name, "Object"), 200);
    try w.print("\nFrame {s} {{\n FrameTransformMatrix {{\n", .{name});
    const back = if (m.keys.len > 0) motion.inverse(&m.rest) orelse one else one;
    const rest = if (m.keys.len > 0) m.rest else one;
    for (rest, 0..) |row, i| {
        try w.writeAll("  ");
        for (row, 0..) |v, j| {
            try num(w, v);
            if (i * 4 + j < 15) try w.writeAll(",");
        }
        try w.writeAll(if (i < 3) "\n" else ";;\n");
    }
    const shape = try polygons.of(a, &m, if (m.keys.len > 0) &back else null);
    try w.print(" }}\n Mesh {{\n  {d};\n", .{shape.points.len});
    for (shape.points, 0..) |p, i| {
        try w.writeAll("  ");
        try short(w, p, shape.digits);
        try next(w, i, shape.points.len);
    }
    const all = shape.all;
    try w.print("  {d};\n", .{all.len});
    for (all, 0..) |f, i| {
        try w.print("  {d};", .{f.c.len});
        for (f.c, 0..) |c, n| try w.print("{s}{d}", .{ if (n == 0) "" else ",", c.v });
        try w.writeAll(";");
        try next(w, i, all.len);
    }
    try w.print("  MeshNormals {{\n   {d};\n", .{shape.normals.len});
    for (shape.normals, 0..) |n, i| {
        try w.writeAll("   ");
        try short(w, n, 4);
        try next(w, i, shape.normals.len);
    }
    try w.print("   {d};\n", .{all.len});
    for (all, 0..) |f, i| {
        try w.print("   {d};", .{f.c.len});
        for (f.c, 0..) |c, n| try w.print("{s}{d}", .{ if (n == 0) "" else ",", c.n });
        try w.writeAll(";");
        try next(w, i, all.len);
    }
    try w.writeAll("  }\n");

    if (m.uvs.len > 0) {
        try w.print("  MeshTextureCoords {{\n   {d};\n", .{m.uvs.len});
        for (m.uvs, 0..) |q, i| {
            try w.writeAll("   ");
            try nums(w, &q);
            try next(w, i, m.uvs.len);
        }
        try w.writeAll("  }\n");
    }

    var own: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    for (all) |f| try own.put(a, f.material orelse @intCast(materials.len - 1), {});
    try w.print("  MeshMaterialList {{\n   {d};\n   {d};\n", .{ own.count(), all.len });
    for (all, 0..) |f, i| {
        try w.print("   {d}", .{own.getIndex(f.material orelse @intCast(materials.len - 1)).?});
        try next(w, i, all.len);
    }
    for (own.keys()) |k| try w.print("   {{ {s} }}\n", .{materials[k]});
    try w.writeAll("  }\n }\n}\n");
    return name;
}

fn writeKeys(w: W, frame: []const u8, keys: []const motion.Key) !void {
    try w.print(" Animation {{\n  {{ {s} }}\n", .{frame});
    inline for (.{ "turn", "size", "place" }, 0..) |part, kind| {
        const first = @field(keys[0].pose, part);
        const same = motion.still(keys, part);
        const list = if (same) keys[0..1] else keys;
        try w.print("  AnimationKey {{\n   {d};\n   {d};\n", .{ kind, list.len });
        for (list, 0..) |k, i| {
            try w.print("   {d};{d};", .{ @as(u32, @intFromFloat(std.math.clamp(@round(k.time), 0, 4e9))), first.len });
            for (@field(k.pose, part), 0..) |v, j| {
                if (j > 0) try w.writeAll(",");
                try num(w, v);
            }
            try w.writeAll(if (i + 1 < list.len) ";;,\n" else ";;;\n");
        }
        try w.writeAll("  }\n");
    }
    try w.writeAll(" }\n");
}
