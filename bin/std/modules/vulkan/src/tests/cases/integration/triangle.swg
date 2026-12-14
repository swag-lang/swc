#global if #command == Swag.CompilerCommand.Test
#global private

using Core

const ImageSize = 64_u32

const VertexText = """
                   #version 450
                   // Three vertices from the vertex index: no vertex buffer is bound.
                   const vec2 positions[3] = vec2[](vec2(-0.8, -0.8), vec2(0.8, -0.8), vec2(0.0, 0.8));
                   void main() { gl_Position = vec4(positions[gl_VertexIndex], 0.0, 1.0); }
                   """

const FragmentText = """
                     #version 450
                     layout(push_constant) uniform Draw { vec4 color; } draw;
                     layout(location = 0) out vec4 result;
                     void main() { result = draw.color; }
                     """

// shaderc compiles a vertex and a fragment shader at run time, their merged reflection gives the
// pipeline layout, and dynamic rendering draws a triangle into an image read back by a copy.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var context       = createTestContext()
    var compiler      = expect Vulkan.Shader.Compiler.load()
    let vertexWords   = expect compiler.compile({text: VertexText, stage: .Vertex, fileName: "triangle.vert"})
    let fragmentWords = expect compiler.compile({text: FragmentText, stage: .Fragment, fileName: "triangle.frag"})
    let vertex        = expect Vulkan.Shader.Reflection.parse(vertexWords.toSlice())
    let fragment      = expect Vulkan.Shader.Reflection.parse(fragmentWords.toSlice())
    let shaders       = expect Vulkan.Shader.Layout.merge([vertex, fragment])
    Swag.require(shaders.setCount == 0 and
                 shaders.pushConstants.size == 16 and
                 shaders.pushConstants.stages == .Fragment)

    var layout = expect Vulkan.PipelineLayout.create(context.vkd, context.device, shaders)
    defer layout.destroy(context.vkd, context.device)
    let vertexModule = context.createShaderModule(vertexWords.toSlice())
    defer context.vkd.vkDestroyShaderModule(context.device, vertexModule, null)
    let fragmentModule = context.createShaderModule(fragmentWords.toSlice())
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
    expect Vulkan.check(context.vkd.vkCreateImage(context.device, ref imageInfo, null, ref image))
    defer context.vkd.vkDestroyImage(context.device, image, null)
    var requirements: VkMemoryRequirements
    context.vkd.vkGetImageMemoryRequirements(context.device, image, ref requirements)
    with var allocation: VkMemoryAllocateInfo
    {
        .allocationSize  = requirements.size
        .memoryTypeIndex = context.findMemoryType(requirements.memoryTypeBits, .VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
    }

    var imageMemory: VkDeviceMemory
    expect Vulkan.check(context.vkd.vkAllocateMemory(context.device, ref allocation, null, ref imageMemory))
    defer context.vkd.vkFreeMemory(context.device, imageMemory, null)
    expect Vulkan.check(context.vkd.vkBindImageMemory(context.device, image, imageMemory, 0))

    let colorRange = VkImageSubresourceRange{aspectMask: .VK_IMAGE_ASPECT_COLOR_BIT, levelCount: 1, layerCount: 1}
    with var viewInfo: VkImageViewCreateInfo
    {
        .image            = image
        .viewType         = .VK_IMAGE_VIEW_TYPE_2D
        .format           = imageInfo.format
        .subresourceRange = colorRange
    }

    var view: VkImageView
    expect Vulkan.check(context.vkd.vkCreateImageView(context.device, ref viewInfo, null, ref view))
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
    expect Vulkan.check(context.vkd.vkCreateGraphicsPipelines(context.device, cast(VkPipelineCache, 0), 1, ref pipelineInfo, null, ref pipeline))
    defer context.vkd.vkDestroyPipeline(context.device, pipeline, null)

    // Record: make the image a color attachment, draw, then copy it to the host buffer.
    let commands = context.createCommands()
    defer context.vkd.vkDestroyCommandPool(context.device, commands.pool, null)
    var begin: VkCommandBufferBeginInfo
    begin.flags = .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT
    let cmd = commands.buffer
    expect Vulkan.check(context.vkd.vkBeginCommandBuffer(cmd, ref begin))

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
    context.vkd.vkCmdPushConstants(cmd, layout.layout, Vulkan.shaderStages(shaders.pushConstants.stages), shaders.pushConstants.offset, shaders.pushConstants.size, ref color)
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
    expect Vulkan.check(context.vkd.vkEndCommandBuffer(cmd))
    context.submitAndWait(cmd)

    // The center holds the push-constant color, the corners the clear color, and the triangle
    // covers its share of the image: 1.28 of the 4 square units of normalized coordinates.
    var mapped: maybe *void
    expect Vulkan.check(context.vkd.vkMapMemory(context.device, pixels.memory, 0, byteSize, cast(VkMemoryMapFlags, 0), ref mapped))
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
