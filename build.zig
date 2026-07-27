const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const sdl3 = b.dependency("sdl3", .{
        .target = target,
        .optimize = optimize,

        // Lib options.
        // .ext_image = false,
        // .ext_mixer = false,
        // .ext_net = false,
        // .ext_shadercross = false,
        // .ext_shadercross_dxc = false,
        // .ext_ttf = false,
        // .log_message_stack_size = 1024,
        // .main = false,
        // .renderer_debug_text_stack_size = 1024,

        // Options passed directly to https://github.com/castholm/SDL (SDL3 C Bindings):
        // .c_sdl_preferred_linkage = .static,
        // .c_sdl_strip = false,
        // .c_sdl_sanitize_c = .off,
        // .c_sdl_lto = .none,
        // .c_sdl_emscripten_pthreads = false,
        // .c_sdl_install_build_config_h = false,

        // Options if `ext_image` is enabled:
        // .image_enable_bmp = true,
        // .image_enable_gif = true,
        // .image_enable_jpg = true,
        // .image_enable_lbm = true,
        // .image_enable_pcx = true,
        // .image_enable_png = true,
        // .image_enable_pnm = true,
        // .image_enable_qoi = true,
        // .image_enable_svg = true,
        // .image_enable_tga = true,
        // .image_enable_xcf = true,
        // .image_enable_xpm = true,
        // .image_enable_xv = true,
        //
        // Options if `ext_mixer` is enabled:
        // .mixer_shared = false,
        //
        // Options if `ext_net` is enabled:
        // .net_shared = false,
    });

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
    exe.root_module.addImport("sdl3", sdl3.module("sdl3"));

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);
}
