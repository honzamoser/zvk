const std = @import("std");
const vk = @import("vulkan");
const Window = @import("../platform/window.zig").Window;

extern "kernel32" fn LoadLibraryA(lpLibFileName: [*:0]const u8) ?*anyopaque;
extern "kernel32" fn GetProcAddress(hModule: ?*anyopaque, lpProcName: [*:0]const u8) ?*anyopaque;
extern "kernel32" fn FreeLibrary(hModule: ?*anyopaque) c_int;

pub const PushConstant = extern struct {
    offset: [2]f32,
    scale: [2]f32,
};

pub const Vertex = extern struct {
    pos: [2]f32,
    color: [3]f32,

    pub fn getBindingDescription() vk.VertexInputBindingDescription {
        return vk.VertexInputBindingDescription{
            .binding = 0,
            .stride = @sizeOf(Vertex),
            .input_rate = .vertex,
        };
    }

    pub fn getAttributeDescriptions() [2]vk.VertexInputAttributeDescription {
        return [_]vk.VertexInputAttributeDescription{
            vk.VertexInputAttributeDescription{
                .location = 0,
                .binding = 0,
                .format = .r32g32_sfloat, // vec2
                .offset = @offsetOf(Vertex, "pos"), // Offset of pos in Vertex
            },
            vk.VertexInputAttributeDescription{
                .location = 1,
                .binding = 0,
                .format = .r32g32b32_sfloat, // vec3
                .offset = @offsetOf(Vertex, "color"), // Offset of color in Vertex
            },
        };
    }
};

