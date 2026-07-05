const std = @import("std");
const vk = @import("../graphics/vulkan.zig");

extern "kernel32" fn LoadLibraryA(lpLibFileName: [*:0]const u8) ?*anyopaque;
extern "kernel32" fn GetProcAddress(hModule: ?*anyopaque, lpProcName: [*:0]const u8) ?*anyopaque;
extern "kernel32" fn FreeLibrary(hModule: ?*anyopaque) c_int;
extern "kernel32" fn GetModuleHandleA(lpModuleName: ?[*:0]const u8) ?*anyopaque;

extern "user32" fn CreateWindowExA(dwExStyle: u32, lpClassName: [*:0]const u8, lpWindowName: [*:0]const u8, dwStyle: u32, x: i32, y: i32, nWidth: i32, nHeight: i32, hWndParent: ?*anyopaque, hMenu: ?*anyopaque, hInstance: ?*anyopaque, lpParam: ?*anyopaque) ?*anyopaque;

pub const Window = struct {
    hwnd: *anyopaque,
    hinstance: *anyopaque,
    should_close: bool,

    pub fn init(width: i32, height: i32, title: [*:0]const u8) !Window {
        const hinstance = GetModuleHandleA(null) orelse return error.NoInstance;
        const hwnd = CreateWindowExA(0, "STATIC", title, 0x10CF0000, 100, 100, width, height, null, null, hinstance, null) orelse return error.WindowCreationFailed;
        // Return the populated Window struct.
        return Window{
            .hwnd = hwnd,
            .hinstance = hinstance,
            .should_close = false,
        };
    }

    pub fn deinit(self: *Window) void {
        _ = self;
        // (Optional) Call DestroyWindow(self.hwnd)
    }

    pub fn pollEvents(self: *Window) void {
        _ = self;
        // In the future, you will put your Win32 PeekMessage loop here
        // to catch OS events (like clicking the "X" button).
        // For now, it can be empty, but it's crucial for a real engine.
    }

    // The Renderer needs to call this to attach Vulkan to the window.
    // We pass in the Vulkan Instance and its wrapper.
    pub fn createSurface(self: *Window, vki: anytype, instance: vk.Instance) !vk.SurfaceKHR {
        const create_info = vk.Win32SurfaceCreateInfoKHR{
            .flags = .{},
            .hinstance = @ptrCast(self.hinstance),
            .hwnd = @ptrCast(self.hwnd),
        };

        // vki.createWin32SurfaceKHR returns the surface directly in newer vulkan-zig versions
        return try vki.createWin32SurfaceKHR(instance, &create_info, null);
    }
};
