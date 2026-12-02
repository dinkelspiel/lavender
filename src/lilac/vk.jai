// lilac Vulkan backend: one pipeline, instanced SDF quads, one swapchain per Wayland surface.

Instance :: struct {       // must match shaders/ui.vert inputs (7 × vec4 = 112 bytes)
    rect:   [4] float;
    color:  [4] float;     // premultiplied
    border: [4] float;     // premultiplied
    radius: [4] float;     // tl, tr, br, bl
    uv:     [4] float;
    clip:   [4] float;
    params: [4] float;     // kind (0 rect, 1 glyph, 2 shadow, 3 image), border width, blur, image slot
}

// RGBA (premultiplied) texture usable by the UI (window thumbnails, app icons, blurred backdrops).
Image :: struct {
    slot:   int;          // index into vk.images (descriptor set), 0 = none
    w, h:   s32;
    image:  VkImage;
    mem:    VkDeviceMemory;
    view:   VkImageView;
    set:    VkDescriptorSet;
}

Push_Constants :: struct {
    viewport: [2] float;
    scale:    float;
    opacity:  float;
    origin:   [2] float;
    zoom:     float;
    _pad:     float;
}

Vk :: struct {
    instance:      VkInstance;
    gpu:           VkPhysicalDevice;
    device:        VkDevice;
    queue:         VkQueue;
    queue_family:  u32;
    mem_props:     VkPhysicalDeviceMemoryProperties;
    cmd_pool:      VkCommandPool;
    render_pass:   VkRenderPass;
    format:        VkFormat = .B8G8R8A8_UNORM;
    set_layout:    VkDescriptorSetLayout;
    pipe_layout:   VkPipelineLayout;
    pipeline:      VkPipeline;
    desc_pool:     VkDescriptorPool;
    sampler:       VkSampler;
    atlas_image:   VkImage;
    atlas_mem:     VkDeviceMemory;
    atlas_view:    VkImageView;
    atlas_staging: VkBuffer;
    atlas_staging_mem: VkDeviceMemory;
    atlas_staging_ptr: *u8;
    atlas_ready:   bool;      // image layout initialized
    device_name:   string;
    images:        [..] *Image;   // slot → image (slot 0 = white 1×1, used by plain quads and glyphs)
    free_slots:    [..] int;
    ok:            bool;
}

vk: Vk;

Target :: struct {
    surface:     VkSurfaceKHR;
    swapchain:   VkSwapchainKHR;
    images:      [..] VkImage;
    views:       [..] VkImageView;
    framebuffers:[..] VkFramebuffer;
    acquire_sem: [..] VkSemaphore;     // one per image (indexed by frame counter)
    render_sem:  [..] VkSemaphore;     // one per image
    cmd:         VkCommandBuffer;
    fence:       VkFence;
    width, height: u32;              // physical px
    frame:       u32;
    inst_buf:    VkBuffer;
    inst_mem:    VkDeviceMemory;
    inst_ptr:    *u8;
    inst_cap:    s64;
    composite:   VkCompositeAlphaFlagBitsKHR;
    present_mode: VkPresentModeKHR;
}

VK_CHECK :: (r: VkResult, what: string, loc := #caller_location) -> bool {
    if r != .SUCCESS {
        log_err("vulkan: % failed: % (%:%)", what, r, loc.fully_pathed_filename, loc.line_number);
        return false;
    }
    return true;
}

vk_timing: [3] float64;   // instance, device, pipeline (ms) — startup tracing

