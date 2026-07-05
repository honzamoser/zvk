const std = @import("std");

const vk = @import("vulkan");

const Window = @import("../platform/window.zig").Window;

extern "kernel32" fn LoadLibraryA(lpLibFileName: [*:0]const u8) ?*anyopaque;
extern "kernel32" fn GetProcAddress(hModule: ?*anyopaque, lpProcName: [*:0]const u8) ?*anyopaque;
extern "kernel32" fn FreeLibrary(hModule: ?*anyopaque) c_int;

pub const Renderer = struct {
    allocator: std.mem.Allocator,

    proc_addr: vk.PfnGetInstanceProcAddr,
    vk_lib: ?*anyopaque,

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

    io: std.Io,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, window: *Window) !Renderer {
        var self: Renderer = undefined;
        self.allocator = allocator;
        self.io = io;

        try self._load_base(); // Populates self.vkb
        try self._load_instance(); // Populates self.vki

        try self._create_surface(window); // Populates self.surface

        const gxi, const pf = try self._select_device();
        try self._create_device(gxi, pf);

        try self._create_swapchain(gxi, pf);

        // Move ALL your Vulkan initialization code here.
        // 1. Load library and get pfnGetInstanceProcAddr
        // 2. Create Instance
        // 3. self.surface = try window.createSurface(self.vki, self.instance);
        // 4. Select GPU and Queues
        // 5. Create Logical Device
        // 6. Create Swapchain, ImageViews, RenderPass, and Framebuffers

        return self;
    }

    fn _create_swapchain(self: *Renderer, graphics_family: u32, present_family: u32) !void {
        const capabilities = try self.vki.getPhysicalDeviceSurfaceCapabilitiesKHR(self.physical_device, self.surface);

        var format_count: u32 = 0;
        _ = try self.vki.getPhysicalDeviceSurfaceFormatsKHR(self.physical_device, self.surface, &format_count, null);
        const formats = try self.allocator.alloc(vk.SurfaceFormatKHR, format_count);
        defer self.allocator.free(formats);
        _ = try self.vki.getPhysicalDeviceSurfaceFormatsKHR(self.physical_device, self.surface, &format_count, formats.ptr);

        var present_mode_count: u32 = 0;
        _ = try self.vki.getPhysicalDeviceSurfacePresentModesKHR(self.physical_device, self.surface, &present_mode_count, null);
        const present_modes = try self.allocator.alloc(vk.PresentModeKHR, present_mode_count);
        defer self.allocator.free(present_modes);
        _ = try self.vki.getPhysicalDeviceSurfacePresentModesKHR(self.physical_device, self.surface, &present_mode_count, present_modes.ptr);

        // Choose Format
        const surface_format = blk: {
            for (formats) |f| {
                if (f.format == .b8g8r8a8_srgb and f.color_space == .srgb_nonlinear_khr) break :blk f;
            }
            break :blk formats[0];
        };

        // Choose Present Mode
        const present_mode = blk: {
            for (present_modes) |m| {
                if (m == .mailbox_khr) break :blk m;
            }
            break :blk .fifo_khr;
        };

        const extent = capabilities.current_extent;
        const image_count = @min(capabilities.max_image_count, capabilities.min_image_count + 1);

        const queue_indices = [_]u32{ graphics_family, present_family };
        const sharing_mode: vk.SharingMode = if (graphics_family != present_family) .concurrent else .exclusive;

        const swapchain_create_info = vk.SwapchainCreateInfoKHR{
            .flags = .{},
            .surface = self.surface,
            .min_image_count = image_count,
            .image_format = surface_format.format,
            .image_color_space = surface_format.color_space,
            .image_extent = extent,
            .image_array_layers = 1,
            .image_usage = .{ .color_attachment_bit = true },
            .image_sharing_mode = sharing_mode,
            .queue_family_index_count = if (sharing_mode == .concurrent) 2 else 0,
            .p_queue_family_indices = if (sharing_mode == .concurrent) &queue_indices else null,
            .pre_transform = capabilities.current_transform,
            .composite_alpha = .{ .opaque_bit_khr = true },
            .present_mode = present_mode,
            .clipped = vk.Bool32.true,
            .old_swapchain = .null_handle,
        };

        const swapchain = try self.vkd.createSwapchainKHR(self.device, &swapchain_create_info, null);

        std.debug.print("Swapchain created successfully! Extent: {}x{}\n", .{ extent.width, extent.height });

        // 9. Get Swapchain Images
        var swapchain_image_count: u32 = 0;
        _ = try self.vkd.getSwapchainImagesKHR(self.device, swapchain, &swapchain_image_count, null);

        const swapchain_images = try self.allocator.alloc(vk.Image, swapchain_image_count);
        defer self.allocator.free(swapchain_images);

        _ = try self.vkd.getSwapchainImagesKHR(self.device, swapchain, &swapchain_image_count, swapchain_images.ptr);

        // 10. Create Image Views
        const swapchain_image_views = try self.allocator.alloc(vk.ImageView, swapchain_image_count);
        // Remember to destroy these later!
        // In a real app, don't defer here; store these in your engine state struct.

        for (swapchain_images, 0..) |image, i| {
            const img_create_info = vk.ImageViewCreateInfo{
                .flags = .{},
                .image = image,
                .view_type = .@"2d",
                .format = surface_format.format, // Reuse the format from step 2
                .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
                .subresource_range = .{
                    .aspect_mask = .{ .color_bit = true },
                    .base_mip_level = 0,
                    .level_count = 1,
                    .base_array_layer = 0,
                    .layer_count = 1,
                },
            };

            swapchain_image_views[i] = try self.vkd.createImageView(self.device, &img_create_info, null);
        }

        std.debug.print("Created {} ImageViews!\n", .{swapchain_image_count});

        // 11. Create Render Pass
        const color_attachment = vk.AttachmentDescription{
            .flags = .{},
            .format = surface_format.format,
            .samples = .{ .@"1_bit" = true },
            .load_op = .clear, // Clear the screen when the render pass starts
            .store_op = .store, // Keep the drawing in memory so we can see it
            .stencil_load_op = .dont_care,
            .stencil_store_op = .dont_care,
            .initial_layout = .undefined,
            .final_layout = .present_src_khr, // Layout required for presenting to the screen
        };

        const color_attachment_ref = vk.AttachmentReference{
            .attachment = 0,
            .layout = .color_attachment_optimal,
        };

        const subpass = vk.SubpassDescription{
            .flags = .{},
            .pipeline_bind_point = .graphics,
            .input_attachment_count = 0,
            .p_input_attachments = undefined,
            .color_attachment_count = 1,
            .p_color_attachments = @ptrCast(&color_attachment_ref),
            .p_resolve_attachments = null,
            .p_depth_stencil_attachment = null,
            .preserve_attachment_count = 0,
            .p_preserve_attachments = undefined,
        };

        const render_pass_info = vk.RenderPassCreateInfo{
            .flags = .{},
            .attachment_count = 1,
            .p_attachments = @ptrCast(&color_attachment),
            .subpass_count = 1,
            .p_subpasses = @ptrCast(&subpass),
            .dependency_count = 0,
            .p_dependencies = undefined,
        };

        const render_pass = try self.vkd.createRenderPass(self.device, &render_pass_info, null);

        // 12. Create Framebuffers
        const swapchain_framebuffers = try self.allocator.alloc(vk.Framebuffer, swapchain_image_count);

        for (swapchain_image_views, 0..) |view, i| {
            const attachments = [_]vk.ImageView{view};

            const framebuffer_info = vk.FramebufferCreateInfo{
                .flags = .{},
                .render_pass = render_pass,
                .attachment_count = 1,
                .p_attachments = &attachments,
                .width = extent.width,
                .height = extent.height,
                .layers = 1,
            };

            swapchain_framebuffers[i] = try self.vkd.createFramebuffer(self.device, &framebuffer_info, null);
        }

        // 13. Command Pool & Buffer
        const pool_info = vk.CommandPoolCreateInfo{
            .flags = .{ .reset_command_buffer_bit = true },
            .queue_family_index = graphics_family, // We found this in step 6
        };

        const command_pool = try self.vkd.createCommandPool(self.device, &pool_info, null);
        defer self.vkd.destroyCommandPool(self.device, command_pool, null);

        const alloc_info = vk.CommandBufferAllocateInfo{
            .command_pool = command_pool,
            .level = .primary,
            .command_buffer_count = 1,
        };

        var command_buffer: vk.CommandBuffer = undefined;
        try self.vkd.allocateCommandBuffers(self.device, &alloc_info, @ptrCast(&command_buffer));

        // 14. Rendering a Frame

        // Acquire the next image index from the swapchain (timeout is max u64)

        const image_index = (try self.vkd.acquireNextImageKHR(self.device, swapchain, std.math.maxInt(u64), .null_handle, .null_handle)).image_index;

        // Record Commands
        const begin_info = vk.CommandBufferBeginInfo{
            .flags = .{},
            .p_inheritance_info = null,
        };
        try self.vkd.beginCommandBuffer(command_buffer, &begin_info);

        const clear_color = vk.ClearValue{
            .color = .{ .float_32 = [_]f32{ 1.0, 0.0, 0.0, 1.0 } }, // Bright Red!
        };

        const render_pass_begin_info = vk.RenderPassBeginInfo{
            .render_pass = render_pass,
            .framebuffer = swapchain_framebuffers[image_index], // Use the target we just acquired
            .render_area = .{
                .offset = .{ .x = 0, .y = 0 },
                .extent = extent,
            },
            .clear_value_count = 1,
            .p_clear_values = @ptrCast(&clear_color),
        };

        self.vkd.cmdBeginRenderPass(command_buffer, &render_pass_begin_info, .@"inline");
        // (If we had a graphics pipeline, we would cmdBindPipeline and cmdDraw here)
        self.vkd.cmdEndRenderPass(command_buffer);
        try self.vkd.endCommandBuffer(command_buffer);

        // Submit to Graphics Queue
        const graphics_queue: vk.Queue = self.vkd.getDeviceQueue(self.device, graphics_family, 0);

        const submit_info = vk.SubmitInfo{
            .wait_semaphore_count = 0,
            .p_wait_semaphores = undefined,
            .p_wait_dst_stage_mask = undefined,
            .command_buffer_count = 1,
            .p_command_buffers = @ptrCast(&command_buffer),
            .signal_semaphore_count = 0,
            .p_signal_semaphores = undefined,
        };

        try self.vkd.queueSubmit(graphics_queue, @ptrCast(&submit_info), .null_handle);
        try self.vkd.queueWaitIdle(graphics_queue); // Quick hack to ensure drawing is done before presenting

        // Present to Screen
        const present_queue: vk.Queue = self.vkd.getDeviceQueue(self.device, present_family, 0);

        const present_info = vk.PresentInfoKHR{
            .wait_semaphore_count = 0,
            .p_wait_semaphores = undefined,
            .swapchain_count = 1,
            .p_swapchains = @ptrCast(&swapchain),
            .p_image_indices = @ptrCast(&image_index),
            .p_results = null,
        };

        _ = try self.vkd.queuePresentKHR(present_queue, &present_info);

        std.debug.print("Frame Rendered!\n", .{});
        try self.io.sleep(.fromSeconds(3), .awake);
    }

    fn _create_device(self: *Renderer, graphics_family: u32, present_family: u32) !void {
        var queue_create_infos = std.ArrayList(vk.DeviceQueueCreateInfo).empty;
        defer queue_create_infos.deinit(self.allocator);

        const priority: f32 = 1.0;
        try queue_create_infos.append(self.allocator, .{
            .flags = .{},
            .queue_family_index = graphics_family,
            .queue_count = 1,
            .p_queue_priorities = @ptrCast(&priority),
        });

        if (graphics_family != present_family) {
            try queue_create_infos.append(self.allocator, .{
                .flags = .{},
                .queue_family_index = present_family,
                .queue_count = 1,
                .p_queue_priorities = @ptrCast(&priority),
            });
        }

        const device_extensions = [_][*:0]const u8{
            "VK_KHR_swapchain",
        };

        const device_create_info = vk.DeviceCreateInfo{
            .flags = .{},
            .queue_create_info_count = @intCast(queue_create_infos.items.len),
            .p_queue_create_infos = queue_create_infos.items.ptr,
            .enabled_extension_count = @intCast(device_extensions.len),
            .pp_enabled_extension_names = @ptrCast(&device_extensions),
            .enabled_layer_count = 0,
            .pp_enabled_layer_names = undefined,
            .p_enabled_features = null,
        };

        self.device = try self.vki.createDevice(self.physical_device, &device_create_info, null);
        self.vkd = vk.DeviceWrapper.load(self.device, self.vki.dispatch.vkGetDeviceProcAddr orelse unreachable);

        std.debug.print("Logical Device Created Successfully!\n", .{});
    }

    fn _create_surface(self: *Renderer, window: *Window) !void {
        const surface_create_info = vk.Win32SurfaceCreateInfoKHR{
            .flags = .{},
            .hinstance = @ptrCast(window.hinstance),
            .hwnd = @ptrCast(window.hwnd),
        };

        self.surface = try self.vki.createWin32SurfaceKHR(self.instance, &surface_create_info, null);
    }

    fn _select_device(self: *Renderer) !std.meta.Tuple(&.{ u32, u32 }) {
        var device_count: u32 = 0;
        _ = (self.vki.dispatch.vkEnumeratePhysicalDevices).?(self.instance, &device_count, null);
        if (device_count == 0) return error.NoGpuFound;

        std.debug.print("Found {d} devices", .{device_count});

        const physical_devices = try self.allocator.alloc(vk.PhysicalDevice, device_count);
        _ = (self.vki.dispatch.vkEnumeratePhysicalDevices).?(self.instance, &device_count, physical_devices.ptr);
        defer self.allocator.free(physical_devices);

        self.physical_device = physical_devices[0];

        var props: vk.PhysicalDeviceProperties = undefined;
        (self.vki.dispatch.vkGetPhysicalDeviceProperties).?(self.physical_device, &props);

        const device_name = std.mem.sliceTo(&props.device_name, 0);
        std.debug.print("Selected GPU: {s}\n", .{device_name});

        // Set the family queue here as well

        var queue_family_count: u32 = 0;
        (self.vki.dispatch.vkGetPhysicalDeviceQueueFamilyProperties).?(self.physical_device, &queue_family_count, null);

        const queue_families = try self.allocator.alloc(vk.QueueFamilyProperties, queue_family_count);
        defer self.allocator.free(queue_families);

        (self.vki.dispatch.vkGetPhysicalDeviceQueueFamilyProperties).?(self.physical_device, &queue_family_count, queue_families.ptr);

        var graphics_idx: ?u32 = null;
        var present_idx: ?u32 = null;

        for (queue_families, 0..) |family, i| {
            const index: u32 = @intCast(i);

            // Check for Graphics support
            if (family.queue_flags.graphics_bit) graphics_idx = index;

            // Check for Present support on our specific Surface
            const present_support: vk.Bool32 = try self.vki.getPhysicalDeviceSurfaceSupportKHR(self.physical_device, index, self.surface);
            if (present_support == vk.Bool32.true) present_idx = index;

            if (graphics_idx != null and present_idx != null) break;
        }

        const graphics_family = graphics_idx orelse return error.NoGraphicsQueue;
        const present_family = present_idx orelse return error.NoPresentQueue;
        std.debug.print("Found Graphics Queue: {} | Present Queue: {}\n", .{ graphics_family, present_family });

        return .{ graphics_family, present_family };
    }

    /// Populates .vkb with the base Vulkan function pointers.
    fn _load_base(self: *Renderer) !void {
        self.vk_lib = LoadLibraryA("vulkan-1.dll") orelse return error.VulkanLibraryLoadFailed;

        const get_proc_addr_ptr = GetProcAddress(self.vk_lib, "vkGetInstanceProcAddr") orelse return error.VulkanGetProcAddrFailed;
        self.proc_addr = @ptrCast(get_proc_addr_ptr);

        self.vkb = vk.BaseWrapper.load(self.proc_addr);
    }

    /// Populates .vki with the instance-specific Vulkan function pointers.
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
        _ = FreeLibrary(self.vk_lib);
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
