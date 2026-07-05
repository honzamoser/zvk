const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // 1. Get the vulkan-zig generator from the package manager
    const vk_gen = b.dependency("vulkan", .{}).artifact("vulkan-zig-generator");
    const vk_generate_cmd = b.addRunArtifact(vk_gen);

    // 2. Feed it the registry we copied
    vk_generate_cmd.addFileArg(b.path("vk.xml"));

    // 3. Extract the generated zig file into a native module
    const vk_zig = vk_generate_cmd.addOutputFileArg("vk.zig");
    const vk_mod = b.createModule(.{ .root_source_file = vk_zig });

    const src_module = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize });

    const exe = b.addExecutable(.{
        .name = "vulkan-windows-app",
        .root_module = src_module,
    });

    // 4. Inject the module so we can use `@import("vulkan")`
    exe.root_module.addImport("vulkan", vk_mod);

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);
}