vk_init :: (wl_display: *void) -> bool {
    // Startup speed: implicit layers (overlays, device-select, capture tools) add tens of ms to vkCreateInstance and
    // we pick the device ourselves. LILAC_VK_LAYERS=1 keeps them (debugging).
    if !env("LILAC_VK_LAYERS") setenv("VK_LOADER_LAYERS_DISABLE", "~implicit~", 0);
    ts := now_ms();
    app := VkApplicationInfo.{pApplicationName = "lavender-shell", apiVersion = VK_API_VERSION_1_1};
    exts := (*u8).["VK_KHR_surface".data, "VK_KHR_wayland_surface".data];
    ici := VkInstanceCreateInfo.{pApplicationInfo = *app, enabledExtensionCount = exts.count, ppEnabledExtensionNames = exts.data};
    if !VK_CHECK(vkCreateInstance(*ici, null, *vk.instance), "vkCreateInstance") return false;
    vk_timing[0] = now_ms() - ts; ts = now_ms();

    count: u32;
    vkEnumeratePhysicalDevices(vk.instance, *count, null);
    if count == 0 { log_err("vulkan: no physical devices"); return false; }
    gpus := NewArray(count, VkPhysicalDevice,, temp);
    vkEnumeratePhysicalDevices(vk.instance, *count, gpus.data);

    // Prefer a GPU that can present to Wayland; prefer discrete/integrated over CPU (lavapipe) unless forced.
    force_cpu := env("LILAC_CPU") == "1";
    best_score := -1;
    for g: gpus {
        props: VkPhysicalDeviceProperties;
        vkGetPhysicalDeviceProperties(g, *props);
        qcount: u32;
        vkGetPhysicalDeviceQueueFamilyProperties(g, *qcount, null);
        qprops := NewArray(qcount, VkQueueFamilyProperties,, temp);
        vkGetPhysicalDeviceQueueFamilyProperties(g, *qcount, qprops.data);
        for q, qi: qprops {
            if !(q.queueFlags & .GRAPHICS_BIT) continue;
            if !vkGetPhysicalDeviceWaylandPresentationSupportKHR(g, xx qi, wl_display) continue;
            score := 1;
            if props.deviceType == .INTEGRATED_GPU score = 3;
            if props.deviceType == .DISCRETE_GPU   score = 4;
            if props.deviceType == .CPU            score = ifx force_cpu then 10 else 0;
            if score > best_score { best_score = score; vk.gpu = g; vk.queue_family = xx qi; }
            break;
        }
    }
    if best_score < 0 { log_err("vulkan: no device can present to wayland"); return false; }
    {
        props: VkPhysicalDeviceProperties;
        vkGetPhysicalDeviceProperties(vk.gpu, *props);
        vk.device_name = copy_string(to_string(props.deviceName.data));
        log_info("vulkan device: %", vk.device_name);
    }
    vkGetPhysicalDeviceMemoryProperties(vk.gpu, *vk.mem_props);

    prio: float = 1;
    qci := VkDeviceQueueCreateInfo.{queueFamilyIndex = vk.queue_family, queueCount = 1, pQueuePriorities = *prio};
    dexts := (*u8).["VK_KHR_swapchain".data];
    dci := VkDeviceCreateInfo.{queueCreateInfoCount = 1, pQueueCreateInfos = *qci, enabledExtensionCount = dexts.count, ppEnabledExtensionNames = dexts.data};
    if !VK_CHECK(vkCreateDevice(vk.gpu, *dci, null, *vk.device), "vkCreateDevice") return false;
    vkGetDeviceQueue(vk.device, vk.queue_family, 0, *vk.queue);

    cpi := VkCommandPoolCreateInfo.{flags = .RESET_COMMAND_BUFFER_BIT, queueFamilyIndex = vk.queue_family};
    if !VK_CHECK(vkCreateCommandPool(vk.device, *cpi, null, *vk.cmd_pool), "vkCreateCommandPool") return false;

    if !create_render_pass() return false;
    if !create_atlas() return false;
    vk_timing[1] = now_ms() - ts; ts = now_ms();
    if !create_pipeline() return false;
    vk_timing[2] = now_ms() - ts;
    white := u8.[255, 255, 255, 255];
    img := image_create(1, 1, white.data);   // slot 0
    if !img return false;
    vk.ok = true;
    return true;
}

vk_device_name :: () -> string { return vk.device_name; }

