#global internal

using Core, Vulkan

// Bytes of the null buffer behind index zero of the buffer table.
const VulkanNullBufferSize = 65536_u64

// A buffer and its memory, before it becomes a resource.
struct VulkanRawBuffer
{
    buffer:     VkBuffer
    allocation: VulkanAllocation
}

struct StageLookup
{
    found: bool
    words: StageWords
}

// A stage that a device loads.
struct StageRequest
{
    source: Vulkan.Shader.Source             // Its text, and what it is.
    code:   maybe *const Swag.ShaderCode     // Function of the program, which has no text to compile.
}

// Returns the request of a stage, made whole by [[wholeStage]], whose text is named `fileName` in the messages.
func stageRequest(stage: StageSource, kind: Vulkan.Shader.Stage, fileName: string)->StageRequest
    where result from stage or fileName
{
    Swag.assert(stage.files.count == 0)
    return {source: {stage.text, kind, fileName}, code: stage.code}
}

// Identifies a failed stage without using the pipeline's name as a shader cache key.
func shaderStageError(name: string, stage: Vulkan.Shader.Stage, diagnostics: string)->Vulkan.Shader.CompileError
    where result from nothing
{
    let message = Format.toString("shader '%' (%): %", name, stage.name(), diagnostics)
    return {Errors.mkString(message)}
}

// Returns the Vulkan format of a vertex attribute.
func vertexFormat(format: VertexFormat)->VkFormat
{
    switch format
    {
    case .Float2:   return .VK_FORMAT_R32G32_SFLOAT
    case .Float3:   return .VK_FORMAT_R32G32B32_SFLOAT
    case .Float4:   return .VK_FORMAT_R32G32B32A32_SFLOAT
    case .Unorm8x4: return .VK_FORMAT_R8G8B8A8_UNORM
    case .Float1:   return .VK_FORMAT_R32_SFLOAT
    }
}

// Returns the Vulkan comparison of a depth test.
func compareOp(op: CompareOp)->VkCompareOp
{
    switch op
    {
    case .Less:      return .VK_COMPARE_OP_LESS
    case .LessEqual: return .VK_COMPARE_OP_LESS_OR_EQUAL
    case .Equal:     return .VK_COMPARE_OP_EQUAL
    case .Greater:   return .VK_COMPARE_OP_GREATER
    case .Always:    return .VK_COMPARE_OP_ALWAYS
    }
}

// Returns the Vulkan address mode of a sampler.
func addressMode(mode: AddressMode)->VkSamplerAddressMode
{
    switch mode
    {
    case .Repeat:         return .VK_SAMPLER_ADDRESS_MODE_REPEAT
    case .MirroredRepeat: return .VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT
    case .ClampToEdge:    return .VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
    }
}

impl VulkanDevice
{
    // Returns a task or mesh stage that a pipeline needs.
    mtd requiredMeshStage(stage: StageSource)->StageSource fail
        where result from stage
    {
        if not .meshShaders
        {
            fail Errors.BadParameterError{"the device has no mesh shaders"}
        }

        return try requiredStage(stage)
    }

