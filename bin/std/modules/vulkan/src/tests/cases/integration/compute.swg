#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// A compute shader precompiled offline by tools/shaders.py, found by its key without a compiler,
// fills a storage buffer through a pipeline layout built from its reflection.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const ValueCount = 1000_u32
    var context = createTestContext()

    // Load the precompiled SPIR-V and build the pipeline from its reflection.
    let fixtures = Path.combine(Path.combine(testSourceRoot(), "fixtures"), "spv")
    let cache    = expect Shader.Cache.open("", precompiled: fixtures)
    let text     = expect File.readAllText(testFixturePath("fill.comp"))
    let words    = expect cache.load({text: text, stage: .Compute}, null)
    let stage    = expect Shader.Reflection.parse(words.toSlice())
    var layout   = expect Vulkan.PipelineLayout.create(context.vkd, context.device, expect Shader.Layout.merge([stage]))
    defer layout.destroy(context.vkd, context.device)
    Swag.require(layout.setLayouts.count == 1 and stage.pushConstants.size == 12)

    let shaderModule = context.createShaderModule(words.toSlice())
    defer context.vkd.vkDestroyShaderModule(context.device, shaderModule, null)
    with var pipelineInfo: VkComputePipelineCreateInfo
    {
        .stage.stage  = .VK_SHADER_STAGE_COMPUTE_BIT
        .stage.module = shaderModule
        .stage.pName  = "main".buffer
        .layout       = layout.layout
    }

    var pipeline: VkPipeline
    expect Vulkan.check(context.vkd.vkCreateComputePipelines(context.device, cast(VkPipelineCache, 0), 1, ref pipelineInfo, null, ref pipeline))
    defer context.vkd.vkDestroyPipeline(context.device, pipeline, null)

    // Bind a host-visible storage buffer to the reflected binding.
    let byteSize = cast(VkDeviceSize, ValueCount * #sizeof(f32))
    let values   = context.createBuffer(byteSize, .VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, .VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | .VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)
    defer context.destroyBuffer(values)

    var poolSize = VkDescriptorPoolSize{type: Vulkan.descriptorType(stage.bindings[0].kind), descriptorCount: 1}
    with var poolInfo: VkDescriptorPoolCreateInfo
    {
        .maxSets       = 1
        .poolSizeCount = 1
        .pPoolSizes    = ref poolSize
    }

    var descriptorPool: VkDescriptorPool
    expect Vulkan.check(context.vkd.vkCreateDescriptorPool(context.device, ref poolInfo, null, ref descriptorPool))
    defer context.vkd.vkDestroyDescriptorPool(context.device, descriptorPool, null)
    with var setInfo: VkDescriptorSetAllocateInfo
    {
        .descriptorPool     = descriptorPool
        .descriptorSetCount = 1
        .pSetLayouts        = layout.setLayouts.buffer
    }

    var descriptorSet: VkDescriptorSet
    expect Vulkan.check(context.vkd.vkAllocateDescriptorSets(context.device, ref setInfo, ref descriptorSet))
    var bufferInfo = VkDescriptorBufferInfo{buffer: values.buffer, offset: 0, range: VK_WHOLE_SIZE}
    with var write: VkWriteDescriptorSet
    {
        .dstSet          = descriptorSet
        .dstBinding      = stage.bindings[0].binding
        .descriptorCount = 1
        .descriptorType  = Vulkan.descriptorType(stage.bindings[0].kind)
        .pBufferInfo     = ref bufferInfo
    }

    context.vkd.vkUpdateDescriptorSets(context.device, 1, ref write, 0, null)

    // Record the dispatch and make its writes visible to the host.
    let commands = context.createCommands()
    defer context.vkd.vkDestroyCommandPool(context.device, commands.pool, null)
    var begin: VkCommandBufferBeginInfo
    begin.flags = .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT
    expect Vulkan.check(context.vkd.vkBeginCommandBuffer(commands.buffer, ref begin))
    context.vkd.vkCmdBindPipeline(commands.buffer, .VK_PIPELINE_BIND_POINT_COMPUTE, pipeline)
    context.vkd.vkCmdBindDescriptorSets(commands.buffer, .VK_PIPELINE_BIND_POINT_COMPUTE, layout.layout, 0, 1, ref descriptorSet, 0, null)

    struct Fill { count: u32; scale, bias: f32 }
    var fill = Fill{ValueCount, 0.5, 3}
    context.vkd.vkCmdPushConstants(commands.buffer, layout.layout, Vulkan.shaderStages(stage.pushConstants.stages), 0, #sizeof(Fill), ref fill)
    let groupWidth = stage.workgroupSize[0]
    context.vkd.vkCmdDispatch(commands.buffer, (ValueCount + groupWidth - 1) / groupWidth, 1, 1)

    with var barrier: VkMemoryBarrier2
    {
        .srcStageMask  = .VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT
        .srcAccessMask = .VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT
        .dstStageMask  = .VK_PIPELINE_STAGE_2_HOST_BIT
        .dstAccessMask = .VK_ACCESS_2_HOST_READ_BIT
    }

    var dependency: VkDependencyInfo
    dependency.memoryBarrierCount = 1
    dependency.pMemoryBarriers    = ref barrier
    context.vkd.vkCmdPipelineBarrier2(commands.buffer, ref dependency)
    expect Vulkan.check(context.vkd.vkEndCommandBuffer(commands.buffer))
    context.submitAndWait(commands.buffer)

    // Every value is index * scale + bias.
    var mapped: maybe *void
    expect Vulkan.check(context.vkd.vkMapMemory(context.device, values.memory, 0, byteSize, cast(VkMemoryMapFlags, 0), ref mapped))
    let results = cast([*] const f32, unwrap mapped)
    for index in ValueCount
    {
        Swag.require(results[index] == cast(f32, index) * 0.5 + 3)
    }

    context.vkd.vkUnmapMemory(context.device, values.memory)
    context.requireValid()
}