image_create :: (w: s32, h: s32, rgba: *u8) -> *Image {
    img := New(Image);
    img.w, img.h = w, h;
    ici := VkImageCreateInfo.{
        imageType = ._2D, format = .R8G8B8A8_UNORM, extent = .{xx w, xx h, 1}, mipLevels = 1, arrayLayers = 1,
        samples = ._1_BIT, tiling = .OPTIMAL, usage = .SAMPLED_BIT | .TRANSFER_DST_BIT, sharingMode = .EXCLUSIVE, initialLayout = .UNDEFINED,
    };
    if !VK_CHECK(vkCreateImage(vk.device, *ici, null, *img.image), "image") { free(img); return null; }
    req: VkMemoryRequirements;
    vkGetImageMemoryRequirements(vk.device, img.image, *req);
    mai := VkMemoryAllocateInfo.{allocationSize = req.size, memoryTypeIndex = find_memory_type(req.memoryTypeBits, .DEVICE_LOCAL_BIT)};
    if mai.memoryTypeIndex == 0xffff_ffff mai.memoryTypeIndex = find_memory_type(req.memoryTypeBits, 0);
    vkAllocateMemory(vk.device, *mai, null, *img.mem);
    vkBindImageMemory(vk.device, img.image, img.mem, 0);
    vci := VkImageViewCreateInfo.{image = img.image, viewType = ._2D, format = .R8G8B8A8_UNORM,
        subresourceRange = .{aspectMask = .COLOR_BIT, levelCount = 1, layerCount = 1}};
    vkCreateImageView(vk.device, *vci, null, *img.view);

    // upload through a staging buffer with a one-shot command buffer (images are created rarely)
    size := cast(u64) (w * h * 4);
    stage, stage_mem := create_buffer(size, .TRANSFER_SRC_BIT, .HOST_VISIBLE_BIT | .HOST_COHERENT_BIT);
    ptr: *void;
    vkMapMemory(vk.device, stage_mem, 0, size, 0, *ptr);
    memcpy(ptr, rgba, xx size);
    vkUnmapMemory(vk.device, stage_mem);
    cmd: VkCommandBuffer;
    cbi := VkCommandBufferAllocateInfo.{commandPool = vk.cmd_pool, level = .PRIMARY, commandBufferCount = 1};
    vkAllocateCommandBuffers(vk.device, *cbi, *cmd);
    bi := VkCommandBufferBeginInfo.{flags = .ONE_TIME_SUBMIT_BIT};
    vkBeginCommandBuffer(cmd, *bi);
    barrier := VkImageMemoryBarrier.{
        dstAccessMask = .TRANSFER_WRITE_BIT, oldLayout = .UNDEFINED, newLayout = .TRANSFER_DST_OPTIMAL,
        srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        image = img.image, subresourceRange = .{aspectMask = .COLOR_BIT, levelCount = 1, layerCount = 1},
    };
    vkCmdPipelineBarrier(cmd, .TOP_OF_PIPE_BIT, .TRANSFER_BIT, 0, 0, null, 0, null, 1, *barrier);
    region := VkBufferImageCopy.{imageSubresource = .{aspectMask = .COLOR_BIT, layerCount = 1}, imageExtent = .{xx w, xx h, 1}};
    vkCmdCopyBufferToImage(cmd, stage, img.image, .TRANSFER_DST_OPTIMAL, 1, *region);
    barrier.srcAccessMask = .TRANSFER_WRITE_BIT; barrier.dstAccessMask = .SHADER_READ_BIT;
    barrier.oldLayout = .TRANSFER_DST_OPTIMAL; barrier.newLayout = .SHADER_READ_ONLY_OPTIMAL;
    vkCmdPipelineBarrier(cmd, .TRANSFER_BIT, .FRAGMENT_SHADER_BIT, 0, 0, null, 0, null, 1, *barrier);
    vkEndCommandBuffer(cmd);
    si := VkSubmitInfo.{commandBufferCount = 1, pCommandBuffers = *cmd};
    vkQueueSubmit(vk.queue, 1, *si, null);
    vkQueueWaitIdle(vk.queue);
    vkFreeCommandBuffers(vk.device, vk.cmd_pool, 1, *cmd);
    vkDestroyBuffer(vk.device, stage, null);
    vkFreeMemory(vk.device, stage_mem, null);

    // descriptor set: binding 0 atlas, binding 1 this image
    dai := VkDescriptorSetAllocateInfo.{descriptorPool = vk.desc_pool, descriptorSetCount = 1, pSetLayouts = *vk.set_layout};
    if !VK_CHECK(vkAllocateDescriptorSets(vk.device, *dai, *img.set), "image descriptor set") return null;
    infos := VkDescriptorImageInfo.[
        .{sampler = vk.sampler, imageView = vk.atlas_view, imageLayout = .SHADER_READ_ONLY_OPTIMAL},
        .{sampler = vk.sampler, imageView = img.view, imageLayout = .SHADER_READ_ONLY_OPTIMAL},
    ];
    writes := VkWriteDescriptorSet.[
        .{dstSet = img.set, dstBinding = 0, descriptorCount = 1, descriptorType = .COMBINED_IMAGE_SAMPLER, pImageInfo = *infos[0]},
        .{dstSet = img.set, dstBinding = 1, descriptorCount = 1, descriptorType = .COMBINED_IMAGE_SAMPLER, pImageInfo = *infos[1]},
    ];
    vkUpdateDescriptorSets(vk.device, writes.count, writes.data, 0, null);

    if vk.free_slots.count { img.slot = pop(*vk.free_slots); vk.images[img.slot] = img; }
    else { img.slot = vk.images.count; array_add(*vk.images, img); }
    return img;
}

image_destroy :: (img: *Image) {
    if !img || img.slot == 0 return;
    vkDeviceWaitIdle(vk.device);   // rare (overview close); simplest correct sync
    vkFreeDescriptorSets(vk.device, vk.desc_pool, 1, *img.set);
    vkDestroyImageView(vk.device, img.view, null);
    vkDestroyImage(vk.device, img.image, null);
    vkFreeMemory(vk.device, img.mem, null);
    vk.images[img.slot] = null;
    array_add(*vk.free_slots, img.slot);
    free(img);
}

#scope_file

find_memory_type :: (bits: u32, props: VkMemoryPropertyFlags) -> u32 {
    for i: 0..vk.mem_props.memoryTypeCount-1 {
        if (bits & (1 << i)) && (vk.mem_props.memoryTypes[i].propertyFlags & props) == props return i;
    }
    return 0xffff_ffff;
}

create_buffer :: (size: u64, usage: VkBufferUsageFlags, props: VkMemoryPropertyFlags) -> VkBuffer, VkDeviceMemory {
    buf: VkBuffer;
    mem: VkDeviceMemory;
    bci := VkBufferCreateInfo.{size = size, usage = usage, sharingMode = .EXCLUSIVE};
    vkCreateBuffer(vk.device, *bci, null, *buf);
    req: VkMemoryRequirements;
    vkGetBufferMemoryRequirements(vk.device, buf, *req);
    mai := VkMemoryAllocateInfo.{allocationSize = req.size, memoryTypeIndex = find_memory_type(req.memoryTypeBits, props)};
    vkAllocateMemory(vk.device, *mai, null, *mem);
    vkBindBufferMemory(vk.device, buf, mem, 0);
    return buf, mem;
}