pub const MAX_FRAMES_IN_FLIGHT = 3;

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
    pipeline_layout: vk.PipelineLayout,
    graphics_pipeline: vk.Pipeline,

    // 4. Commands
    command_pool: vk.CommandPool,
    command_buffers: [MAX_FRAMES_IN_FLIGHT]vk.CommandBuffer,

    vertex_buffer: vk.Buffer,
    vertex_memory: vk.DeviceMemory,

    index_buffer: vk.Buffer,
    index_memory: vk.DeviceMemory,

    graphics_family: u32,
    present_family: u32,

    extent: vk.Extent2D,

    vertex_shader: vk.ShaderModule,
    fragment_shader: vk.ShaderModule,

    image_available_semaphores: [MAX_FRAMES_IN_FLIGHT]vk.Semaphore,
    render_finished_semaphores: [MAX_FRAMES_IN_FLIGHT]vk.Semaphore,
    in_flight_fences: [MAX_FRAMES_IN_FLIGHT]vk.Fence,

    current_frame: usize,

    io: std.Io,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, window: *Window) !Renderer {
        const vertices = [_]Vertex{
            .{ .pos = .{ -0.5, -0.5 }, .color = .{ 1.0, 0.0, 0.0 } }, // 0: Top Left (Red)
            .{ .pos = .{ 0.5, -0.5 }, .color = .{ 0.0, 0.0, 1.0 } }, // 1: Top Right (Blue)
            .{ .pos = .{ 0.5, 0.5 }, .color = .{ 0.0, 1.0, 0.0 } }, // 2: Bottom Right (Green)
            .{ .pos = .{ -0.5, 0.5 }, .color = .{ 1.0, 1.0, 0.0 } }, // 3: Bottom Left (Yellow)
        };

        const indices = [_]u16{ 0, 2, 1, 0, 3, 2 };

        var self: Renderer = undefined;
        self.current_frame = 0;
        self.allocator = allocator;
        self.io = io;

        try self._load_base(); // Populates self.vkb
        try self._load_instance(); // Populates self.vki

        try self._create_surface(window); // Populates self.surface

        self.graphics_family, self.present_family = try self._select_device();
        try self._create_device(self.graphics_family, self.present_family);

        try self._create_swapchain(self.graphics_family, self.present_family);

        self.vertex_shader = try self._create_shader_module("src/shaders/vert.spv");
        self.fragment_shader = try self._create_shader_module("src/shaders/frag.spv");

        try self._create_graphics_pipeline(self.vertex_shader, self.fragment_shader);

        try self._upload_quad(&vertices, &indices);
        try self._init_signals();

        // Move ALL your Vulkan initialization code here.
        // 1. Load library and get pfnGetInstanceProcAddr
        // 2. Create Instance
        // 3. self.surface = try window.createSurface(self.vki, self.instance);
        // 4. Select GPU and Queues
        // 5. Create Logical Device
        // 6. Create Swapchain, ImageViews, RenderPass, and Framebuffers

        return self;
    }

    fn _init_signals(self: *Renderer) !void {
        const semaphore_info = vk.SemaphoreCreateInfo{ .flags = .{} };
        const fence_info = vk.FenceCreateInfo{
            .flags = .{ .signaled_bit = true }, // Start signaled!
        };

        for (0..MAX_FRAMES_IN_FLIGHT) |i| {
            self.image_available_semaphores[i] = try self.vkd.createSemaphore(self.device, &semaphore_info, null);
            self.render_finished_semaphores[i] = try self.vkd.createSemaphore(self.device, &semaphore_info, null);
            self.in_flight_fences[i] = try self.vkd.createFence(self.device, &fence_info, null);
        }
    }

    fn _upload_quad(self: *Renderer, vertices: []const Vertex, indices: []const u16) !void {
        try self._upload_vertices(vertices);
        try self._upload_indices(indices);
    }

    fn _upload_indices(self: *Renderer, indices: []const u16) !void {
        const buffer_size = indices.len * @sizeOf(u16);
        const buffer_info = vk.BufferCreateInfo{ .flags = .{}, .size = buffer_size, .usage = .{ .index_buffer_bit = true }, .sharing_mode = .exclusive, .queue_family_index_count = 0, .p_queue_family_indices = null };

        self.index_buffer = try self.vkd.createBuffer(self.device, &buffer_info, null);

        const mem_reqs: vk.MemoryRequirements = self.vkd.getBufferMemoryRequirements(self.device, self.index_buffer);

        const alloc_info = vk.MemoryAllocateInfo{ .allocation_size = mem_reqs.size, .memory_type_index = try self._find_memory_type(mem_reqs.memory_type_bits, .{ .host_visible_bit = true, .host_coherent_bit = true }) };
        self.index_memory = try self.vkd.allocateMemory(self.device, &alloc_info, null);

        try self.vkd.bindBufferMemory(self.device, self.index_buffer, self.index_memory, 0);

        const data: ?*anyopaque = try self.vkd.mapMemory(self.device, self.index_memory, 0, buffer_size, .{});

        const mapped_indices = @as([*]u16, @ptrCast(@alignCast(data)))[0..indices.len];
        @memcpy(mapped_indices, indices);

        self.vkd.unmapMemory(self.device, self.index_memory);
    }

    fn _upload_vertices(self: *Renderer, vertices: []const Vertex) !void {
        const buffer_size = @sizeOf(Vertex) * vertices.len;
        const buffer_info = vk.BufferCreateInfo{ .flags = .{}, .size = buffer_size, .usage = .{ .vertex_buffer_bit = true }, .sharing_mode = .exclusive, .queue_family_index_count = 0, .p_queue_family_indices = null };

        self.vertex_buffer = try self.vkd.createBuffer(self.device, &buffer_info, null);

        const mem_reqs: vk.MemoryRequirements = self.vkd.getBufferMemoryRequirements(self.device, self.vertex_buffer);

        const alloc_info = vk.MemoryAllocateInfo{ .allocation_size = mem_reqs.size, .memory_type_index = try self._find_memory_type(mem_reqs.memory_type_bits, .{ .host_visible_bit = true, .host_coherent_bit = true }) };
        self.vertex_memory = try self.vkd.allocateMemory(self.device, &alloc_info, null);

        try self.vkd.bindBufferMemory(self.device, self.vertex_buffer, self.vertex_memory, 0);

        const data: ?*anyopaque = try self.vkd.mapMemory(self.device, self.vertex_memory, 0, buffer_size, .{});

        const mapped_vertices = @as([*]Vertex, @ptrCast(@alignCast(data)))[0..vertices.len];
        @memcpy(mapped_vertices, vertices);

        self.vkd.unmapMemory(self.device, self.vertex_memory);
    }

    fn _find_memory_type(self: *Renderer, type_filter: u32, properties: vk.MemoryPropertyFlags) !u32 {
        var mem_properties: vk.PhysicalDeviceMemoryProperties = undefined;
        // Notice we must use the Instance wrapper (vki) to query physical device properties
        (self.vki.dispatch.vkGetPhysicalDeviceMemoryProperties).?(self.physical_device, &mem_properties);

        const req_bits = @as(u32, @bitCast(properties));

        for (mem_properties.memory_types[0..mem_properties.memory_type_count], 0..) |mem_type, i| {
            const available_bits = @as(u32, @bitCast(mem_type.property_flags));
            const is_type_supported = (type_filter & (@as(u32, 1) << @intCast(i))) != 0;
            const has_required_properties = (available_bits & req_bits) == req_bits;

            if (is_type_supported and has_required_properties) {
                return @intCast(i);
            }
        }
        return error.NoSuitableMemoryType;
    }

    fn _create_graphics_pipeline(self: *Renderer, vert_shader: vk.ShaderModule, frag_shader: vk.ShaderModule) !void {
        const shader_stages = [_]vk.PipelineShaderStageCreateInfo{
            .{
                .flags = .{},
                .stage = .{ .vertex_bit = true },
                .module = vert_shader,
                .p_name = "main",
                .p_specialization_info = null,
            },
            .{
                .flags = .{},
                .stage = .{ .fragment_bit = true },
                .module = frag_shader,
                .p_name = "main",
                .p_specialization_info = null,
            },
        };

        const binding_descs = [_]vk.VertexInputBindingDescription{Vertex.getBindingDescription()};
        const attr_descs = Vertex.getAttributeDescriptions();

        const vertex_input_info = vk.PipelineVertexInputStateCreateInfo{
            .flags = .{},
            .vertex_binding_description_count = 1,
            .p_vertex_binding_descriptions = &binding_descs,
            .vertex_attribute_description_count = attr_descs.len,
            .p_vertex_attribute_descriptions = &attr_descs,
        };

        // 3. Input Assembly (Triangles)
        const input_assembly = vk.PipelineInputAssemblyStateCreateInfo{
            .flags = .{},
            .topology = .triangle_list,
            .primitive_restart_enable = vk.Bool32.false,
        };

        // 4. Dynamic Viewport/Scissor (Lets us resize the window without rebuilding the pipeline)
        const dynamic_states = [_]vk.DynamicState{ .viewport, .scissor };
        const dynamic_state_info = vk.PipelineDynamicStateCreateInfo{
            .flags = .{},
            .dynamic_state_count = dynamic_states.len,
            .p_dynamic_states = @ptrCast(&dynamic_states),
        };

        const viewport_state = vk.PipelineViewportStateCreateInfo{
            .flags = .{},
            .viewport_count = 1,
            .p_viewports = null, // Set dynamically during rendering
            .scissor_count = 1,
            .p_scissors = null, // Set dynamically during rendering
        };

        // 5. Rasterizer (2D specifics: no culling)
        const rasterizer = vk.PipelineRasterizationStateCreateInfo{
            .flags = .{},
            .depth_clamp_enable = vk.Bool32.false,
            .rasterizer_discard_enable = vk.Bool32.false,
            .polygon_mode = .fill,
            .line_width = 1.0,
            .cull_mode = .{}, // Draw both sides of the 2D plane
            .front_face = .clockwise,
            .depth_bias_enable = vk.Bool32.false,
            .depth_bias_constant_factor = 0.0,
            .depth_bias_clamp = 0.0,
            .depth_bias_slope_factor = 0.0,
        };

        // 6. Multisampling (Disabled)
        const multisampling = vk.PipelineMultisampleStateCreateInfo{
            .flags = .{},
            .sample_shading_enable = vk.Bool32.false,
            .rasterization_samples = .{ .@"1_bit" = true },
            .min_sample_shading = 1.0,
            .p_sample_mask = null,
            .alpha_to_coverage_enable = vk.Bool32.false,
            .alpha_to_one_enable = vk.Bool32.false,
        };

        // 7. Color Blending (Critical for 2D PNG transparency)
        const color_blend_attachment = vk.PipelineColorBlendAttachmentState{
            .blend_enable = vk.Bool32.true, // Enable Blending!
            .src_color_blend_factor = .src_alpha,
            .dst_color_blend_factor = .one_minus_src_alpha,
            .color_blend_op = .add,
            .src_alpha_blend_factor = .one,
            .dst_alpha_blend_factor = .zero,
            .alpha_blend_op = .add,
            .color_write_mask = .{ .r_bit = true, .g_bit = true, .b_bit = true, .a_bit = true },
        };

        const color_blending = vk.PipelineColorBlendStateCreateInfo{
            .flags = .{},
            .logic_op_enable = vk.Bool32.false,
            .logic_op = .copy,
            .attachment_count = 1,
            .p_attachments = @ptrCast(&color_blend_attachment),
            .blend_constants = [_]f32{ 0.0, 0.0, 0.0, 0.0 },
        };

        const push_constant_ranges = [_]vk.PushConstantRange{.{
            .stage_flags = .{ .vertex_bit = true }, // We only use it in the vertex shader
            .offset = 0,
            .size = @sizeOf(PushConstant),
        }};

        // 8. Pipeline Layout (Empty for now)
        const pipeline_layout_info = vk.PipelineLayoutCreateInfo{
            .flags = .{},
            .set_layout_count = 0,
            .p_set_layouts = undefined,
            .push_constant_range_count = push_constant_ranges.len,
            .p_push_constant_ranges = &push_constant_ranges,
        };

        self.pipeline_layout = try self.vkd.createPipelineLayout(self.device, &pipeline_layout_info, null);

        // 9. Bring it all together into the Graphics Pipeline
        const pipeline_info = vk.GraphicsPipelineCreateInfo{
            .flags = .{},
            .stage_count = shader_stages.len,
            .p_stages = @ptrCast(&shader_stages),
            .p_vertex_input_state = &vertex_input_info,
            .p_input_assembly_state = &input_assembly,
            .p_tessellation_state = null,
            .p_viewport_state = &viewport_state,
            .p_rasterization_state = &rasterizer,
            .p_multisample_state = &multisampling,
            .p_depth_stencil_state = null, // No depth testing in 2D!
            .p_color_blend_state = &color_blending,
            .p_dynamic_state = &dynamic_state_info,
            .layout = self.pipeline_layout,
            .render_pass = self.render_pass,
            .subpass = 0,
            .base_pipeline_handle = .null_handle,
            .base_pipeline_index = -1,
        };

        const pipeline_infos = [_]vk.GraphicsPipelineCreateInfo{pipeline_info};
        var pipelines: [1]vk.Pipeline = undefined;

        // Vulkan creates pipelines in batches, so it expects an array. We pass 1.
        _ = try self.vkd.createGraphicsPipelines(self.device, .null_handle, &pipeline_infos, null, &pipelines);
        self.graphics_pipeline = pipelines[0];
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

        self.extent = capabilities.current_extent;
        const image_count = @min(capabilities.max_image_count, capabilities.min_image_count + 1);

        const queue_indices = [_]u32{ graphics_family, present_family };
        const sharing_mode: vk.SharingMode = if (graphics_family != present_family) .concurrent else .exclusive;

        const swapchain_create_info = vk.SwapchainCreateInfoKHR{
            .flags = .{},
            .surface = self.surface,
            .min_image_count = image_count,
            .image_format = surface_format.format,
            .image_color_space = surface_format.color_space,
            .image_extent = self.extent,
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

        self.swapchain = try self.vkd.createSwapchainKHR(self.device, &swapchain_create_info, null);

        std.debug.print("Swapchain created successfully! Extent: {}x{}\n", .{ self.extent.width, self.extent.height });

        // 9. Get Swapchain Images
        var swapchain_image_count: u32 = 0;

        _ = try self.vkd.getSwapchainImagesKHR(self.device, self.swapchain, &swapchain_image_count, null);

        std.log.debug("Allocating {d} images", .{swapchain_image_count});

        const swapchain_images = try self.allocator.alloc(vk.Image, swapchain_image_count);

        _ = try self.vkd.getSwapchainImagesKHR(self.device, self.swapchain, &swapchain_image_count, swapchain_images.ptr);

        // 10. Create Image Views
        self.image_views = try self.allocator.alloc(vk.ImageView, swapchain_image_count);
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

            self.image_views[i] = try self.vkd.createImageView(self.device, &img_create_info, null);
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

        const subpass_dependency = vk.SubpassDependency{ .src_subpass = vk.SUBPASS_EXTERNAL, .dst_subpass = 0, .src_stage_mask = .{ .color_attachment_output_bit = true }, .dst_stage_mask = .{ .color_attachment_output_bit = true }, .src_access_mask = .{}, .dst_access_mask = .{ .color_attachment_write_bit = true }, .dependency_flags = .{} };

        const render_pass_info = vk.RenderPassCreateInfo{
            .flags = .{},
            .attachment_count = 1,
            .p_attachments = @ptrCast(&color_attachment),
            .subpass_count = 1,
            .p_subpasses = @ptrCast(&subpass),
            .dependency_count = 1,
            .p_dependencies = @ptrCast(&subpass_dependency),
        };

        self.render_pass = try self.vkd.createRenderPass(self.device, &render_pass_info, null);

        // 12. Create Framebuffers
        self.framebuffers = try self.allocator.alloc(vk.Framebuffer, swapchain_image_count);

        for (self.image_views, 0..) |view, i| {
            const attachments = [_]vk.ImageView{view};

            const framebuffer_info = vk.FramebufferCreateInfo{
                .flags = .{},
                .render_pass = self.render_pass,
                .attachment_count = 1,
                .p_attachments = &attachments,
                .width = self.extent.width,
                .height = self.extent.height,
                .layers = 1,
            };

            self.framebuffers[i] = try self.vkd.createFramebuffer(self.device, &framebuffer_info, null);
        }

        // 13. Command Pool & Buffer
        const pool_info = vk.CommandPoolCreateInfo{
            .flags = .{ .reset_command_buffer_bit = true },
            .queue_family_index = graphics_family, // We found this in step 6
        };

        self.command_pool = try self.vkd.createCommandPool(self.device, &pool_info, null);

        const alloc_info = vk.CommandBufferAllocateInfo{
            .command_pool = self.command_pool,
            .level = .primary,
            .command_buffer_count = MAX_FRAMES_IN_FLIGHT,
        };

        var command_buffers: [MAX_FRAMES_IN_FLIGHT]vk.CommandBuffer = undefined;
        try self.vkd.allocateCommandBuffers(self.device, &alloc_info, &command_buffers);
        self.command_buffers = command_buffers;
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
            .pp_enabled_layer_names = null,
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

        const layers = [_][*:0]const u8{"VK_LAYER_KHRONOS_validation"};

        const extensions = [_][*:0]const u8{
            "VK_KHR_surface",
            "VK_KHR_win32_surface",
        };

        const create_info = vk.InstanceCreateInfo{
            .flags = .{},
            .p_application_info = &app_info,
            .enabled_layer_count = layers.len,
            .pp_enabled_layer_names = @ptrCast(&layers),
            .enabled_extension_count = @intCast(extensions.len),
            .pp_enabled_extension_names = @ptrCast(&extensions),
        };

        self.instance = try self.vkb.createInstance(&create_info, null);
        self.vki = vk.InstanceWrapper.load(self.instance, self.proc_addr);
    }

    fn _create_shader_module(self: *Renderer, path: []const u8) !vk.ShaderModule {
        // Read the file into a buffer
        const cwd: std.Io.Dir = std.Io.Dir.cwd();
        const cwd_path = try cwd.realPathFileAlloc(self.io, ".", self.allocator);
        const shader_path = try std.fs.path.join(self.allocator, &[_][]const u8{ cwd_path, path });

        std.log.debug("{s}", .{shader_path});

        const file_handle = try cwd.openFile(self.io, path, .{});
        var reader = file_handle.reader(self.io, &.{});
        const file_size = try reader.getSize();

        std.debug.print("Loaded shader with size of {d} \n", .{file_size});

        const buffer = try self.allocator.alignedAlloc(u8, .@"4", file_size);

        defer self.allocator.free(buffer);
        _ = try reader.interface.readSliceAll(buffer);

        // Vulkan requires the SPIR-V bytecode to be strictly aligned to 4 bytes (u32)
        // We use std.mem.bytesAsSlice to safely cast our u8 array into a u32 array
        const code_u32 = std.mem.bytesAsSlice(u32, @as([]align(4) u8, @alignCast(buffer)));

        const create_info = vk.ShaderModuleCreateInfo{
            .flags = .{},
            .code_size = buffer.len,
            .p_code = code_u32.ptr,
        };

        return try self.vkd.createShaderModule(self.device, &create_info, null);
    }

    pub fn deinit(self: *Renderer) !void {
        _ = try self.vkd.deviceWaitIdle(self.device);

        _ = FreeLibrary(self.vk_lib);

        // Deinit semaphores and fences
        for (0..MAX_FRAMES_IN_FLIGHT) |i| {
            self.vkd.destroySemaphore(self.device, self.image_available_semaphores[i], null);
            self.vkd.destroySemaphore(self.device, self.render_finished_semaphores[i], null);
            self.vkd.destroyFence(self.device, self.in_flight_fences[i], null);
            self.vkd.destroyFramebuffer(self.device, self.framebuffers[i], null);
            self.vkd.destroyImageView(self.device, self.image_views[i], null);
        }

        // Deinit vertex and index buffer
        self.vkd.destroyBuffer(self.device, self.vertex_buffer, null);
        self.vkd.destroyBuffer(self.device, self.index_buffer, null);

        self.vkd.freeMemory(self.device, self.vertex_memory, null);
        self.vkd.freeMemory(self.device, self.index_memory, null);

        // Deinit graphics pipeline
        self.vkd.destroyPipelineLayout(self.device, self.pipeline_layout, null);
        self.vkd.destroyPipeline(self.device, self.graphics_pipeline, null);
        self.vkd.destroyRenderPass(self.device, self.render_pass, null);

        // Deinit shader modules
        self.vkd.destroyShaderModule(self.device, self.vertex_shader, null);
        self.vkd.destroyShaderModule(self.device, self.fragment_shader, null);

        self.vkd.destroyCommandPool(self.device, self.command_pool, null);

        self.vkd.destroySwapchainKHR(self.device, self.swapchain, null);
        self.vki.destroySurfaceKHR(self.instance, self.surface, null);
        self.vkd.destroyDevice(self.device, null);
        self.vki.destroyInstance(self.instance, null);
    }

    fn _get_frame_synchronization(self: *Renderer, frame: usize) !std.meta.Tuple(&.{ vk.Semaphore, vk.Semaphore, vk.Fence }) {
        const image_available_semaphore = self.image_available_semaphores[frame];
        const render_finished_semaphore = self.render_finished_semaphores[frame];
        const in_flight_fence = self.in_flight_fences[frame];

        return .{ image_available_semaphore, render_finished_semaphore, in_flight_fence };
    }

    pub fn beginFrame(self: *Renderer) !u32 {
        // Acquire the next image index from the swapchain (timeout is max u64)

        const image_sem, const render_sem, const in_flight_fence = try self._get_frame_synchronization(self.current_frame);

        const fences = [_]vk.Fence{in_flight_fence};
        _ = try self.vkd.waitForFences(self.device, &fences, vk.Bool32.true, std.math.maxInt(u64));
        try self.vkd.resetFences(self.device, &fences);

        const image_index = (try self.vkd.acquireNextImageKHR(self.device, self.swapchain, std.math.maxInt(u64), image_sem, .null_handle)).image_index;

        // Record Commands

        const command_buffer = self.command_buffers[self.current_frame];
        try self.vkd.resetCommandBuffer(command_buffer, .{});

        const begin_info = vk.CommandBufferBeginInfo{
            .flags = .{},
            .p_inheritance_info = null,
        };
        try self.vkd.beginCommandBuffer(command_buffer, &begin_info);

        const clear_colors = [_]vk.ClearValue{.{ .color = .{ .float_32 = [_]f32{ 0.0, 0.0, 1.0, 1.0 } } }};

        const render_pass_begin_info = vk.RenderPassBeginInfo{
            .render_pass = self.render_pass,
            .framebuffer = self.framebuffers[image_index], // Use the target we just acquired
            .render_area = .{
                .offset = .{ .x = 0, .y = 0 },
                .extent = self.extent,
            },
            .clear_value_count = 1,
            .p_clear_values = &clear_colors,
        };

        self.vkd.cmdBeginRenderPass(command_buffer, &render_pass_begin_info, .@"inline");
        self.vkd.cmdBindPipeline(command_buffer, .graphics, self.graphics_pipeline);

        // std.debug.print("Drawing to Extent: {}x{}\n", .{ self.extent.width, self.extent.height });

        const viewport = vk.Viewport{
            .x = 0.0,
            .y = 0.0,
            .width = @floatFromInt(self.extent.width),
            .height = @floatFromInt(self.extent.height),
            .min_depth = 0.0,
            .max_depth = 1.0,
        };
        const scissor = vk.Rect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = self.extent,
        };

        self.vkd.cmdSetViewport(command_buffer, 0, &[_]vk.Viewport{viewport});
        self.vkd.cmdSetScissor(command_buffer, 0, &[_]vk.Rect2D{scissor});

        const buffers = [_]vk.Buffer{self.vertex_buffer};
        const offsets = [_]vk.DeviceSize{0};
        self.vkd.cmdBindVertexBuffers(command_buffer, 0, &buffers, &offsets);
        self.vkd.cmdBindIndexBuffer(command_buffer, self.index_buffer, 0, .uint16);

        const cfaf: f32 = @floatFromInt(self.current_frame);

        const push_constant = PushConstant{
            .offset = .{ 0.25 * cfaf, -0.25 * cfaf }, // Move it right and up
            .scale = .{ 0.5, 0.5 }, // Shrink it to 50% size
        };

        // Push it directly to the GPU command buffer!
        self.vkd.cmdPushConstants(
            command_buffer,
            self.pipeline_layout,
            .{ .vertex_bit = true },
            0,
            @sizeOf(PushConstant),
            @ptrCast(&push_constant),
        );

        self.vkd.cmdDrawIndexed(command_buffer, 6, 1, 0, 0, 0);

        self.vkd.cmdEndRenderPass(command_buffer);
        try self.vkd.endCommandBuffer(command_buffer);

        // Submit to Graphics Queue
        const graphics_queue: vk.Queue = self.vkd.getDeviceQueue(self.device, self.graphics_family, 0);

        const wait_semaphores = [_]vk.Semaphore{image_sem};
        const wait_stages = [_]vk.PipelineStageFlags{.{ .color_attachment_output_bit = true }};
        const signal_semaphores = [_]vk.Semaphore{render_sem};
        const cmd_buffers = [_]vk.CommandBuffer{command_buffer};

        // Wrap the submit info in an array
        const submit_infos = [_]vk.SubmitInfo{.{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = &wait_semaphores,
            .p_wait_dst_stage_mask = &wait_stages,
            .command_buffer_count = 1,
            .p_command_buffers = &cmd_buffers, // Safe pointer to array
            .signal_semaphore_count = 1,
            .p_signal_semaphores = &signal_semaphores,
        }};

        try self.vkd.queueSubmit(graphics_queue, &submit_infos, in_flight_fence);
        // try self.vkd.queueWaitIdle(graphics_queue); // Quick hack to ensure drawing is done before presenting

        // Present to Screen
        const present_queue: vk.Queue = self.vkd.getDeviceQueue(self.device, self.present_family, 0);

        const present_info = vk.PresentInfoKHR{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = &signal_semaphores,
            .swapchain_count = 1,
            .p_swapchains = @ptrCast(&self.swapchain),
            .p_image_indices = @ptrCast(&image_index),
            .p_results = null,
        };

        _ = try self.vkd.queuePresentKHR(present_queue, &present_info);

        self.current_frame = (self.current_frame + 1) % MAX_FRAMES_IN_FLIGHT;

        // std.debug.print("Frame Rendered!\n", .{});
        return image_index;
    }

    pub fn endFrame(self: *Renderer, image_index: u32) !void {
        _ = self;
        _ = image_index;
        // 1. End render pass and command buffer
        // 2. Submit to graphics queue (with Semaphores/Fences for sync)
        // 3. Present to screen
    }
};
