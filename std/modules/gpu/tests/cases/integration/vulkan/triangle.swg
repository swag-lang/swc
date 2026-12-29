#global private
#global namespace Vulkan

using Core

const ImageSize = 64_u32

alias F32x2 = #simd [2] f32
alias F32x4 = #simd [4] f32

struct ScreenVertex
{
    #[Swag.Shader.Position]
    position: F32x4
}

// Three vertices from the vertex index: no vertex buffer is bound.
#[Swag.Shader.Vertex]
func placeTriangle()->ScreenVertex
{
    const Corners: [3] F32x2 = [[-0.8, -0.8], [0.8, -0.8], [0, 0.8]]
    let corner = Corners[Swag.Shader.vertexIndex()]
    return {[corner.x, corner.y, 0, 1]}
}

struct PaintPush
{
    color: F32x4
}

#[Swag.Shader.Fragment]
func paintColor(push: PaintPush)->F32x4 => push.color

// A vertex and a fragment shader compile with the program, their merged reflection gives the
// pipeline layout, and dynamic rendering draws a triangle into an image read back by a copy.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var context       = createTestContext()
    let vertexWords   = Swag.shaderOf(placeTriangle).words
    let fragmentWords = Swag.shaderOf(paintColor).words
    let vertex        = expect Gpu.Vulkan.Shader.Reflection.parse(vertexWords)
    let fragment      = expect Gpu.Vulkan.Shader.Reflection.parse(fragmentWords)
    let shaders       = expect Gpu.Vulkan.Shader.Layout.merge([vertex, fragment])
    Swag.require(shaders.setCount == 0 and
                 shaders.pushConstants.size == 16 and
                 shaders.pushConstants.stages == .Fragment)

    var layout = expect Gpu.Vulkan.PipelineLayout.create(context.vkd, context.device, shaders)
    defer layout.destroy(context.vkd, context.device)
    let vertexModule = context.createShaderModule(vertexWords)
    defer context.vkd.vkDestroyShaderModule(context.device, vertexModule, null)
    let fragmentModule = context.createShaderModule(fragmentWords)
    defer context.vkd.vkDestroyShaderModule(context.device, fragmentModule, null)

    // The color target and the host buffer that receives its pixels.
    with var imageInfo: VkImageCreateInfo
    {
        .imageType     = .VK_IMAGE_TYPE_2D
        .format        = .VK_FORMAT_R8G8B8A8_UNORM
        .extent        = {ImageSize, ImageSize, 1}
        .mipLevels     = 1
        .arrayLayers   = 1
        .samples       = .VK_SAMPLE_COUNT_1_BIT
        .tiling        = .VK_IMAGE_TILING_OPTIMAL
        .usage         = .VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | .VK_IMAGE_USAGE_TRANSFER_SRC_BIT
        .sharingMode   = .VK_SHARING_MODE_EXCLUSIVE
        .initialLayout = .VK_IMAGE_LAYOUT_UNDEFINED
    }

    var image: VkImage
    expect Gpu.Vulkan.check(context.vkd.vkCreateImage(context.device, ref imageInfo, null, ref image))
    defer context.vkd.vkDestroyImage(context.device, image, null)
    var requirements: VkMemoryRequirements
    context.vkd.vkGetImageMemoryRequirements(context.device, image, ref requirements)
    with var allocation: VkMemoryAllocateInfo
    {
        .allocationSize  = requirements.size
        .memoryTypeIndex = context.findMemoryType(requirements.memoryTypeBits, .VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
    }

    var imageMemory: VkDeviceMemory
    expect Gpu.Vulkan.check(context.vkd.vkAllocateMemory(context.device, ref allocation, null, ref imageMemory))
    defer context.vkd.vkFreeMemory(context.device, imageMemory, null)
    expect Gpu.Vulkan.check(context.vkd.vkBindImageMemory(context.device, image, imageMemory, 0))

    let colorRange = VkImageSubresourceRange{aspectMask: .VK_IMAGE_ASPECT_COLOR_BIT, levelCount: 1, layerCount: 1}
    with var viewInfo: VkImageViewCreateInfo
    {
        .image            = image
        .viewType         = .VK_IMAGE_VIEW_TYPE_2D
        .format           = imageInfo.format
        .subresourceRange = colorRange
    }

    var view: VkImageView
    expect Gpu.Vulkan.check(context.vkd.vkCreateImageView(context.device, ref viewInfo, null, ref view))
    defer context.vkd.vkDestroyImageView(context.device, view, null)

    let byteSize = cast(VkDeviceSize, ImageSize * ImageSize * 4)
    let pixels   = context.createBuffer(byteSize, .VK_BUFFER_USAGE_TRANSFER_DST_BIT, .VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | .VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)
    defer context.destroyBuffer(pixels)

    // A pipeline for dynamic rendering: no render pass, the attachment format in the create info.
    let stages: [2] VkPipelineShaderStageCreateInfo = [
        {stage: .VK_SHADER_STAGE_VERTEX_BIT,   module: vertexModule,   pName: "main".buffer},
        {stage: .VK_SHADER_STAGE_FRAGMENT_BIT, module: fragmentModule, pName: "main".buffer}]
    var vertexInput: VkPipelineVertexInputStateCreateInfo
    var assembly = VkPipelineInputAssemblyStateCreateInfo{topology: .VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST}
    var viewport = VkPipelineViewportStateCreateInfo{viewportCount: 1, scissorCount: 1}
    with var raster: VkPipelineRasterizationStateCreateInfo
    {
        .polygonMode = .VK_POLYGON_MODE_FILL
        .cullMode    = .VK_CULL_MODE_NONE
        .frontFace   = .VK_FRONT_FACE_COUNTER_CLOCKWISE
        .lineWidth   = 1
    }

    var multisample = VkPipelineMultisampleStateCreateInfo{rasterizationSamples: .VK_SAMPLE_COUNT_1_BIT}
    var blendAttachment: VkPipelineColorBlendAttachmentState
    blendAttachment.colorWriteMask = .VK_COLOR_COMPONENT_R_BIT |
                                     .VK_COLOR_COMPONENT_G_BIT |
                                     .VK_COLOR_COMPONENT_B_BIT |
                                     .VK_COLOR_COMPONENT_A_BIT
    var blend     = VkPipelineColorBlendStateCreateInfo{attachmentCount: 1, pAttachments: ref blendAttachment}
    let dynamicStates:     [2] VkDynamicState = [.VK_DYNAMIC_STATE_VIEWPORT, .VK_DYNAMIC_STATE_SCISSOR]
    var dynamic   = VkPipelineDynamicStateCreateInfo{dynamicStateCount: 2, pDynamicStates: dynamicStates.buffer}
    var rendering = VkPipelineRenderingCreateInfo{colorAttachmentCount: 1, pColorAttachmentFormats: ref imageInfo.format}
    with var pipelineInfo: VkGraphicsPipelineCreateInfo
    {
        .pNext               = ref rendering
        .stageCount          = 2
        .pStages             = stages.buffer
        .pVertexInputState   = ref vertexInput
        .pInputAssemblyState = ref assembly
        .pViewportState      = ref viewport
        .pRasterizationState = ref raster
        .pMultisampleState   = ref multisample
        .pColorBlendState    = ref blend
        .pDynamicState       = ref dynamic
        .layout              = layout.layout
    }

    var pipeline: VkPipeline
    expect Gpu.Vulkan.check(context.vkd.vkCreateGraphicsPipelines(context.device, cast(VkPipelineCache, 0), 1, ref pipelineInfo, null, ref pipeline))
    defer context.vkd.vkDestroyPipeline(context.device, pipeline, null)

    // Record: make the image a color attachment, draw, then copy it to the host buffer.
    let commands = context.createCommands()
    defer context.vkd.vkDestroyCommandPool(context.device, commands.pool, null)
    var begin: VkCommandBufferBeginInfo
    begin.flags = .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT
    let cmd = commands.buffer
    expect Gpu.Vulkan.check(context.vkd.vkBeginCommandBuffer(cmd, ref begin))

    with var toAttachment: VkImageMemoryBarrier2
    {
        .srcStageMask        = .VK_PIPELINE_STAGE_2_NONE
        .dstStageMask        = .VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT
        .dstAccessMask       = .VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT
        .oldLayout           = .VK_IMAGE_LAYOUT_UNDEFINED
        .newLayout           = .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        .image               = image
        .subresourceRange    = colorRange
    }

    var dependency = VkDependencyInfo{imageMemoryBarrierCount: 1, pImageMemoryBarriers: ref toAttachment}
    context.vkd.vkCmdPipelineBarrier2(cmd, ref dependency)

    with var attachment: VkRenderingAttachmentInfo
    {
        .imageView   = view
        .imageLayout = .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
        .loadOp      = .VK_ATTACHMENT_LOAD_OP_CLEAR
        .storeOp     = .VK_ATTACHMENT_STORE_OP_STORE
    }

    attachment.clearValue.color.float32 = [0, 0, 0, 1]
    with var renderingInfo: VkRenderingInfo
    {
        .renderArea           = {{0, 0}, {ImageSize, ImageSize}}
        .layerCount           = 1
        .colorAttachmentCount = 1
        .pColorAttachments    = ref attachment
    }

    context.vkd.vkCmdBeginRendering(cmd, ref renderingInfo)
    var viewportRect = VkViewport{width: ImageSize, height: ImageSize, maxDepth: 1}
    var scissor      = renderingInfo.renderArea
    context.vkd.vkCmdSetViewport(cmd, 0, 1, ref viewportRect)
    context.vkd.vkCmdSetScissor(cmd, 0, 1, ref scissor)
    context.vkd.vkCmdBindPipeline(cmd, .VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline)
    var color: [4] f32 = [1, 0.5, 0.25, 1]
    context.vkd.vkCmdPushConstants(cmd, layout.layout, Gpu.Vulkan.shaderStages(shaders.pushConstants.stages), shaders.pushConstants.offset, shaders.pushConstants.size, ref color)
    context.vkd.vkCmdDraw(cmd, 3, 1, 0, 0)
    context.vkd.vkCmdEndRendering(cmd)

    with var toTransfer: VkImageMemoryBarrier2
    {
        .srcStageMask        = .VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT
        .srcAccessMask       = .VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT
        .dstStageMask        = .VK_PIPELINE_STAGE_2_COPY_BIT
        .dstAccessMask       = .VK_ACCESS_2_TRANSFER_READ_BIT
        .oldLayout           = .VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
        .newLayout           = .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        .image               = image
        .subresourceRange    = colorRange
    }

    dependency.pImageMemoryBarriers = ref toTransfer
    context.vkd.vkCmdPipelineBarrier2(cmd, ref dependency)

    with var region: VkBufferImageCopy
    {
        .imageSubresource = {aspectMask: .VK_IMAGE_ASPECT_COLOR_BIT, layerCount: 1}
        .imageExtent      = {ImageSize, ImageSize, 1}
    }

    context.vkd.vkCmdCopyImageToBuffer(cmd, image, .VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, pixels.buffer, 1, ref region)

    with var toHost: VkMemoryBarrier2
    {
        .srcStageMask  = .VK_PIPELINE_STAGE_2_COPY_BIT
        .srcAccessMask = .VK_ACCESS_2_TRANSFER_WRITE_BIT
        .dstStageMask  = .VK_PIPELINE_STAGE_2_HOST_BIT
        .dstAccessMask = .VK_ACCESS_2_HOST_READ_BIT
    }

    var hostDependency = VkDependencyInfo{memoryBarrierCount: 1, pMemoryBarriers: ref toHost}
    context.vkd.vkCmdPipelineBarrier2(cmd, ref hostDependency)
    expect Gpu.Vulkan.check(context.vkd.vkEndCommandBuffer(cmd))
    context.submitAndWait(cmd)

    // The center holds the push-constant color, the corners the clear color, and the triangle
    // covers its share of the image: 1.28 of the 4 square units of normalized coordinates.
    var mapped: maybe *void
    expect Gpu.Vulkan.check(context.vkd.vkMapMemory(context.device, pixels.memory, 0, byteSize, cast(VkMemoryMapFlags, 0), ref mapped))
    let rgba = cast([*] const u32, unwrap mapped)
    func pixelAt(rgba: [*] const u32, x, y: u32)->u32 => rgba[y * ImageSize + x]
    let center = pixelAt(rgba, 32, 32)
    Swag.require((center & 0xFF) == 255 and (center >> 24) == 255)
    Swag.require(Swag.abs(cast(s32, (center >> 8) & 0xFF) - 128) <= 1 and Swag.abs(cast(s32, (center >> 16) & 0xFF) - 64) <= 1)
    Swag.require(pixelAt(rgba, 0, 0) == 0xFF000000 and pixelAt(rgba, ImageSize - 1, 0) == 0xFF000000)
    var covered = 0_u32
    for index in ImageSize * ImageSize where rgba[index] != 0xFF000000
    {
        covered += 1
    }

    let expected = ImageSize * ImageSize * 32 / 100
    Swag.require(covered > expected - 60 and covered < expected + 60)
    context.vkd.vkUnmapMemory(context.device, pixels.memory)
    context.requireValid()
}

