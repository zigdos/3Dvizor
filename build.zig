// zig build           all systems, into build/ (ZDOS needs ../zdos or -Dzdos=)
// zig build native    the current system only
// zig build linux     one system: linux, windows, mac, zdos, web
// zig build dist      packages, into dist/
// zig build web-run   the web version, with a local server
// zig build run
// zig build test      3DVIZOR_MODELS=folder: also those models
const std = @import("std");
const basicz = @import("basicz");

pub fn build(b: *std.Build) void {
    const v = std.SemanticVersion.parse(zon.version) catch @panic("version");
    basicz.game(b, .{
        .name = "3Dvizor",
        .source = b.path("src/main.zig"),
        .version = .{ @intCast(v.major), @intCast(v.minor), @intCast(v.patch), 0 },
        .icon = .{ .ico = b.path("icon/3Dvizor.ico"), .icns = b.path("icon/3Dvizor.icns") },
        .docs = &.{ "README.md", "LICENSE.txt" },
        .midi = false,
    });

    const engine = b.dependency("basicz", .{});
    const target = b.graph.host;
    const shim = b.createModule(.{
        .root_source_file = b.addWriteFiles().add("basicz.zig", "pub const bz = struct { pub const xfile = @import(\"xfile\"); pub const model = @import(\"model\"); pub const picture = @import(\"picture\"); };\n"),
        .target = target,
    });
    const xfile = b.createModule(.{ .root_source_file = engine.path("src/d3dxof/file.zig"), .target = target });
    const model = b.createModule(.{ .root_source_file = engine.path("src/d3d/model.zig"), .target = target });
    model.addImport("xfile", xfile);
    shim.addImport("xfile", xfile);
    shim.addImport("model", model);
    const picture = b.createModule(.{ .root_source_file = engine.path("src/basicz/picture.zig"), .target = target });
    picture.addImport("model", model);
    picture.addImport("zjpeg", b.createModule(.{ .root_source_file = engine.path("src/zjpeg/root.zig"), .target = target }));
    shim.addImport("picture", picture);
    const tests = b.addTest(.{ .root_source_file = b.path("src/tests.zig"), .target = target, .optimize = .ReleaseSafe });
    tests.root_module.addImport("basicz", shim);
    const run = b.addRunArtifact(tests);
    run.has_side_effects = true;
    b.step("test", "Try the converter").dependOn(&run.step);
}

const zon: struct {
    name: @Type(.enum_literal),
    version: []const u8,
    fingerprint: u64,
    minimum_zig_version: []const u8,
    dependencies: struct { basicz: struct { path: []const u8 } },
    paths: []const []const u8,
} = @import("build.zig.zon");
