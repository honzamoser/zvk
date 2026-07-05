const std = @import("std");
const Engine = @import("engine.zig").Engine;

pub fn main() !void {
    var debug_alloc = std.heap.DebugAllocator(.{}){};
    defer _ = debug_alloc.deinit();

    var engine = try Engine.init(debug_alloc.allocator());
    defer engine.deinit();

    try engine.run();
}
