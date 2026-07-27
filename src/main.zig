const std = @import("std");
const Engine = @import("engine.zig").Engine;

pub fn main(init: std.process.Init) !void {
    // var debug_alloc = std.heap.DebugAllocator(.{}){};
    // defer _ = debug_alloc.deinit();

    var engine = try Engine.init(init.arena.allocator(), init.io);
    defer engine.deinit();

    try engine.run();
}
