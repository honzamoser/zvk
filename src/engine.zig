const std = @import("std");
const Window = @import("platform/window.zig").Window;
const Renderer = @import("graphics/vulkan.zig").Renderer;

pub const Engine = struct {
    allocator: std.mem.Allocator,
    window: Window,
    renderer: Renderer,
    is_running: bool,

    pub fn init(allocator: std.mem.Allocator, io: std.Io) !Engine {
        var window = try Window.init(800, 600, "Zig 2D Engine");

        // Pass the window into the renderer so it can bind the surface
        const renderer = try Renderer.init(allocator, io, &window);

        return Engine{
            .allocator = allocator,
            .window = window,
            .renderer = renderer,
            .is_running = true,
        };
    }

    pub fn deinit(self: *Engine) void {
        self.renderer.deinit();
        self.window.deinit();
    }

    pub fn run(self: *Engine) !void {
        while (self.is_running) {
            // 1. Pump OS Events
            self.window.pollEvents();
            if (self.window.should_close) {
                self.is_running = false;
                break;
            }

            // 2. Render the Frame
            const image_idx = try self.renderer.beginFrame();
            // (In the future: Draw sprites here)
            try self.renderer.endFrame(image_idx);
        }
    }
};
