const std = @import("std");
const vk = @import("vulkan");
const Window = @import("../platform/window.zig").Window;

extern "kernel32" fn LoadLibraryA(lpLibFileName: [*:0]const u8) ?*anyopaque;
extern "kernel32" fn GetProcAddress(hModule: ?*anyopaque, lpProcName: [*:0]const u8) ?*anyopaque;
extern "kernel32" fn FreeLibrary(hModule: ?*anyopaque) c_int;

pub const Renderer = struct {
    allocator: std.mem.Allocator,

    proc_addr: vk.PfnGetInstanceProcAddr,

    // 1. Dispatch Wrappers
    vkb: vk.BaseWrapper,
    vki: vk.InstanceWrapper,
    vkd: vk.DeviceWrapper,

    // 2. Core Handles
    instance: vk.Instance,
    surface: vk.SurfaceKHR,
    physical_device: vk.PhysicalDevice,
    device: vk.Device,
    graphics_queue: vk.Queue,
    present_queue: vk.Queue,

    // 3. Swapchain & Rendering targets
    swapchain: vk.SwapchainKHR,
    image_views: []vk.ImageView,
    framebuffers: []vk.Framebuffer,
    render_pass: vk.RenderPass,

    // 4. Commands
    command_pool: vk.CommandPool,
    command_buffer: vk.CommandBuffer,

    pub fn init(allocator: std.mem.Allocator, window: *Window) !Renderer {
        var self: Renderer = undefined;
        self.allocator = allocator;

        try self._load_base();
        try self._load_instance();

        // Move ALL your Vulkan initialization code here.
        // 1. Load library and get pfnGetInstanceProcAddr
        // 2. Create Instance
        // 3. self.surface = try window.createSurface(self.vki, self.instance);
        // 4. Select GPU and Queues
        // 5. Create Logical Device
        // 6. Create Swapchain, ImageViews, RenderPass, and Framebuffers

        return self;
    }

    fn _load_base(self: *Renderer) !void {
        const vk_lib = LoadLibraryA("vulkan-1.dll") orelse return error.VulkanLibraryLoadFailed;
        defer _ = FreeLibrary(vk_lib);

        const get_proc_addr_ptr = GetProcAddress(vk_lib, "vkGetInstanceProcAddr") orelse return error.VulkanGetProcAddrFailed;
        self.proc_addr = @ptrCast(get_proc_addr_ptr);

        self.vkb = vk.BaseWrapper.load(self.proc_addr);
    }

    fn _load_instance(self: *Renderer) !void {
        const app_info = vk.ApplicationInfo{
            .p_application_name = "Zig Windows App",
            .application_version = vk.API_VERSION_1_2.toU32(),
            .p_engine_name = "No Engine",
            .engine_version = vk.API_VERSION_1_2.toU32(),
            .api_version = vk.API_VERSION_1_2.toU32(),
        };

        const extensions = [_][*:0]const u8{
            "VK_KHR_surface",
            "VK_KHR_win32_surface",
        };

        const create_info = vk.InstanceCreateInfo{
            .flags = .{},
            .p_application_info = &app_info,
            .enabled_layer_count = 0,
            .pp_enabled_layer_names = undefined,
            .enabled_extension_count = @intCast(extensions.len),
            .pp_enabled_extension_names = @ptrCast(&extensions),
        };

        self.instance = try self.vkb.createInstance(&create_info, null);
        self.vki = vk.InstanceWrapper.load(self.instance, self.proc_addr);
    }

    pub fn deinit(self: *Renderer) void {
        _ = self;
        // Destroy things in the REVERSE order of creation.
        // e.g., self.vkd.destroyCommandPool(self.device, self.command_pool, null);
        // ...
        // self.vki.destroySurfaceKHR(self.instance, self.surface, null);
        // self.vki.destroyInstance(self.instance, null);
    }

    pub fn beginFrame(self: *Renderer) !u32 {
        _ = self;
        // 1. Acquire next image index from swapchain
        // 2. Begin command buffer
        // 3. Begin render pass
        // return image_index;
        //
        return 0;
    }

    pub fn endFrame(self: *Renderer, image_index: u32) !void {
        _ = self;
        _ = image_index;
        // 1. End render pass and command buffer
        // 2. Submit to graphics queue (with Semaphores/Fences for sync)
        // 3. Present to screen
    }
};
