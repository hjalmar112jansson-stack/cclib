const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // primitives has no dependencies
    const primitives = b.addModule("primitives", .{
        .root_source_file = b.path("cclib/primitives/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // concurrent_structures depends on primitives
    const concurrent_structures = b.addModule("concurrent_structures", .{
        .root_source_file = b.path("cclib/concurrent_structures/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "primitives", .module = primitives },
        },
    });

    // tests depend on concurrent_structures
    const test_module = b.createModule(.{
        .root_source_file = b.path("cclib/tests/tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "concurrent_structures", .module = concurrent_structures },
        },
    });

    const tests = b.addTest(.{
        .root_module = test_module,
    });

    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(&run_tests.step);
}