create_render_pass :: () -> bool {
    att := VkAttachmentDescription.{
        format = vk.format, samples = ._1_BIT,
        loadOp = .CLEAR, storeOp = .STORE,
        stencilLoadOp = .DONT_CARE, stencilStoreOp = .DONT_CARE,
        initialLayout = .UNDEFINED, finalLayout = .PRESENT_SRC_KHR,
    };
    ref := VkAttachmentReference.{attachment = 0, layout = .COLOR_ATTACHMENT_OPTIMAL};
    sub := VkSubpassDescription.{pipelineBindPoint = .GRAPHICS, colorAttachmentCount = 1, pColorAttachments = *ref};
    dep := VkSubpassDependency.{
        srcSubpass = VK_SUBPASS_EXTERNAL, dstSubpass = 0,
        srcStageMask = .COLOR_ATTACHMENT_OUTPUT_BIT, dstStageMask = .COLOR_ATTACHMENT_OUTPUT_BIT,
        dstAccessMask = .COLOR_ATTACHMENT_WRITE_BIT,
    };
    rpi := VkRenderPassCreateInfo.{attachmentCount = 1, pAttachments = *att, subpassCount = 1, pSubpasses = *sub, dependencyCount = 1, pDependencies = *dep};
    return VK_CHECK(vkCreateRenderPass(vk.device, *rpi, null, *vk.render_pass), "vkCreateRenderPass");
}

create_atlas :: () -> bool {
    ici := VkImageCreateInfo.{
        imageType = ._2D, format = .R8_UNORM, extent = .{ATLAS_SIZE, ATLAS_SIZE, 1}, mipLevels = 1, arrayLayers = 1,
        samples = ._1_BIT, tiling = .OPTIMAL, usage = .SAMPLED_BIT | .TRANSFER_DST_BIT, sharingMode = .EXCLUSIVE, initialLayout = .UNDEFINED,
    };
    if !VK_CHECK(vkCreateImage(vk.device, *ici, null, *vk.atlas_image), "atlas image") return false;
    req: VkMemoryRequirements;
    vkGetImageMemoryRequirements(vk.device, vk.atlas_image, *req);
    mai := VkMemoryAllocateInfo.{allocationSize = req.size, memoryTypeIndex = find_memory_type(req.memoryTypeBits, .DEVICE_LOCAL_BIT)};
    if mai.memoryTypeIndex == 0xffff_ffff mai.memoryTypeIndex = find_memory_type(req.memoryTypeBits, 0);
    vkAllocateMemory(vk.device, *mai, null, *vk.atlas_mem);
    vkBindImageMemory(vk.device, vk.atlas_image, vk.atlas_mem, 0);
    vci := VkImageViewCreateInfo.{image = vk.atlas_image, viewType = ._2D, format = .R8_UNORM,
        subresourceRange = .{aspectMask = .COLOR_BIT, levelCount = 1, layerCount = 1}};
    vkCreateImageView(vk.device, *vci, null, *vk.atlas_view);

    vk.atlas_staging, vk.atlas_staging_mem = create_buffer(ATLAS_SIZE * ATLAS_SIZE, .TRANSFER_SRC_BIT, .HOST_VISIBLE_BIT | .HOST_COHERENT_BIT);
    vkMapMemory(vk.device, vk.atlas_staging_mem, 0, ATLAS_SIZE * ATLAS_SIZE, 0, xx *vk.atlas_staging_ptr);

    sci := VkSamplerCreateInfo.{magFilter = .LINEAR, minFilter = .LINEAR, addressModeU = .CLAMP_TO_EDGE, addressModeV = .CLAMP_TO_EDGE, addressModeW = .CLAMP_TO_EDGE};
    vkCreateSampler(vk.device, *sci, null, *vk.sampler);
    return true;
}

