const std = @import("std");
const sdl3 = @import("sdl3");
const Window = @import("platform/window.zig").Window;
const Renderer = @import("graphics/vulkan.zig").Renderer;

pub const Engine = struct {
    allocator: std.mem.Allocator,
    window: Window,
    renderer: Renderer,
    is_running: bool,
    sdl_window: sdl3.video.Window,

    pub fn init(allocator: std.mem.Allocator, io: std.Io) !Engine {
        const init_flags = sdl3.InitFlags{ .video = true, .events = true };
        try sdl3.init(init_flags);
        // defer sdl3.quit(init_flags);

        // Initial window setup.
        const sdl_window = try sdl3.video.Window.init("Hello SDL3", 800, 600, .{ .vulkan = true });
        const sdl_props = try sdl_window.getProperties();

        if (sdl_props.win32_instance.?.value == null or sdl_props.win32_hwnd.?.value == null) @panic("Could not find hinstsance");

        var window: Window = .{ .hinstance = sdl_props.win32_instance.?.value.?, .hwnd = sdl_props.win32_hwnd.?.value.?, .should_close = false };

        // var window = try Window.init(800, 600, "Zig 2D Engine");

        // Pass the window into the renderer so it can bind the surface
        const renderer = try Renderer.init(allocator, io, &window);

        return Engine{ .allocator = allocator, .window = window, .renderer = renderer, .is_running = true, .sdl_window = sdl_window };
    }

    pub fn deinit(self: *Engine) void {
        self.renderer.deinit() catch std.log.err("Could not deinitialize renderer.", .{});
        self.window.deinit();
        self.sdl_window.deinit();
        sdl3.quit(sdl3.InitFlags{ .video = true, .events = true });
    }

    pub fn run(self: *Engine) !void {
        while (self.is_running) {
            while (sdl3.events.poll()) |event| {
                switch (event) {
                    .quit => {
                        self.is_running = false;
                    },
                    .window_exposed => {},
                    .window_moved => {
                        std.log.info("Window moved", .{});
                    },
                    else => {},
                }
            }

            // 2. Render the Frame
            const image_idx = try self.renderer.beginFrame();
            // (In the future: Draw sprites here)
            try self.renderer.endFrame(image_idx);
        }
    }
};
