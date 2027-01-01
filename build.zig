const std = @import("std");

pub fn build(b: *std.Build) void {
    const module = b.createModule(.{
        .root_source_file = b.path("eeg.zig"),
        .pic = true,
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    const lib = b.addLibrary(.{
        .name = "eeg",
        .root_module = module,
        .linkage = if (b.option(bool, "shared", "Build shared library") orelse false) .dynamic else .static,
    });
    b.installArtifact(lib);
    b.installFile("eeg.h", "include/eeg.h");
    const tests = b.addRunArtifact(b.addTest(.{ .root_module = module }));
    b.step("test", "Run native tests").dependOn(&tests.step);
}