create_pipeline :: () -> bool {
    bindings := VkDescriptorSetLayoutBinding.[
        .{binding = 0, descriptorType = .COMBINED_IMAGE_SAMPLER, descriptorCount = 1, stageFlags = .FRAGMENT_BIT},
        .{binding = 1, descriptorType = .COMBINED_IMAGE_SAMPLER, descriptorCount = 1, stageFlags = .FRAGMENT_BIT},
    ];
    dsl := VkDescriptorSetLayoutCreateInfo.{bindingCount = bindings.count, pBindings = bindings.data};
    vkCreateDescriptorSetLayout(vk.device, *dsl, null, *vk.set_layout);
    pcr := VkPushConstantRange.{stageFlags = .VERTEX_BIT | .FRAGMENT_BIT, offset = 0, size = size_of(Push_Constants)};
    pli := VkPipelineLayoutCreateInfo.{setLayoutCount = 1, pSetLayouts = *vk.set_layout, pushConstantRangeCount = 1, pPushConstantRanges = *pcr};
    vkCreatePipelineLayout(vk.device, *pli, null, *vk.pipe_layout);

    ps := VkDescriptorPoolSize.{type = .COMBINED_IMAGE_SAMPLER, descriptorCount = 2 * 1024};
    dpi := VkDescriptorPoolCreateInfo.{flags = .FREE_DESCRIPTOR_SET_BIT, maxSets = 1024, poolSizeCount = 1, pPoolSizes = *ps};
    vkCreateDescriptorPool(vk.device, *dpi, null, *vk.desc_pool);

    vert_code :: #run read_shader("ui.vert.spv");
    frag_code :: #run read_shader("ui.frag.spv");
    mod :: (code: string) -> VkShaderModule {
        m: VkShaderModule;
        smi := VkShaderModuleCreateInfo.{codeSize = xx code.count, pCode = cast(*u32) code.data};
        vkCreateShaderModule(vk.device, *smi, null, *m);
        return m;
    }
    vs := mod(vert_code);
    fs := mod(frag_code);
    stages := VkPipelineShaderStageCreateInfo.[
        .{stage = .VERTEX_BIT,   module = vs, pName = "main"},
        .{stage = .FRAGMENT_BIT, module = fs, pName = "main"},
    ];
    vb := VkVertexInputBindingDescription.{binding = 0, stride = size_of(Instance), inputRate = .INSTANCE};
    attrs: [7] VkVertexInputAttributeDescription;
    for i: 0..6 attrs[i] = .{location = xx i, binding = 0, format = .R32G32B32A32_SFLOAT, offset = xx (i * 16)};
    vin := VkPipelineVertexInputStateCreateInfo.{vertexBindingDescriptionCount = 1, pVertexBindingDescriptions = *vb, vertexAttributeDescriptionCount = attrs.count, pVertexAttributeDescriptions = attrs.data};
    ia := VkPipelineInputAssemblyStateCreateInfo.{topology = .TRIANGLE_LIST};
    vp := VkPipelineViewportStateCreateInfo.{viewportCount = 1, scissorCount = 1};
    rs := VkPipelineRasterizationStateCreateInfo.{polygonMode = .FILL, cullMode = .NONE, frontFace = .COUNTER_CLOCKWISE, lineWidth = 1};
    ms := VkPipelineMultisampleStateCreateInfo.{rasterizationSamples = ._1_BIT};
    blend := VkPipelineColorBlendAttachmentState.{
        blendEnable = VK_TRUE,
        srcColorBlendFactor = .ONE, dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA, colorBlendOp = .ADD,
        srcAlphaBlendFactor = .ONE, dstAlphaBlendFactor = .ONE_MINUS_SRC_ALPHA, alphaBlendOp = .ADD,
        colorWriteMask = .R_BIT | .G_BIT | .B_BIT | .A_BIT,
    };
    cb := VkPipelineColorBlendStateCreateInfo.{attachmentCount = 1, pAttachments = *blend};
    dyn := VkDynamicState.[.VIEWPORT, .SCISSOR];
    ds := VkPipelineDynamicStateCreateInfo.{dynamicStateCount = dyn.count, pDynamicStates = dyn.data};
    gpi := VkGraphicsPipelineCreateInfo.{
        stageCount = stages.count, pStages = stages.data,
        pVertexInputState = *vin, pInputAssemblyState = *ia, pViewportState = *vp, pRasterizationState = *rs,
        pMultisampleState = *ms, pColorBlendState = *cb, pDynamicState = *ds,
        layout = vk.pipe_layout, renderPass = vk.render_pass, subpass = 0,
    };
    // Persistent pipeline cache: on lavapipe (CPU Vulkan) building the pipeline is an LLVM compile — the cache makes
    // every start after the first skip it. Keyed by device; the driver validates the header itself.
    cache_path := pipeline_cache_path();
    initial: string; have: bool;
    if cache_path initial, have = read_entire_file(cache_path, log_errors = false);
    pcci := VkPipelineCacheCreateInfo.{initialDataSize = xx initial.count, pInitialData = initial.data};
    cache: VkPipelineCache;
    if vkCreatePipelineCache(vk.device, *pcci, null, *cache) != .SUCCESS {
        pcci = .{};
        vkCreatePipelineCache(vk.device, *pcci, null, *cache);
    }
    ok := VK_CHECK(vkCreateGraphicsPipelines(vk.device, cache, 1, *gpi, null, *vk.pipeline), "pipeline");
    size: u64;
    vkGetPipelineCacheData(vk.device, cache, *size, null);
    if ok && cache_path && size > 0 && cast(s64) size != initial.count {
        data := NewArray(cast(s64) size, u8,, temp);
        vkGetPipelineCacheData(vk.device, cache, *size, data.data);
        make_directory_if_it_does_not_exist(path_strip_filename(cache_path), recursive = true);
        write_entire_file(cache_path, data.data, cast(s64) size);
    }
    if have free(initial);
    vkDestroyPipelineCache(vk.device, cache, null);
    vkDestroyShaderModule(vk.device, vs, null);
    vkDestroyShaderModule(vk.device, fs, null);
    return ok;
}

pipeline_cache_path :: () -> string {
    props: VkPhysicalDeviceProperties;
    vkGetPhysicalDeviceProperties(vk.gpu, *props);
    base := env("XDG_CACHE_HOME");
    if !base && env("HOME") base = tprint("%/.cache", env("HOME"));
    if !base return "";   // no private cache dir → no cache (never a shared /tmp path)
    return tprint("%/lavender/vk-pipeline-%-%-%.bin", base, formatInt(props.vendorID, base = 16), formatInt(props.deviceID, base = 16), props.driverVersion);
}