// Reject malformed or unsupported indirect draws before any native draw can be recorded.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let arguments = expect gpu.createBuffer({size: 40, usage: .Indirect}, [])
    let counts = expect gpu.createBuffer({size: 4, usage: .Indirect}, [])
    let vertex = expect gpu.createBuffer({size: 40, usage: .Vertex}, [])

    const BeyondBuffer = "the indirect arguments reach past their buffer"
    const Misaligned = "the indirect argument offset needs four-byte alignment"
    func reject(gpu: IDevice, commands: *CommandList, message: string)
    {
        let lists: [1] *const CommandList = [commands]
        requireError(try gpu.submit({lists: lists}), Errors.BadParameterError, message)
        commands.clear()
    }

    var commands: CommandList
    commands.drawIndirect({}, Swag.U64.Max, 0)
    commands.drawIndexedIndirect({}, 0, 0)
    commands.drawIndexedIndirectCount({}, 0, {}, 0, 0)
    let lists: [1] *const CommandList = [ref commands]
    expect gpu.wait(expect gpu.submit({lists: lists}))
    commands.clear()

    device.multiDrawIndirect = false
    commands.drawIndirect(arguments, 0, 2)
    reject(gpu, ref commands, "the Vulkan device accepts one draw record per indirect command")
    device.multiDrawIndirect = true
    device.limits.maxDrawIndirectCount = 2
    commands.drawIndexedIndirect(arguments, 0, 3)
    reject(gpu, ref commands, "the indirect draw requests 3 records, exceeding the device limit of 2")

    commands.drawIndirect(arguments, 2, 1)
    reject(gpu, ref commands, Misaligned)
    commands.drawIndirect(arguments, Swag.U64.Max - 3, 1)
    reject(gpu, ref commands, BeyondBuffer)
    commands.drawIndexedIndirect(arguments, 4, 2)
    reject(gpu, ref commands, BeyondBuffer)
    commands.drawIndirect(vertex, 0, 1)
    reject(gpu, ref commands, "the indirect argument buffer was created without indirect usage")
    commands.drawIndirect(arguments, 0, 2, 18)
    reject(gpu, ref commands, "the indirect draw stride of 18 bytes needs at least 16 bytes and alignment to four bytes")

    device.indirectCount = false
    commands.drawIndexedIndirectCount(arguments, 0, counts, 0, 1)
    reject(gpu, ref commands, "the Vulkan device has no counted indexed indirect draws")
    device.indirectCount = true
    commands.drawIndexedIndirectCount(arguments, 0, counts, 4, 1)
    reject(gpu, ref commands, BeyondBuffer)
    commands.drawIndexedIndirectCount(arguments, 0, counts, 2, 1)
    reject(gpu, ref commands, Misaligned)
    commands.drawIndexedIndirectCount(arguments, 0, counts, 0, 1, 16)
    reject(gpu, ref commands, "the indirect draw stride of 16 bytes needs at least 20 bytes and alignment to four bytes")
    Swag.require(device.stats().validationMessages == 0)
}

