const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zinkywhat = b.addModule("zinkywhat", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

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
