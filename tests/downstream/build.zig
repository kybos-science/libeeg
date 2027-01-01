const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("libeeg", .{ .target = target, .optimize = optimize });
    const module = b.createModule(.{
        .root_source_file = b.path("consumer.zig"),
        .target = target,
        .optimize = optimize,
    });
    module.addImport("eeg", dep.module("eeg"));
    b.default_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);
}
