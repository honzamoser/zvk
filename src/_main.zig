const std = @import("std");
const vk = @import("vulkan");

// Dropping callconv bypasses the `.C` enum bug.
// The default C ABI matches x64 Windows natively.
extern "kernel32" fn LoadLibraryA(lpLibFileName: [*:0]const u8) ?*anyopaque;
extern "kernel32" fn GetProcAddress(hModule: ?*anyopaque, lpProcName: [*:0]const u8) ?*anyopaque;
extern "kernel32" fn FreeLibrary(hModule: ?*anyopaque) c_int;
extern "kernel32" fn GetModuleHandleA(lpModuleName: ?[*:0]const u8) ?*anyopaque;

extern "user32" fn CreateWindowExA(dwExStyle: u32, lpClassName: [*:0]const u8, lpWindowName: [*:0]const u8, dwStyle: u32, x: i32, y: i32, nWidth: i32, nHeight: i32, hWndParent: ?*anyopaque, hMenu: ?*anyopaque, hInstance: ?*anyopaque, lpParam: ?*anyopaque) ?*anyopaque;

pub fn main(init: std.process.Init) !void {
    // 1. Updated for 0.16: DebugAllocator replaces GPA
    var debug_alloc = init.arena;
    const allocator = debug_alloc.allocator();

    // 2. Load the Vulkan library natively using the Windows API
    const vk_lib = LoadLibraryA("vulkan-1.dll") orelse return error.VulkanLoaderNotFound;
    defer _ = FreeLibrary(vk_lib);

    const get_proc_addr_ptr = GetProcAddress(vk_lib, "vkGetInstanceProcAddr") orelse return error.VulkanProcNotFound;

    // Cast the raw Windows opaque pointer to the strict Vulkan function pointer type
    const pfnGetInstanceProcAddr: vk.PfnGetInstanceProcAddr = @ptrCast(get_proc_addr_ptr);

    // 3. New vulkan-zig API wrappers
    const vkb = vk.BaseWrapper.load(pfnGetInstanceProcAddr);

    // 4. Create Instance with Windows Surface Extensions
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

    const instance = try vkb.createInstance(&create_info, null);

    const vki = vk.InstanceWrapper.load(instance, pfnGetInstanceProcAddr);
    defer vki.destroyInstance(instance, null);

    // 4.5 Create a Native Windows Window
    const hinstance = GetModuleHandleA(null) orelse return error.NoInstance;

    // 0x10CF0000 = WS_VISIBLE | WS_OVERLAPPEDWINDOW
    const hwnd = CreateWindowExA(0, "STATIC", "Zig Vulkan Window", 0x10CF0000, 100, 100, 800, 600, null, null, hinstance, null) orelse return error.WindowCreationFailed;

    // Create the Vulkan Surface
    const surface_create_info = vk.Win32SurfaceCreateInfoKHR{
        .flags = .{},
        .hinstance = @ptrCast(hinstance),
        .hwnd = @ptrCast(hwnd),
    };

    const surface = try vki.createWin32SurfaceKHR(instance, &surface_create_info, null);
    defer vki.destroySurfaceKHR(instance, surface, null);

    std.debug.print("Win32 Window and Vulkan Surface Created!\n", .{});

    // Load instance-level functions

    // 5. Select a Physical Device (GPU)
    var device_count: u32 = 0;
    _ = (vki.dispatch.vkEnumeratePhysicalDevices).?(instance, &device_count, null);
    if (device_count == 0) return error.NoGpuFound;

    const physical_devices = try allocator.alloc(vk.PhysicalDevice, device_count);
    _ = (vki.dispatch.vkEnumeratePhysicalDevices).?(instance, &device_count, physical_devices.ptr);

    const physical_device = physical_devices[0];

    var props: vk.PhysicalDeviceProperties = undefined;
    (vki.dispatch.vkGetPhysicalDeviceProperties).?(physical_device, &props);

    const device_name = std.mem.sliceTo(&props.device_name, 0);
    std.debug.print("Selected GPU: {s}\n", .{device_name});

    // 6. Discover Queue Families
    var queue_family_count: u32 = 0;
    (vki.dispatch.vkGetPhysicalDeviceQueueFamilyProperties).?(physical_device, &queue_family_count, null);

    const families = try allocator.alloc(vk.QueueFamilyProperties, queue_family_count);
    defer allocator.free(families);
    (vki.dispatch.vkGetPhysicalDeviceQueueFamilyProperties).?(physical_device, &queue_family_count, families.ptr);

    var graphics_idx: ?u32 = null;
    var present_idx: ?u32 = null;

    for (families, 0..) |family, i| {
        const index: u32 = @intCast(i);

        // Check for Graphics support
        if (family.queue_flags.graphics_bit) graphics_idx = index;

        // Check for Present support on our specific Surface
        const present_support: vk.Bool32 = try vki.getPhysicalDeviceSurfaceSupportKHR(physical_device, index, surface);
        if (present_support == vk.Bool32.true) present_idx = index;

        if (graphics_idx != null and present_idx != null) break;
    }

    const graphics_family = graphics_idx orelse return error.NoGraphicsQueue;
    const present_family = present_idx orelse return error.NoPresentQueue;
    std.debug.print("Found Graphics Queue: {} | Present Queue: {}\n", .{ graphics_family, present_family });

    // 7. Create the Logical Device (Swapchain Ready)
    var queue_create_infos = std.ArrayList(vk.DeviceQueueCreateInfo).empty;
    defer queue_create_infos.deinit(allocator);

    const priority: f32 = 1.0;
    try queue_create_infos.append(allocator, .{
        .flags = .{},
        .queue_family_index = graphics_family,
        .queue_count = 1,
        .p_queue_priorities = @ptrCast(&priority),
    });

    // If the presentation queue is on a different family, we need to request it too
    if (graphics_family != present_family) {
        try queue_create_infos.append(allocator, .{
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

    const device = try vki.createDevice(physical_device, &device_create_info, null);
    const vkd = vk.DeviceWrapper.load(device, vki.dispatch.vkGetDeviceProcAddr orelse unreachable);
    defer vkd.destroyDevice(device, null);

    std.debug.print("Logical Device Created Successfully!\n", .{});

    // Pause for 3 seconds so you can actually see your newly created window!
    //
    //
    // 8. Query Swapchain Support
    const capabilities = try vki.getPhysicalDeviceSurfaceCapabilitiesKHR(physical_device, surface);

    var format_count: u32 = 0;
    _ = try vki.getPhysicalDeviceSurfaceFormatsKHR(physical_device, surface, &format_count, null);
    const formats = try allocator.alloc(vk.SurfaceFormatKHR, format_count);
    defer allocator.free(formats);
    _ = try vki.getPhysicalDeviceSurfaceFormatsKHR(physical_device, surface, &format_count, formats.ptr);

    var present_mode_count: u32 = 0;
    _ = try vki.getPhysicalDeviceSurfacePresentModesKHR(physical_device, surface, &present_mode_count, null);
    const present_modes = try allocator.alloc(vk.PresentModeKHR, present_mode_count);
    defer allocator.free(present_modes);
    _ = try vki.getPhysicalDeviceSurfacePresentModesKHR(physical_device, surface, &present_mode_count, present_modes.ptr);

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
        .surface = surface,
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

    const swapchain = try vkd.createSwapchainKHR(device, &swapchain_create_info, null);
    defer vkd.destroySwapchainKHR(device, swapchain, null);

    std.debug.print("Swapchain created successfully! Extent: {}x{}\n", .{ extent.width, extent.height });

    // 9. Get Swapchain Images
    var swapchain_image_count: u32 = 0;
    _ = try vkd.getSwapchainImagesKHR(device, swapchain, &swapchain_image_count, null);

    const swapchain_images = try allocator.alloc(vk.Image, swapchain_image_count);
    defer allocator.free(swapchain_images);

    _ = try vkd.getSwapchainImagesKHR(device, swapchain, &swapchain_image_count, swapchain_images.ptr);

    // 10. Create Image Views
    const swapchain_image_views = try allocator.alloc(vk.ImageView, swapchain_image_count);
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

        swapchain_image_views[i] = try vkd.createImageView(device, &img_create_info, null);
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

    const render_pass = try vkd.createRenderPass(device, &render_pass_info, null);
    defer vkd.destroyRenderPass(device, render_pass, null);

    // 12. Create Framebuffers
    const swapchain_framebuffers = try allocator.alloc(vk.Framebuffer, swapchain_image_count);
    defer allocator.free(swapchain_framebuffers); // In a real app, keep these alive!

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

        swapchain_framebuffers[i] = try vkd.createFramebuffer(device, &framebuffer_info, null);
    }

    // 13. Command Pool & Buffer
    const pool_info = vk.CommandPoolCreateInfo{
        .flags = .{ .reset_command_buffer_bit = true },
        .queue_family_index = graphics_family, // We found this in step 6
    };

    const command_pool = try vkd.createCommandPool(device, &pool_info, null);
    defer vkd.destroyCommandPool(device, command_pool, null);

    const alloc_info = vk.CommandBufferAllocateInfo{
        .command_pool = command_pool,
        .level = .primary,
        .command_buffer_count = 1,
    };

    var command_buffer: vk.CommandBuffer = undefined;
    try vkd.allocateCommandBuffers(device, &alloc_info, @ptrCast(&command_buffer));

    // 14. Rendering a Frame

    // Acquire the next image index from the swapchain (timeout is max u64)

    const image_index = (try vkd.acquireNextImageKHR(device, swapchain, std.math.maxInt(u64), .null_handle, .null_handle)).image_index;

    // Record Commands
    const begin_info = vk.CommandBufferBeginInfo{
        .flags = .{},
        .p_inheritance_info = null,
    };
    try vkd.beginCommandBuffer(command_buffer, &begin_info);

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

    vkd.cmdBeginRenderPass(command_buffer, &render_pass_begin_info, .@"inline");
    // (If we had a graphics pipeline, we would cmdBindPipeline and cmdDraw here)
    vkd.cmdEndRenderPass(command_buffer);
    try vkd.endCommandBuffer(command_buffer);

    // Submit to Graphics Queue
    const graphics_queue: vk.Queue = vkd.getDeviceQueue(device, graphics_family, 0);

    const submit_info = vk.SubmitInfo{
        .wait_semaphore_count = 0,
        .p_wait_semaphores = undefined,
        .p_wait_dst_stage_mask = undefined,
        .command_buffer_count = 1,
        .p_command_buffers = @ptrCast(&command_buffer),
        .signal_semaphore_count = 0,
        .p_signal_semaphores = undefined,
    };

    try vkd.queueSubmit(graphics_queue, @ptrCast(&submit_info), .null_handle);
    try vkd.queueWaitIdle(graphics_queue); // Quick hack to ensure drawing is done before presenting

    // Present to Screen
    const present_queue: vk.Queue = vkd.getDeviceQueue(device, present_family, 0);

    const present_info = vk.PresentInfoKHR{
        .wait_semaphore_count = 0,
        .p_wait_semaphores = undefined,
        .swapchain_count = 1,
        .p_swapchains = @ptrCast(&swapchain),
        .p_image_indices = @ptrCast(&image_index),
        .p_results = null,
    };

    _ = try vkd.queuePresentKHR(present_queue, &present_info);

    std.debug.print("Frame Rendered!\n", .{});
    try init.io.sleep(.fromSeconds(3), .awake);
}
