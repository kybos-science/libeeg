const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    _ = b.addModule("eeg", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const module = b.createModule(.{
        .root_source_file = b.path("src/c_api.zig"),
        .pic = true,
        .target = target,
        .optimize = optimize,
    });
    const lib = b.addLibrary(.{
        .name = "eeg",
        .root_module = module,
        .linkage = if (b.option(bool, "shared", "Build shared library") orelse false) .dynamic else .static,
    });
    b.installArtifact(lib);
    b.installFile("include/eeg.h", "include/eeg.h");
    b.installFile("include/eeg_analysis.h", "include/eeg_analysis.h");
    const tests = b.addRunArtifact(b.addTest(.{ .root_module = module }));
    b.step("test", "Run native tests").dependOn(&tests.step);
}