// SPIR-V next to the binary (build/shaders), in the installed share dir (/usr/local/share/lavender/shaders, see
// scripts/install-host.sh), or in the source tree this was compiled from.
read_shader :: (name: string) -> string {
    for dir: string.[tprint("%shaders", exe_dir()), tprint("%/shaders", asset_dir()), tprint("%../../build/shaders", #filepath)] {
        path := tprint("%/%", dir, name);
        data, ok := read_entire_file(path, log_errors = false);
        if ok return data;
    }
    assert(false, "missing shader % (run ./build.sh)", name);
    return "";
}

#scope_export

// ---------------------------------------------------------------- targets

target_create :: (wl_display: *void, wl_surface: *void) -> *Target {
    t := New(Target);
    sci := VkWaylandSurfaceCreateInfoKHR.{display = wl_display, surface = wl_surface};
    if !VK_CHECK(vkCreateWaylandSurfaceKHR(vk.instance, *sci, null, *t.surface), "vkCreateWaylandSurfaceKHR") { free(t); return null; }
    supported: VkBool32;
    vkGetPhysicalDeviceSurfaceSupportKHR(vk.gpu, vk.queue_family, t.surface, *supported);
    cbi := VkCommandBufferAllocateInfo.{commandPool = vk.cmd_pool, level = .PRIMARY, commandBufferCount = 1};
    vkAllocateCommandBuffers(vk.device, *cbi, *t.cmd);
    fci := VkFenceCreateInfo.{flags = .SIGNALED_BIT};
    vkCreateFence(vk.device, *fci, null, *t.fence);

    caps: VkSurfaceCapabilitiesKHR;
    vkGetPhysicalDeviceSurfaceCapabilitiesKHR(vk.gpu, t.surface, *caps);
    t.composite = ifx caps.supportedCompositeAlpha & .PRE_MULTIPLIED_BIT_KHR then VkCompositeAlphaFlagBitsKHR.PRE_MULTIPLIED_BIT_KHR else .OPAQUE_BIT_KHR;
    n: u32;
    vkGetPhysicalDeviceSurfacePresentModesKHR(vk.gpu, t.surface, *n, null);
    modes := NewArray(n, VkPresentModeKHR,, temp);
    vkGetPhysicalDeviceSurfacePresentModesKHR(vk.gpu, t.surface, *n, modes.data);
    // We pace with wl_surface.frame ourselves; MAILBOX avoids blocking in present when the surface is hidden.
    t.present_mode = .FIFO_KHR;
    for modes if it == .MAILBOX_KHR t.present_mode = .MAILBOX_KHR;
    if t.present_mode != .MAILBOX_KHR for modes if it == .IMMEDIATE_KHR t.present_mode = .IMMEDIATE_KHR;
    return t;
}

target_destroy :: (t: *Target) {
    if !t return;
    vkDeviceWaitIdle(vk.device);
    destroy_swapchain_resources(t);
    if t.swapchain vkDestroySwapchainKHR(vk.device, t.swapchain, null);
    if t.inst_buf { vkDestroyBuffer(vk.device, t.inst_buf, null); vkFreeMemory(vk.device, t.inst_mem, null); }
    vkDestroyFence(vk.device, t.fence, null);
    vkFreeCommandBuffers(vk.device, vk.cmd_pool, 1, *t.cmd);
    vkDestroySurfaceKHR(vk.instance, t.surface, null);
    free(t);
}

#scope_file
destroy_swapchain_resources :: (t: *Target) {
    for t.framebuffers vkDestroyFramebuffer(vk.device, it, null);
    for t.views vkDestroyImageView(vk.device, it, null);
    for t.acquire_sem vkDestroySemaphore(vk.device, it, null);
    for t.render_sem vkDestroySemaphore(vk.device, it, null);
    array_reset(*t.framebuffers); array_reset(*t.views); array_reset(*t.images);
    array_reset(*t.acquire_sem); array_reset(*t.render_sem);
}

target_resize :: (t: *Target, w: u32, h: u32) -> bool {
    vkWaitForFences(vk.device, 1, *t.fence, VK_TRUE, U64_MAX);
    caps: VkSurfaceCapabilitiesKHR;
    vkGetPhysicalDeviceSurfaceCapabilitiesKHR(vk.gpu, t.surface, *caps);
    destroy_swapchain_resources(t);
    old := t.swapchain;
    min_images := max(caps.minImageCount, 2);
    if caps.maxImageCount > 0 && min_images > caps.maxImageCount min_images = caps.maxImageCount;
    sci := VkSwapchainCreateInfoKHR.{
        surface = t.surface, minImageCount = min_images, imageFormat = vk.format, imageColorSpace = .COLOR_SPACE_SRGB_NONLINEAR_KHR,
        imageExtent = .{w, h}, imageArrayLayers = 1, imageUsage = .COLOR_ATTACHMENT_BIT, imageSharingMode = .EXCLUSIVE,
        preTransform = .IDENTITY_BIT_KHR, compositeAlpha = t.composite, presentMode = t.present_mode, clipped = VK_TRUE,
        oldSwapchain = old,
    };
    if !VK_CHECK(vkCreateSwapchainKHR(vk.device, *sci, null, *t.swapchain), "vkCreateSwapchainKHR") return false;
    if old vkDestroySwapchainKHR(vk.device, old, null);
    t.width, t.height = w, h;
    n: u32;
    vkGetSwapchainImagesKHR(vk.device, t.swapchain, *n, null);
    array_resize(*t.images, n);
    vkGetSwapchainImagesKHR(vk.device, t.swapchain, *n, t.images.data);
    for img: t.images {
        view: VkImageView;
        vci := VkImageViewCreateInfo.{image = img, viewType = ._2D, format = vk.format, subresourceRange = .{aspectMask = .COLOR_BIT, levelCount = 1, layerCount = 1}};
        vkCreateImageView(vk.device, *vci, null, *view);
        array_add(*t.views, view);
        fb: VkFramebuffer;
        fbi := VkFramebufferCreateInfo.{renderPass = vk.render_pass, attachmentCount = 1, pAttachments = *view, width = w, height = h, layers = 1};
        vkCreateFramebuffer(vk.device, *fbi, null, *fb);
        array_add(*t.framebuffers, fb);
        s1, s2: VkSemaphore;
        smi := VkSemaphoreCreateInfo.{};
        vkCreateSemaphore(vk.device, *smi, null, *s1);
        vkCreateSemaphore(vk.device, *smi, null, *s2);
        array_add(*t.acquire_sem, s1);
        array_add(*t.render_sem, s2);
    }
    return true;
}

ensure_instance_capacity :: (t: *Target, count: s64) {
    if count <= t.inst_cap return;
    newcap := max(count, max(t.inst_cap * 2, 256));
    if t.inst_buf {
        vkDestroyBuffer(vk.device, t.inst_buf, null);
        vkFreeMemory(vk.device, t.inst_mem, null);
    }
    t.inst_buf, t.inst_mem = create_buffer(xx (newcap * size_of(Instance)), .VERTEX_BUFFER_BIT, .HOST_VISIBLE_BIT | .HOST_COHERENT_BIT);
    vkMapMemory(vk.device, t.inst_mem, 0, xx (newcap * size_of(Instance)), 0, xx *t.inst_ptr);
    t.inst_cap = newcap;
}

#scope_export

// Render a frame. Returns false if the swapchain must be recreated (caller retries next frame).
// Returns true only if a frame was presented (i.e. the wl_surface got committed).
target_draw :: (t: *Target, w: u32, h: u32, instances: [] Instance, pc: Push_Constants, clear: [4] float) -> bool {
    if w == 0 || h == 0 return false;
    if !t.swapchain || t.width != w || t.height != h {
        if !target_resize(t, w, h) return false;
    }
    vkWaitForFences(vk.device, 1, *t.fence, VK_TRUE, U64_MAX);

    sem_index := t.frame % cast(u32) t.acquire_sem.count;
    t.frame += 1;
    image_index: u32;
    r := vkAcquireNextImageKHR(vk.device, t.swapchain, U64_MAX, t.acquire_sem[sem_index], null, *image_index);
    if r == .ERROR_OUT_OF_DATE_KHR { t.width = 0; return false; }
    if r != .SUCCESS && r != .SUBOPTIMAL_KHR { VK_CHECK(r, "acquire"); return false; }
    vkResetFences(vk.device, 1, *t.fence);

    ensure_instance_capacity(t, instances.count);
    if instances.count memcpy(t.inst_ptr, instances.data, instances.count * size_of(Instance));

    vkResetCommandBuffer(t.cmd, 0);
    bi := VkCommandBufferBeginInfo.{flags = .ONE_TIME_SUBMIT_BIT};
    vkBeginCommandBuffer(t.cmd, *bi);
    atlas_upload(t.cmd);

    cv: VkClearValue;
    cv.color._float32 = clear;
    rbi := VkRenderPassBeginInfo.{renderPass = vk.render_pass, framebuffer = t.framebuffers[image_index],
        renderArea = .{extent = .{w, h}}, clearValueCount = 1, pClearValues = *cv};
    vkCmdBeginRenderPass(t.cmd, *rbi, .INLINE);
    viewport := VkViewport.{0, 0, xx w, xx h, 0, 1};
    scissor := VkRect2D.{extent = .{w, h}};
    vkCmdSetViewport(t.cmd, 0, 1, *viewport);
    vkCmdSetScissor(t.cmd, 0, 1, *scissor);
    if instances.count {
        vkCmdBindPipeline(t.cmd, .GRAPHICS, vk.pipeline);
        off: VkDeviceSize = 0;
        vkCmdBindVertexBuffers(t.cmd, 0, 1, *t.inst_buf, *off);
        pcv := pc;
        vkCmdPushConstants(t.cmd, vk.pipe_layout, .VERTEX_BIT | .FRAGMENT_BIT, 0, size_of(Push_Constants), *pcv);
        // one draw per run of instances sharing an image slot (slot 0 = atlas + white)
        start := 0;
        bound := -1;
        while start < instances.count {
            slot := clamp_slot(instances[start].params[3]);
            end := start + 1;
            while end < instances.count && clamp_slot(instances[end].params[3]) == slot end += 1;
            if slot != bound { vkCmdBindDescriptorSets(t.cmd, .GRAPHICS, vk.pipe_layout, 0, 1, *vk.images[slot].set, 0, null); bound = slot; }
            vkCmdDraw(t.cmd, 6, xx (end - start), 0, xx start);
            start = end;
        }
    }
    vkCmdEndRenderPass(t.cmd);
    vkEndCommandBuffer(t.cmd);

    wait_stage := VkPipelineStageFlags.COLOR_ATTACHMENT_OUTPUT_BIT;
    si := VkSubmitInfo.{waitSemaphoreCount = 1, pWaitSemaphores = *t.acquire_sem[sem_index], pWaitDstStageMask = *wait_stage,
        commandBufferCount = 1, pCommandBuffers = *t.cmd, signalSemaphoreCount = 1, pSignalSemaphores = *t.render_sem[image_index]};
    if !VK_CHECK(vkQueueSubmit(vk.queue, 1, *si, t.fence), "submit") return false;
    pi := VkPresentInfoKHR.{waitSemaphoreCount = 1, pWaitSemaphores = *t.render_sem[image_index], swapchainCount = 1, pSwapchains = *t.swapchain, pImageIndices = *image_index};
    r = vkQueuePresentKHR(vk.queue, *pi);
    if r == .ERROR_OUT_OF_DATE_KHR || r == .SUBOPTIMAL_KHR t.width = 0;   // recreate next frame
    return r == .SUCCESS || r == .SUBOPTIMAL_KHR;
}

clamp_slot :: (f: float) -> int {
    s := cast(int) f;
    if s < 0 || s >= vk.images.count || !vk.images[s] return 0;
    return s;
}

// ---------------------------------------------------------------- atlas upload

atlas_dirty_rect: struct { x0, y0, x1, y1: s32; dirty: bool; };

atlas_mark_dirty :: (x: s32, y: s32, w: s32, h: s32) {
    using atlas_dirty_rect;
    if !dirty { x0, y0, x1, y1 = x, y, x + w, y + h; dirty = true; return; }
    x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x + w); y1 = max(y1, y + h);
}