    // Returns the SPIR-V of `request`, loading it from a tier or compiling it on the calling
    // thread. The pipeline name identifies failures independently of the stage's cache key.
    // A function of the program has its SPIR-V already.
    mtd loadStage(request: StageRequest, name: string, blocking = true)->StageWords fail
    {
        if request.code
        {
            return {code: request.code}
        }

        let source    = request.source
        var stageWork = .beginPipelineWork("Load pipeline SPIR-V")
        var cooked    = .shaderCache?.cookStage(source) orelse missingShaderStore()
        if cooked.origin == .Cooked
        {
            stageWork.name = "Cook pipeline SPIR-V"
        }

        stageWork.finish(asset: name)
        switch cooked.origin
        {
        case .Missing:
            fail shaderStageError(name, source.stage, cooked.error)

        case .Cooked:
            if blocking
            {
                .counters.blockingCompiles += 1
            }

        default:
            break
        }

        return {owned: #move cooked.words}
    }

    // Returns the SPIR-V of `request` when no compilation is needed for it.
    mtd findStage(request: StageRequest, localCacheOnly = false)->StageLookup
    {
        var result: #returntype
        if request.code
        {
            result.found      = true
            result.words.code = request.code
            return result
        }

        var source = request.source
        source.localCacheOnly = localCacheOnly
        var cooked = .shaderCache?.findStage(source) orelse CookedShader{}
        result.found       = cooked.origin != .Missing
        result.words.owned = #move cooked.words
        return result
    }

    // Checks that the resources of every stage are the tables and that the push constants fit.
    //
    // The stages are read one by one, and not merged: the texture shapes alias one binding, so a
    // stage that indexes one shape declares a runtime array where the unused shape keeps the one
    // element the compiler gives an unsized array, which [[Gpu.Vulkan.Shader.Layout.merge]] refuses.
    func checkBindings(stages: [..] const Vulkan.Shader.Reflection) fail
    {
        for index in stages.count
        {
            try checkStage(ref stages[index])
        }
    }

    // Checks the resources of one stage.
    func checkStage(stage: *const Vulkan.Shader.Reflection) fail
    {
        if stage.pushConstants.size and stage.pushConstants.offset + stage.pushConstants.size > MaxPushConstantBytes
        {
            fail Errors.BadParameterError{"the push constants of the pipeline exceed 128 bytes"}
        }

        // An unused table keeps the one element the compiler gives an unsized array.
        for binding in stage.bindings
        {
            let known = binding.set == 0 and
                        binding.count <= 1 and
                        ((binding.binding == 0 and binding.kind == .SampledImage) or
                         (binding.binding == 1 and binding.kind == .Sampler) or
                         (binding.binding == 2 and binding.kind == .StorageBuffer) or
                         (binding.binding == 3 and binding.kind == .StorageImage) or
                         (binding.binding == 4 and binding.kind == .AccelerationStructure))
            if not known
            {
                fail Errors.BadParameterError{Errors.mkString(Format.toString("the shader resource '%' (set %, binding %, % of %) is not a Prism table: shaders read push constants and the tables only", binding.name, binding.set, binding.binding, binding.kind, binding.count))}
            }
        }
    }

    // Creates a shader module from SPIR-V words, named `name` for the tools that read the names
    // of Vulkan objects when the instance has VK_EXT_debug_utils.
    mtd createModule(words: [..] const u32, name: string)->VkShaderModule fail
    {
        try checkShaderIntegerCapabilities(words, .caps)
        try checkShaderFloat32Controls(words, .caps)
        var info = VkShaderModuleCreateInfo{codeSize: words.count * 4, pCode: words.buffer}
        var result: VkShaderModule
        try check(.vkd.vkCreateShaderModule(.device, ref info, null, ref result), "vkCreateShaderModule")
        .nameObject(.VK_OBJECT_TYPE_SHADER_MODULE, cast(u64, result), name)
        return result
    }

    mtd nameObject(kind: VkObjectType, handle: u64, name: string)
    {
        if .debugNames and .vkd.vkSetDebugUtilsObjectNameEXT
        {
            let text: String = name
            let nameInfo     = VkDebugUtilsObjectNameInfoEXT{objectType: kind, objectHandle: handle, pObjectName: text.buffer}
            discard .vkd.vkSetDebugUtilsObjectNameEXT(.device, ref nameInfo)
        }
    }

    // Returns the largest general framebuffer sample count within `samples`.
    public mtd supportedSamples(samples: u32)->u32 => samplesInMask(samples, .sampleCounts)

    func samplesInMask(samples, mask: u32)->u32
    {
        var count = 64_u32
        while count > 1 and (count > samples or not (mask & count))
        {
            count /= 2
        }

        return count
    }

    // Returns the variant of `pipeline` for a pass of these formats, compiling it on first use.
    mtd variant(pipeline: *VulkanPipeline, colors: VulkanPassFormats, samples: u32, depth: bool)->VkPipeline fail
    {
        for variant in pipeline.variants where variant.colors == colors and variant.samples == samples and variant.depth == depth
        {
            return variant.pipeline
        }

        .counters.variantMisses += 1
        let cookingWork = .beginPipelineWork("Create attachment variant")
        defer cookingWork.finish(asset: pipeline.name)
        return try .createVariant(pipeline, colors, samples, depth)
    }

    // Compiles the variant of `pipeline` for a pass of these formats.
    mtd createVariant(pipeline: *VulkanPipeline, colors: VulkanPassFormats, samples: u32, depth: bool)->VkPipeline fail
    {
        // A handle that a lane still builds has no stage yet, and a driver does not survive one.
        if pipeline.fragment == cast(VkShaderModule, 0)
        {
            fail PipelinePendingError{"a draw uses a pipeline that is still being built"}
        }

        // A mesh pipeline runs its task stage, when it has one, and its mesh stage in place of the
        // vertex stage, and reads no vertex input.
        let meshed     = pipeline.mesh != cast(VkShaderModule, 0)
        var stages: [3] VkPipelineShaderStageCreateInfo
        var stageCount = 0_u32
        if meshed
        {
            if pipeline.task != cast(VkShaderModule, 0)
            {
                stages[stageCount] = {stage: .VK_SHADER_STAGE_TASK_BIT_EXT, module: pipeline.task, pName: pipeline.entries.task.buffer}
                stageCount         += 1
            }

            stages[stageCount] = {stage: .VK_SHADER_STAGE_MESH_BIT_EXT, module: pipeline.mesh, pName: pipeline.entries.mesh.buffer}
        }
        else
        {
            stages[stageCount] = {stage: .VK_SHADER_STAGE_VERTEX_BIT, module: pipeline.vertex, pName: pipeline.entries.vertex.buffer}
        }

        stages[stageCount + 1] = {stage: .VK_SHADER_STAGE_FRAGMENT_BIT, module: pipeline.fragment, pName: pipeline.entries.fragment.buffer}
        stageCount += 2

        // One binding per vertex buffer slot the attributes read; strides are dynamic.
        var bindings:   Array!{VkVertexInputBindingDescription}
        var attributes: Array!{VkVertexInputAttributeDescription}
        for attribute in pipeline.attributes
        {
            var known = false
            for binding in bindings where binding.binding == attribute.slot
            {
                known = true
            }

            if not known
            {
                bindings.add(VkVertexInputBindingDescription{binding: attribute.slot, stride: 0, inputRate: .VK_VERTEX_INPUT_RATE_VERTEX})
            }

            attributes.add(VkVertexInputAttributeDescription{location: attribute.location, binding: attribute.slot, format: vertexFormat(attribute.format), offset: attribute.offset})
        }

        with var vertexInput: VkPipelineVertexInputStateCreateInfo
        {
            .vertexBindingDescriptionCount   = cast(u32, bindings.count)
            .pVertexBindingDescriptions      = bindings.buffer
            .vertexAttributeDescriptionCount = cast(u32, attributes.count)
            .pVertexAttributeDescriptions    = attributes.buffer
        }

        var assembly = VkPipelineInputAssemblyStateCreateInfo{topology: pipeline.topology == .Points ? .VK_PRIMITIVE_TOPOLOGY_POINT_LIST : .VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST}

        // Clip depth runs from -1 to 1, as the projections of Prism produce it.
        var clipControl = VkPipelineViewportDepthClipControlCreateInfoEXT{negativeOneToOne: VK_TRUE}
        var viewport    = VkPipelineViewportStateCreateInfo{pNext: ref clipControl, viewportCount: 1, scissorCount: 1}

        // Vulkan measures the area of a triangle with the opposite sign: windings swap.
        with var raster: VkPipelineRasterizationStateCreateInfo
        {
            .polygonMode = .VK_POLYGON_MODE_FILL
            .cullMode    = pipeline.cullMode == .Back ? .VK_CULL_MODE_BACK_BIT : .VK_CULL_MODE_NONE
            .frontFace   = pipeline.frontFace == .CounterClockwise ? .VK_FRONT_FACE_CLOCKWISE : .VK_FRONT_FACE_COUNTER_CLOCKWISE
            .lineWidth   = 1
        }

        if pipeline.dynamicDepthBias or pipeline.depthBias != 0 or pipeline.slopeBias != 0
        {
            raster.depthBiasEnable         = VK_TRUE
            raster.depthBiasConstantFactor = pipeline.depthBias
            raster.depthBiasSlopeFactor    = pipeline.slopeBias
        }

        with var multisample: VkPipelineMultisampleStateCreateInfo
        {
            .rasterizationSamples  = cast(VkSampleCountFlagBits, samples)
            .alphaToCoverageEnable = pipeline.alphaToCoverage and samples > 1 ? VK_TRUE : VK_FALSE
        }

        let testDepth = depth and pipeline.depthTest
        with var depthState: VkPipelineDepthStencilStateCreateInfo
        {
            .depthTestEnable  = testDepth ? VK_TRUE : VK_FALSE
            .depthWriteEnable = testDepth and pipeline.depthWrite ? VK_TRUE : VK_FALSE
            .depthCompareOp   = compareOp(pipeline.depthCompare)
        }

        var blendAttachment: VkPipelineColorBlendAttachmentState
        if pipeline.blend != .Opaque
        {
            for index in colors.count
            {
                let format = colors.formats[index]
                var properties: VkFormatProperties
                .vki.vkGetPhysicalDeviceFormatProperties(.physical, format, ref properties)
                if not (properties.optimalTilingFeatures & .VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT)
                {
                    fail Errors.BadParameterError{Errors.mkString(Format.toString("the Vulkan color attachment format % does not support blending", format))}
                }
            }

            let destination = pipeline.blend == .Additive or pipeline.blend == .Maximum ? VkBlendFactor.VK_BLEND_FACTOR_ONE : VkBlendFactor.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
            blendAttachment.blendEnable = VK_TRUE
            let source = pipeline.blend == .DestinationOut ? VkBlendFactor.VK_BLEND_FACTOR_ZERO : VkBlendFactor.VK_BLEND_FACTOR_ONE
            blendAttachment.srcColorBlendFactor = pipeline.blend == .StraightAlpha ? .VK_BLEND_FACTOR_SRC_ALPHA : source
            blendAttachment.dstColorBlendFactor = destination
            blendAttachment.colorBlendOp        = pipeline.blend == .Maximum ? .VK_BLEND_OP_MAX : .VK_BLEND_OP_ADD
            blendAttachment.srcAlphaBlendFactor = source
            blendAttachment.dstAlphaBlendFactor = destination
            blendAttachment.alphaBlendOp        = blendAttachment.colorBlendOp
            if pipeline.blend == .ConsumeAlpha
            {
                blendAttachment.srcColorBlendFactor = .VK_BLEND_FACTOR_DST_ALPHA
                blendAttachment.dstColorBlendFactor = .VK_BLEND_FACTOR_ONE_MINUS_DST_ALPHA
                blendAttachment.srcAlphaBlendFactor = .VK_BLEND_FACTOR_ZERO
                blendAttachment.dstAlphaBlendFactor = .VK_BLEND_FACTOR_ZERO
            }
        }

        // A depth pass has no color image. Color images share blending but can select their channels.
        var blendAttachments: [MaxColorImages] VkPipelineColorBlendAttachmentState
        for index in colors.count
        {
            blendAttachments[index] = blendAttachment
            blendAttachments[index].colorWriteMask = cast(VkColorComponentFlags, pipeline.colorWriteMasks[index])
        }

        var blend        = VkPipelineColorBlendStateCreateInfo{attachmentCount: colors.count, pAttachments: blendAttachments.buffer}
        var dynamicStates: [5] VkDynamicState = [.VK_DYNAMIC_STATE_VIEWPORT, .VK_DYNAMIC_STATE_SCISSOR, .VK_DYNAMIC_STATE_VERTEX_INPUT_BINDING_STRIDE, .VK_DYNAMIC_STATE_DEPTH_BIAS, .VK_DYNAMIC_STATE_FRONT_FACE]
        var dynamicCount = bindings.count ? 3_u32 : 2_u32
        if pipeline.dynamicDepthBias
        {
            dynamicStates[dynamicCount] = .VK_DYNAMIC_STATE_DEPTH_BIAS
            dynamicCount += 1
        }

        if pipeline.dynamicFrontFace
        {
            dynamicStates[dynamicCount] = .VK_DYNAMIC_STATE_FRONT_FACE
            dynamicCount += 1
        }

        var dynamic      = VkPipelineDynamicStateCreateInfo{dynamicStateCount: dynamicCount, pDynamicStates: dynamicStates.buffer}
        var colorFormats = colors.formats
        with var rendering: VkPipelineRenderingCreateInfo
        {
            .colorAttachmentCount    = colors.count
            .pColorAttachmentFormats = colorFormats.buffer
            .depthAttachmentFormat   = depth ? .VK_FORMAT_D32_SFLOAT : .VK_FORMAT_UNDEFINED
        }

        with var info: VkGraphicsPipelineCreateInfo
        {
            .pNext               = ref rendering
            .stageCount          = stageCount
            .pStages             = stages.buffer
            .pViewportState      = ref viewport
            .pRasterizationState = ref raster
            .pMultisampleState   = ref multisample
            .pDepthStencilState  = ref depthState
            .pColorBlendState    = ref blend
            .pDynamicState       = ref dynamic
            .layout              = pipeline.layout
        }

        if not meshed
        {
            info.pVertexInputState   = ref vertexInput
            info.pInputAssemblyState = ref assembly
        }

        var result: VkPipeline
        scope
        {
            let driver = .beginPipelineWork("Vulkan create graphics pipeline")
            defer driver.finish(asset: pipeline.name)
            var cache = try .openPipelineCache(pipeline.variantKey(colors, samples, depth))
            defer .closePipelineCache(ref cache)
            try check(.vkd.vkCreateGraphicsPipelines(.device, cache.cache, 1, ref info, null, ref result), "vkCreateGraphicsPipelines")
            cache.built = true
        }

        .nameObject(.VK_OBJECT_TYPE_PIPELINE, cast(u64, result), pipeline.name)
        pipeline.variants.add(VulkanVariant{colors, samples, depth, result})
        return result
    }

    // Creates the layout of the bindless tables and the push constants, then the
    // descriptor set every command buffer binds.
    mtd createTables() fail
    {
        var properties12: VkPhysicalDeviceVulkan12Properties
        var properties = VkPhysicalDeviceProperties2{pNext: ref properties12}
        .vki.vkGetPhysicalDeviceProperties2(.physical, ref properties)
        let constraints = ref .descriptorCounts
        constraints.maxAllPools       = properties12.maxUpdateAfterBindDescriptorsInAllPools
        constraints.maxStageResources = properties12.maxPerStageUpdateAfterBindResources
        constraints.maxTableEntries   = MaxTableEntries
        constraints.tables[cast(u32, DescriptorKind.Texture)] = {maxPerSet: properties12.maxDescriptorSetUpdateAfterBindSampledImages,
                                                                maxPerStage: properties12.maxPerStageDescriptorUpdateAfterBindSampledImages}
        constraints.tables[cast(u32, DescriptorKind.Sampler)] = {maxPerSet: properties12.maxDescriptorSetUpdateAfterBindSamplers,
                                                                maxPerStage: properties12.maxPerStageDescriptorUpdateAfterBindSamplers}
        constraints.tables[cast(u32, DescriptorKind.Buffer)]  = {maxPerSet: properties12.maxDescriptorSetUpdateAfterBindStorageBuffers,
                                                                maxPerStage: properties12.maxPerStageDescriptorUpdateAfterBindStorageBuffers}
        if .storageImages
        {
            constraints.tables[cast(u32, DescriptorKind.StorageTexture)] = {maxPerSet: properties12.maxDescriptorSetUpdateAfterBindStorageImages,
                                                                           maxPerStage: properties12.maxPerStageDescriptorUpdateAfterBindStorageImages}
        }

        if .rayQuery
        {
            var accelProperties = VkPhysicalDeviceAccelerationStructurePropertiesKHR{}
            var properties2     = VkPhysicalDeviceProperties2{pNext: ref accelProperties}
            .vki.vkGetPhysicalDeviceProperties2(.physical, ref properties2)
            constraints.tables[cast(u32, DescriptorKind.AccelerationStructure)] = {maxPerSet: accelProperties.maxDescriptorSetUpdateAfterBindAccelerationStructures,
                                                                                   maxPerStage: accelProperties.maxPerStageDescriptorUpdateAfterBindAccelerationStructures}
        }

        // All tables are visible to every stage and come from the same update-after-bind pool.
        var limits: [DescriptorTableCount] u32
        for ref table, index in constraints.tables
        {
            limits[index] = Math.min(table.maxPerSet, table.maxPerStage)
        }

        let budget = Math.min(constraints.maxStageResources, constraints.maxAllPools)
        .tableSizes = chooseVulkanDescriptorTableSizes(limits, budget)

        // Every stage sees every table and the whole push constant block.
        var stages = Vulkan.Shader.StageFlags.Vertex | .Fragment | .Compute
        if .meshShaders
        {
            stages |= .Task | .Mesh
        }

        var bindings: Array!{Vulkan.Shader.Binding}
        for kind, index in [Vulkan.Shader.ResourceKind.SampledImage, .Sampler, .StorageBuffer, .StorageImage, .AccelerationStructure]
        {
            if (kind == .StorageImage and not .storageImages) or (kind == .AccelerationStructure and not .rayQuery)
            {
                continue
            }

            bindings.add({set: 0, binding: cast(u32, index), kind: kind, count: 0, stages: stages})
        }

        let layout = Vulkan.Shader.Layout.ofTables(bindings.toSlice(), {offset: 0, size: MaxPushConstantBytes, stages: stages})
        var counts: Array!{RuntimeDescriptorCount}
        var sizes:  Array!{VkDescriptorPoolSize}
        for binding in layout.bindings
        {
            let count = .tableSizes[binding.binding]
            if not count
            {
                fail Swag.SystemError{Errors.mkString(Format.toString("the Vulkan descriptor limits cannot reserve index zero for %", binding.kind))}
            }

            counts.add({set: binding.set, binding: binding.binding, count: count})
            sizes.add({type: descriptorType(binding.kind), descriptorCount: count})
        }

        .bindless   = try PipelineLayout.create(.vkd, .device, layout, {runtimeArrayCounts: counts.toSlice()})
        .pushStages = shaderStages(layout.pushConstants.stages)

        with var poolInfo: VkDescriptorPoolCreateInfo
        {
            .flags         = .VK_DESCRIPTOR_POOL_CREATE_UPDATE_AFTER_BIND_BIT
            .maxSets       = 1
            .poolSizeCount = cast(u32, sizes.count)
            .pPoolSizes    = sizes.buffer
        }

        try check(.vkd.vkCreateDescriptorPool(.device, ref poolInfo, null, ref .bindlessPool), "vkCreateDescriptorPool")

        // Vulkan allows a variable count only for the highest binding in the set.
        let count    = counts.back().count
        var variable = VkDescriptorSetVariableDescriptorCountAllocateInfo{descriptorSetCount: 1, pDescriptorCounts: ref count}
        with var info: VkDescriptorSetAllocateInfo
        {
            .pNext              = ref variable
            .descriptorPool     = me.bindlessPool
            .descriptorSetCount = 1
            .pSetLayouts        = me.bindless.setLayouts.buffer
        }

        try check(.vkd.vkAllocateDescriptorSets(.device, ref info, ref .bindlessSet), "vkAllocateDescriptorSets")
    }

    // Creates the null resources behind index zero of the tables.
    mtd createDefaults() fail
    {
        with var imageInfo: VkImageCreateInfo
        {
            .imageType     = .VK_IMAGE_TYPE_2D
            .format        = .VK_FORMAT_R8G8B8A8_UNORM
            .extent        = {1, 1, 1}
            .mipLevels     = 1
            .arrayLayers   = 1
            .samples       = .VK_SAMPLE_COUNT_1_BIT
            .tiling        = .VK_IMAGE_TILING_OPTIMAL
            .usage         = .VK_IMAGE_USAGE_SAMPLED_BIT | .VK_IMAGE_USAGE_TRANSFER_DST_BIT
            .sharingMode   = .VK_SHARING_MODE_EXCLUSIVE
            .initialLayout = .VK_IMAGE_LAYOUT_UNDEFINED
        }

        .null2D = try .createImage(imageInfo, .VK_IMAGE_VIEW_TYPE_2D, .VK_IMAGE_ASPECT_COLOR_BIT, concurrentRead: true)

        // The null texture reads opaque black.
        let black: [4] u8 = [0, 0, 0, 255]
        try .settleImage(ref .null2D, .CopyDest)
        try .stageImage(ref .null2D, 0, 0, black)
        try .settleImage(ref .null2D, .ShaderRead)

        let usage = VkBufferUsageFlagBits.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | .VK_BUFFER_USAGE_TRANSFER_DST_BIT
        let zeros = try .createRawBuffer(VulkanNullBufferSize, usage, .Device, concurrentRead: true)
        .nullBuffer     = zeros.buffer
        .nullAllocation = zeros.allocation
        let commands = try .uploadCommands()
        .vkd.vkCmdFillBuffer(commands, .nullBuffer, 0, VK_WHOLE_SIZE, 0)
        with var filled: VkMemoryBarrier2
        {
            .srcStageMask  = .VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT
            .srcAccessMask = .VK_ACCESS_2_TRANSFER_WRITE_BIT
            .dstStageMask  = .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
            .dstAccessMask = .VK_ACCESS_2_MEMORY_READ_BIT
        }

        var dependency = VkDependencyInfo{memoryBarrierCount: 1, pMemoryBarriers: ref filled}
        .vkd.vkCmdPipelineBarrier2(commands, ref dependency)

        .repeatSampler = try .createVkSampler({})

        for table in DescriptorTableCount
        {
            .tableNext[table] = 1
        }

        .writeTexture(0, .null2D.view)
        .writeSampler(0, .repeatSampler)
        .writeBuffer(0, .nullBuffer, 0, VK_WHOLE_SIZE)
        try .finishUploads()
    }

    mtd const graphicsComputeFamilies()->[2] u32 => [.queues[0].family, .queues[.kindQueue[1]].family]

    // Creates a buffer and its memory.
    mtd createRawBuffer(size: u64, usage: VkBufferUsageFlags, kind: MemoryKind, concurrentRead: bool = false)->VulkanRawBuffer fail
    {
        var buffer: VkBuffer
        var info     = VkBufferCreateInfo{size: size, usage: usage, sharingMode: .VK_SHARING_MODE_EXCLUSIVE}
        let families = .graphicsComputeFamilies()
        if concurrentRead and families[0] != families[1]
        {
            info.sharingMode           = .VK_SHARING_MODE_CONCURRENT
            info.queueFamilyIndexCount = 2
            info.pQueueFamilyIndices   = ref families[0]
        }

        try check(.vkd.vkCreateBuffer(.device, ref info, null, ref buffer), "vkCreateBuffer")
        defer #fail .vkd.vkDestroyBuffer(.device, buffer, null)
        var requirements: VkMemoryRequirements
        .vkd.vkGetBufferMemoryRequirements(.device, buffer, ref requirements)
        let allocation = try .memory.allocate(requirements, kind, true)
        defer #fail .memory.free(allocation)
        try check(.vkd.vkBindBufferMemory(.device, buffer, allocation.memory, allocation.offset), "vkBindBufferMemory")
        return {buffer, allocation}
    }

    // Creates the Vulkan sampler of `desc`.
    mtd createVkSampler(desc: SamplerDesc)->VkSampler fail
    {
        with var info: VkSamplerCreateInfo
        {
            .magFilter        = desc.magFilter == .Linear ? .VK_FILTER_LINEAR : .VK_FILTER_NEAREST
            .minFilter        = desc.minFilter == .Linear ? .VK_FILTER_LINEAR : .VK_FILTER_NEAREST
            .mipmapMode       = desc.mipFilter == .Linear ? .VK_SAMPLER_MIPMAP_MODE_LINEAR : .VK_SAMPLER_MIPMAP_MODE_NEAREST
            .addressModeU     = addressMode(desc.addressU)
            .addressModeV     = addressMode(desc.addressV)
            .addressModeW     = addressMode(desc.addressW)
            .maxLod           = desc.mipFilter == .None ? 0.25 : VK_LOD_CLAMP_NONE
            .anisotropyEnable = desc.maxAnisotropy > 1 and me.caps.maxSamplerAnisotropy > 1 ? VK_TRUE : VK_FALSE
            .maxAnisotropy    = Math.clamp(desc.maxAnisotropy, 1, me.caps.maxSamplerAnisotropy)
            .compareEnable    = desc.compare ? VK_TRUE : VK_FALSE
            .compareOp        = .VK_COMPARE_OP_LESS_OR_EQUAL
        }

        var result: VkSampler
        try check(.vkd.vkCreateSampler(.device, ref info, null, ref result), "vkCreateSampler")
        return result
    }

    // Writes a view at `index` of the texture table.
    mtd writeTexture(index: u32, view: VkImageView)
    {
        var image = VkDescriptorImageInfo{imageView: view, imageLayout: .VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL}
        var write = VkWriteDescriptorSet{dstSet: .bindlessSet, dstBinding: 0, dstArrayElement: index, descriptorCount: 1, descriptorType: .VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, pImageInfo: ref image}
        .vkd.vkUpdateDescriptorSets(.device, 1, ref write, 0, null)
    }

    // Writes a sampler at `index` of the sampler table.
    mtd writeSampler(index: u32, sampler: VkSampler)
    {
        var image = VkDescriptorImageInfo{sampler: sampler}
        var write = VkWriteDescriptorSet{dstSet: .bindlessSet, dstBinding: 1, dstArrayElement: index, descriptorCount: 1, descriptorType: .VK_DESCRIPTOR_TYPE_SAMPLER, pImageInfo: ref image}
        .vkd.vkUpdateDescriptorSets(.device, 1, ref write, 0, null)
    }

    // Writes a buffer range at `index` of the buffer table.
    mtd writeBuffer(index: u32, buffer: VkBuffer, offset, size: u64)
    {
        var range = VkDescriptorBufferInfo{buffer, offset, size}
        var write = VkWriteDescriptorSet{dstSet: .bindlessSet, dstBinding: 2, dstArrayElement: index, descriptorCount: 1, descriptorType: .VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, pBufferInfo: ref range}
        .vkd.vkUpdateDescriptorSets(.device, 1, ref write, 0, null)
    }

    // Writes one level view of a storage texture at `index` of the storage texture table.
    mtd writeStorageImage(index: u32, view: VkImageView)
    {
        var image = VkDescriptorImageInfo{imageView: view, imageLayout: .VK_IMAGE_LAYOUT_GENERAL}
        var write = VkWriteDescriptorSet{dstSet: .bindlessSet, dstBinding: 3, dstArrayElement: index, descriptorCount: 1, descriptorType: .VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, pImageInfo: ref image}
        .vkd.vkUpdateDescriptorSets(.device, 1, ref write, 0, null)
    }

    // Writes a top level acceleration structure at `index` of the acceleration structure table.
    mtd writeStructure(index: u32, structure: VkAccelerationStructureKHR)
    {
        var handle     = structure
        var structures = VkWriteDescriptorSetAccelerationStructureKHR{accelerationStructureCount: 1, pAccelerationStructures: ref handle}
        var write      = VkWriteDescriptorSet{pNext: ref structures, dstSet: .bindlessSet, dstBinding: 4, dstArrayElement: index, descriptorCount: 1, descriptorType: .VK_DESCRIPTOR_TYPE_ACCELERATION_STRUCTURE_KHR}
        .vkd.vkUpdateDescriptorSets(.device, 1, ref write, 0, null)
    }

    // Writes a view at `index` of the texture table, in `layout`.
    mtd writeTextureIn(index: u32, view: VkImageView, layout: VkImageLayout)
    {
        var image = VkDescriptorImageInfo{imageView: view, imageLayout: layout}
        var write = VkWriteDescriptorSet{dstSet: .bindlessSet, dstBinding: 0, dstArrayElement: index, descriptorCount: 1, descriptorType: .VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, pImageInfo: ref image}
        .vkd.vkUpdateDescriptorSets(.device, 1, ref write, 0, null)
    }

    // Associates a CPU identity with a shader-visible table entry handed to a caller.
    mtd takeDescriptor(kind: DescriptorKind)->Descriptor fail
    {
        let identity = try issueResourceId(0)
        let index    = try .takeIndex(kind)
        let owners   = ref .tableOwners[cast(u32, kind)]
        if index >= owners.count
        {
            owners.resize(cast(u64, index) + 1)
        }

        owners[index] = identity
        return {kind, index, identity}
    }

    // Takes a free index of a table.
    mtd takeIndex(kind: DescriptorKind)->u32 fail
    {
        let table = cast(u32, kind)
        if not .tableFree[table].count and .tableRetiring[table]
        {
            .collect(false)
        }

        var result: u32
        if .tableFree[table].count
        {
            result = .tableFree[table].popBack()
        }
        else
        {
            if .tableNext[table] >= .tableSizes[table]
            {
                fail Swag.SystemError{Errors.mkString(Format.toString("the bindless table % is full (% entries, % free)", kind, .tableNext[table], .tableFree[table].count))}
            }

            result = .tableNext[table]
            .tableNext[table] += 1
        }

        let occupied = .tableNext[table] - 1 - cast(u32, .tableFree[table].count)
        let counts = ref .descriptorCounts.tables[table]
        counts.peakOccupied = Math.max(counts.peakOccupied, occupied)
        return result
    }
}