// A prebuilt attachment variant can be bound while two other lists first request
// a different format. The on-demand format is created once and both render correctly.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    device.parallelCommands = 0
    let gpu: IDevice = device
    let pipeline = expect gpu.createPipeline({shaders: {Swag.shaderOf(placeTriangle), Swag.shaderOf(paintColor)},
                                               cullMode: .None, depthTest: false,
                                               attachments: {color: .Rgba8, samples: 1}})
    defer gpu.destroyPipeline(pipeline)

    const Size = 8_u32
    const Formats = [TextureFormat.Rgba8, .Rgba8Srgb, .Rgba8Srgb, .Rgba8]
    var targets: [Formats.count] TargetHandle
    var commands: [Formats.count] CommandList
    var lists: Array!{*const CommandList}
    defer
    {
        for target in targets
        {
            gpu.destroyTarget(target)
        }
    }

    for format, index in Formats
    {
        targets[index] = expect gpu.createTarget({width: Size, height: Size, format})
        let list = ref commands[index]
        list.beginPass(targets[index], {0, 0, 1, 1})
        list.setPipeline(pipeline)
        list.setPushConstants(PaintPush{[1, 0, 0, 1]})
        list.draw(3)
        list.endPass()
        lists.add(list)
    }

    let before = device.stats().variantMisses
    expect gpu.wait(expect gpu.submit({lists: lists.toSlice()}))
    Swag.require(device.stats().variantMisses == before + 1)
    expect gpu.wait(expect gpu.submit({lists: lists.toSlice()}))
    Swag.require(device.stats().variantMisses == before + 1)
    for target in targets
    {
        let readback = expect gpu.readTargetTexels(target)
        let center = ((Size / 2) * Size + Size / 2) * 4
        Swag.require(readback.bytes[center] == 255 and readback.bytes[center + 2] == 0)
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// A single indirect draw may ignore its stride. A counted draw clamps a larger GPU count.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let target = expect gpu.createTarget({width: ImageSize, height: ImageSize})
    let pipeline = expect gpu.createPipeline({shaders: {Swag.shaderOf(placeTriangle), Swag.shaderOf(paintColor)},
                                               cullMode: .None, depthTest: false,
                                               attachments: {color: .Rgba8, samples: 1}})
    let plain: [4] u32 = [3, 1, 0, 0]
    let plainBytes = Swag.makeSlice(cast([*] const u8, plain.buffer), #sizeof(plain))
    let arguments = expect gpu.createBuffer({size: plainBytes.count, usage: .Indirect}, plainBytes)
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(arguments, .AnyRead, .IndirectArgument))
    commands.beginPass(target, {0, 0, 1, 1})
    commands.setPipeline(pipeline)
    commands.setPushConstants(PaintPush{[1, 0, 0, 1]})
    commands.drawIndirect(arguments, 0, 1, 0)
    commands.endPass()
    let lists: [1] *const CommandList = [ref commands]
    expect gpu.wait(expect gpu.submit({lists: lists}))
    let readback = expect gpu.readTargetTexels(target)
    let center = ((ImageSize / 2) * ImageSize + ImageSize / 2) * 4
    Swag.require(readback.bytes[center] == 255 and readback.bytes[center + 2] == 0)

    if gpu.features().indirectCount and device.limits.maxDrawIndirectCount >= 2
    {
        device.limits.maxDrawIndirectCount = 2
        let indexed: [10] u32 = [3, 1, 0, 0, 0, 3, 1, 0, 0, 0]
        let indices: [4] u16 = [0, 1, 2, 0]
        let gpuCount: [1] u32 = [7]
        let indexedBytes = Swag.makeSlice(cast([*] const u8, indexed.buffer), #sizeof(indexed))
        let indexBytes = Swag.makeSlice(cast([*] const u8, indices.buffer), #sizeof(indices))
        let countBytes = Swag.makeSlice(cast([*] const u8, gpuCount.buffer), #sizeof(gpuCount))
        let indexedBuffer = expect gpu.createBuffer({size: indexedBytes.count, usage: .Indirect}, indexedBytes)
        let indexBuffer = expect gpu.createBuffer({size: indexBytes.count, usage: .Index}, indexBytes)
        let countBuffer = expect gpu.createBuffer({size: countBytes.count, usage: .Indirect}, countBytes)
        commands.clear()
        commands.barrier(Barrier.ofBuffer(indexedBuffer, .AnyRead, .IndirectArgument))
        commands.barrier(Barrier.ofBuffer(countBuffer, .AnyRead, .IndirectArgument))
        commands.beginPass(target, {0, 0, 1, 1})
        commands.setPipeline(pipeline)
        commands.setIndexBuffer(indexBuffer, .U16)
        commands.setPushConstants(PaintPush{[0, 1, 0, 1]})
        commands.drawIndexedIndirectCount(indexedBuffer, 0, countBuffer, 0, 2)
        commands.endPass()
        expect gpu.wait(expect gpu.submit({lists: lists}))
        let counted = expect gpu.readTargetTexels(target)
        Swag.require(counted.bytes[center + 1] == 255 and counted.bytes[center + 2] == 0)
    }

    Swag.require(device.stats().validationMessages == 0)
}


// Multisampled integer attachments retain an integer ID when Vulkan resolves the target.
#[Swag.Shader.Fragment]
func paintId()->u32 => 0x1234ABCD

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    for requested in [1_u32, 2, 4, 8]
    {
        let target = expect gpu.createTarget({width: ImageSize, height: ImageSize, samples: requested, format: .R32Uint, sampled: true})
        defer gpu.destroyTarget(target)
        let actual = expect gpu.targetDesc(target)
        Swag.require(actual.samples <= requested)
        let pipeline = expect gpu.createPipeline({shaders: {Swag.shaderOf(placeTriangle), Swag.shaderOf(paintId)},
                                                   cullMode: .None, depthTest: false,
                                                   attachments: {color: .R32Uint, samples: actual.samples}})
        defer gpu.destroyPipeline(pipeline)
        var commands: CommandList
        commands.beginPass(target, {})
        commands.setPipeline(pipeline)
        commands.draw(3)
        commands.endPass()
        let lists: [1] *const CommandList = [ref commands]
        expect gpu.wait(expect gpu.submit({lists: lists}))
        let readback = expect gpu.readTargetTexels(target)
        let center = ((ImageSize / 2) * ImageSize + ImageSize / 2) * #sizeof(u32)
        var value: u32
        Memory.copy(ref value, ref readback.bytes[center], #sizeof(u32))
        Swag.require(value == 0x1234ABCD)
    }

    requireError(try gpu.createPipeline({shaders: {Swag.shaderOf(placeTriangle), Swag.shaderOf(paintId)},
                                         blend: .Alpha, attachments: {color: .R32Uint, samples: 1}}),
                 Errors.BadParameterError)
    Swag.require(device.stats().validationMessages == 0)
}
