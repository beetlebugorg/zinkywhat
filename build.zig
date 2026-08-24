const std = @import("std");

/// The version, in order of preference: an explicit -Dversion, the git tag, or
/// a placeholder. Tags are the source of truth; nothing is written down in the
/// source where it could drift from the tag that ships it.
fn resolveVersion(b: *std.Build) []const u8 {
    if (b.option([]const u8, "version", "Version string (defaults to the git tag)")) |v| {
        return std.mem.trimStart(u8, v, "v");
    }

    var code: u8 = 0;
    const out = b.runAllowFail(
        &.{ "git", "-C", b.build_root.path orelse ".", "describe", "--tags", "--always", "--dirty" },
        &code,
        .ignore,
    ) catch return "0.0.0-dev";
    if (code != 0) return "0.0.0-dev";

    const trimmed = std.mem.trim(u8, out, " \t\r\n");
    if (trimmed.len == 0) return "0.0.0-dev";
    return std.mem.trimStart(u8, trimmed, "v");
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const options = b.addOptions();
    options.addOption([]const u8, "version", resolveVersion(b));

    const zinkywhat = b.addModule("zinkywhat", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    zinkywhat.addOptions("build_options", options);

    const exe = b.addExecutable(.{
        .name = "zinky",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zinkywhat", .module = zinkywhat }},
        }),
    });
    b.installArtifact(exe);

    // The C ABI, as both a static and a shared library. Both are built from
    // the same source; a C caller picks whichever suits its linking.
    const c_module = b.createModule(.{
        .root_source_file = b.path("src/c_api.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zinkywhat", .module = zinkywhat }},
    });

    const lib_static = b.addLibrary(.{
        .name = "zinkywhat",
        .linkage = .static,
        .root_module = c_module,
    });
    b.installArtifact(lib_static);

    const lib_shared = b.addLibrary(.{
        .name = "zinkywhat",
        .linkage = .dynamic,
        .root_module = c_module,
        // Sets the soname, so a consumer links against libzinkywhat.so.0.
        .version = .{ .major = 0, .minor = 1, .patch = 0 },
    });
    b.installArtifact(lib_shared);

    b.installFile("include/zinkywhat.h", "include/zinkywhat.h");

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    const run_step = b.step("run", "Run the demo tool");
    run_step.dependOn(&run_cmd.step);

    const tests = b.addTest(.{ .root_module = zinkywhat });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);
}