#scope_file
atlas_upload :: (cmd: VkCommandBuffer) {
    if !atlas_dirty_rect.dirty && vk.atlas_ready return;
    // copy CPU atlas → staging (whole rows of the dirty band), then staging → image
    y0 := ifx vk.atlas_ready then atlas_dirty_rect.y0 else 0;
    y1 := ifx vk.atlas_ready then atlas_dirty_rect.y1 else ATLAS_SIZE;
    memcpy(vk.atlas_staging_ptr + y0 * ATLAS_SIZE, atlas_pixels.data + y0 * ATLAS_SIZE, (y1 - y0) * ATLAS_SIZE);
    barrier := VkImageMemoryBarrier.{
        srcAccessMask = ifx vk.atlas_ready then VkAccessFlags.SHADER_READ_BIT else 0, dstAccessMask = .TRANSFER_WRITE_BIT,
        oldLayout = ifx vk.atlas_ready then VkImageLayout.SHADER_READ_ONLY_OPTIMAL else .UNDEFINED, newLayout = .TRANSFER_DST_OPTIMAL,
        srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        image = vk.atlas_image, subresourceRange = .{aspectMask = .COLOR_BIT, levelCount = 1, layerCount = 1},
    };
    vkCmdPipelineBarrier(cmd, .FRAGMENT_SHADER_BIT | .TOP_OF_PIPE_BIT, .TRANSFER_BIT, 0, 0, null, 0, null, 1, *barrier);
    region := VkBufferImageCopy.{bufferOffset = xx (y0 * ATLAS_SIZE), imageSubresource = .{aspectMask = .COLOR_BIT, layerCount = 1},
        imageOffset = .{0, y0, 0}, imageExtent = .{ATLAS_SIZE, xx (y1 - y0), 1}};
    vkCmdCopyBufferToImage(cmd, vk.atlas_staging, vk.atlas_image, .TRANSFER_DST_OPTIMAL, 1, *region);
    barrier.srcAccessMask = .TRANSFER_WRITE_BIT;
    barrier.dstAccessMask = .SHADER_READ_BIT;
    barrier.oldLayout = .TRANSFER_DST_OPTIMAL;
    barrier.newLayout = .SHADER_READ_ONLY_OPTIMAL;
    vkCmdPipelineBarrier(cmd, .TRANSFER_BIT, .FRAGMENT_SHADER_BIT, 0, 0, null, 0, null, 1, *barrier);
    vk.atlas_ready = true;
    atlas_dirty_rect.dirty = false;
}

// ---------------------------------------------------------------- wayland WSI (not in the Jai Vulkan module)
VkWaylandSurfaceCreateInfoKHR :: struct {
    sType:   VkStructureType = cast(VkStructureType) 1000006000;
    pNext:   *void;
    flags:   u32;
    display: *void;
    surface: *void;
}
vkCreateWaylandSurfaceKHR :: (instance: VkInstance, info: *VkWaylandSurfaceCreateInfoKHR, alloc: *VkAllocationCallbacks, surface: *VkSurfaceKHR) -> VkResult #foreign libvulkan_lil;
vkGetPhysicalDeviceWaylandPresentationSupportKHR :: (gpu: VkPhysicalDevice, queue_family: u32, display: *void) -> VkBool32 #foreign libvulkan_lil;
libvulkan_lil :: #system_library "libvulkan";
U64_MAX :u64: 0xffff_ffff_ffff_ffff;
setenv :: (name: *u8, value: *u8, overwrite: s32) -> s32 #foreign libc_lil;
libc_lil :: #system_library "libc";
