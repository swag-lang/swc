#global internal

using Core, Vulkan

// The Prism prelude for Vulkan, inserted after the `#version 450` line that replaces the version
// line of every stage.
//
// Textures of both shapes alias binding zero of the table set: one index names one texture,
// whatever its shape. Push constants use std430, which lays out what the contract allows in them
// as std140 does.
const VulkanPrelude = """
                      #extension GL_EXT_nonuniform_qualifier : require
                      #define PRISM_VULKAN 1
                      layout(set = 0, binding = 0) uniform texture2D prismTextures2D[];
                      layout(set = 0, binding = 0) uniform textureCube prismTexturesCube[];
                      layout(set = 0, binding = 1) uniform sampler prismSamplers[];
                      #define PRISM_PUSH_CONSTANTS layout(push_constant, std430) uniform PrismPushConstants
                      #define PRISM_TEXTURE_2D(name)
                      #define PRISM_TEXTURE_CUBE(name)
                      #define prismTexture2D(name, textureIndex, samplerIndex) sampler2D(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
                      #define prismTextureCube(name, textureIndex, samplerIndex) samplerCube(prismTexturesCube[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
                      #define PRISM_BUFFER(block) layout(std430, set = 0, binding = 2) buffer block
                      #define PRISM_BUFFER_INSTANCE(name) name[]
                      #define prismBuffer(name, index) name[nonuniformEXT(index)]

                      """

// A shader that reads every table and the whole push constant block, compiled for each stage to
// derive the layout every pipeline shares.
const VulkanProbe = """
                    PRISM_PUSH_CONSTANTS { uvec4 prismProbe[8]; };
                    PRISM_BUFFER(PrismProbeBuffer) { uint prismProbeWords[]; } PRISM_BUFFER_INSTANCE(prismProbeBuffers);
                    vec4 prismProbeRead()
                    {
                        uvec4 indices = prismProbe[0] + prismProbe[7];
                        vec4 value = textureLod(prismTexture2D(none, indices.x, indices.y), vec2(0.0), 0.0);
                        value += textureLod(prismTextureCube(none, indices.x, indices.y), vec3(1.0), 0.0);
                        value.x += float(prismBuffer(prismProbeBuffers, indices.z).prismProbeWords[0]);
                        return value;
                    }

                    """

const VulkanProbeVertex   = "void main() { gl_Position = prismProbeRead(); }\n"
const VulkanProbeFragment = "layout(location = 0) out vec4 prismProbeColor;\nvoid main() { prismProbeColor = prismProbeRead(); }\n"
const VulkanProbeCompute  = "layout(local_size_x = 1) in;\nvoid main() { prismBuffer(prismProbeBuffers, 0).prismProbeWords[1] = uint(prismProbeRead().x); }\n"

// Bytes of the null buffer behind table index zero and unbound legacy uniform blocks.
const VulkanNullBufferSize = 65536_u64

// A buffer and its memory, before it becomes a resource.
struct VulkanRawBuffer
{
    buffer:     VkBuffer
    allocation: VulkanAllocation
}

// Returns `text` with its `#version` line replaced by GLSL 4.50 and the Vulkan prelude.
func vulkanSource(text: string)->String
{
    var result = String.from("#version 450\n")
    result += VulkanPrelude
    var body = text
    var index = 0_u64
    while index < text.count and (text[index] == ' ' or text[index] == '\t' or text[index] == '\r' or text[index] == '\n')
    {
        index += 1
    }

    if text.count - index >= 8 and text[index to index + 7] == "#version"
    {
        while index < text.count and text[index] != '\n'
        {
            index += 1
        }

        body = text[index until text.count]
    }

    result += body
    return result
}

// Returns the Vulkan format of a vertex attribute.
func vertexFormat(format: VertexFormat)->VkFormat
{
    switch format
    {
    case .Float2: return .VK_FORMAT_R32G32_SFLOAT
    case .Float3: return .VK_FORMAT_R32G32B32_SFLOAT
    case .Float4: return .VK_FORMAT_R32G32B32A32_SFLOAT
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
    // Compiles one stage of Prism GLSL to SPIR-V, through the shader cache.
    mtd compileStage(text: string, stage: Shader.Stage, fileName: string)->Array!{u32} fail
    {
        if not text.count
        {
            fail Errors.BadParameterError{"the Vulkan device compiles GLSL, and the pipeline has none for one of its stages"}
        }

        let glsl = vulkanSource(text)
        return try .loadShader({text: glsl, stage: stage, fileName: fileName, dialect: .Implicit})
    }

    // Returns the SPIR-V of `source` from the shader cache, and writes the source in the source
    // directory when one is set.
    mtd loadShader(source: Shader.Source)->Array!{u32} fail
    {
        if .shaderSources.count
        {
            try .writeSource(source)
        }

        var compiler: maybe *Shader.Compiler = null
        if .hasCompiler
        {
            compiler = ref .compiler
        }

        return try .shaderCache.load(source, compiler)
    }

    // Writes `source` as `<key>.<stage>` in the source directory, the input of
    // `tools/shaders.py compile --dialect implicit`, which writes it back as the precompiled
    // `<key>.spv` the cache looks for.
    mtd writeSource(source: Shader.Source) fail
    {
        var extension = "comp"
        switch source.stage
        {
        case .Vertex:   extension = "vert"
        case .Fragment: extension = "frag"
        default:        break
        }

        let path = Path.combine(.shaderSources, Format.toString("%.%", source.key(""), extension))
        if not File.exists(path)
        {
            discard try File.writeAllBytes(path, Swag.makeSlice(source.text.buffer, source.text.count))
        }
    }

    // Checks that the resources of every stage are the tables or listed legacy bindings, and
    // collects the legacy ones once.
    //
    // The stages are read one by one, and not merged: the texture shapes alias one binding, so a
    // stage that indexes one shape declares a runtime array where the unused shape keeps the one
    // element glslang gives an unsized array, which [[Shader.Layout.merge]] refuses.
    func checkBindings(stages: [..] const Shader.Reflection, legacy: *Array!{VulkanLegacyBinding}) fail
    {
        for index in stages.count
        {
            try checkStage(ref stages[index], legacy)
        }
    }

    // Checks the resources of one stage, and adds its legacy bindings.
    func checkStage(stage: *const Shader.Reflection, legacy: *Array!{VulkanLegacyBinding}) fail
    {
        if stage.pushConstants.size and stage.pushConstants.offset + stage.pushConstants.size > MaxPushConstantBytes
        {
            fail Errors.BadParameterError{"the push constants of the pipeline exceed 128 bytes"}
        }

        for binding in stage.bindings
        {
            var known = false
            if binding.set == 0
            {
                // An unused table keeps the one element glslang gives an unsized array.
                known = binding.count <= 1 and
                        ((binding.binding == 0 and binding.kind == .SampledImage) or
                         (binding.binding == 1 and binding.kind == .Sampler) or
                         (binding.binding == 2 and binding.kind == .StorageBuffer))
            }
            else if binding.set == 1 and binding.count == 1
            {
                let uniform = binding.binding < VulkanLegacyUnitBinding
                known = uniform ? binding.kind == .UniformBuffer : binding.kind == .CombinedImageSampler
                var seen = false
                for existing in deref legacy where existing.binding == binding.binding
                {
                    seen = true
                }

                if known and not seen
                {
                    legacy.add(VulkanLegacyBinding{binding.binding, uniform, uniform ? .None : binding.dimension})
                }
            }

            if not known
            {
                fail Errors.BadParameterError{Errors.mkString(Format.toString("the shader resource '%' (set %, binding %, % of %) is neither a Prism table nor a uniform block or sampler of the pipeline description", binding.name, binding.set, binding.binding, binding.kind, binding.count))}
            }
        }
    }

    // Creates the layout of a pipeline: the tables, its legacy set when it has one, and the push
    // constants.
    mtd createLayout(pipeline: *VulkanPipeline) fail
    {
        if not pipeline.legacy.count
        {
            return
        }

        // Dynamic offsets follow the order of the bindings: uniform blocks are dynamic, in binding
        // order, as far as the device allows, so a draw that changes only uniform data rebinds the
        // set with other offsets instead of writing a new one.
        pipeline.legacy.sort(func(a, b: VulkanLegacyBinding)->s32 => cast(s32, a.binding) - cast(s32, b.binding))
        var dynamicCount = 0_u32
        for ref binding in pipeline.legacy where binding.uniform and dynamicCount < .limits.maxDescriptorSetUniformBuffersDynamic
        {
            binding.dynamic = true
            dynamicCount += 1
        }

        pipeline.dynamicCount = dynamicCount

        var bindings: Array!{VkDescriptorSetLayoutBinding}
        for binding in pipeline.legacy
        {
            with var item: VkDescriptorSetLayoutBinding
            {
                .binding         = binding.binding
                .descriptorType  = binding.dynamic ? .VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC : binding.uniform ? .VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER : .VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
                .descriptorCount = 1
                .stageFlags      = .VK_SHADER_STAGE_ALL_GRAPHICS
            }

            bindings.add(item)
        }

        var setInfo = VkDescriptorSetLayoutCreateInfo{bindingCount: cast(u32, bindings.count), pBindings: bindings.buffer}
        try check(.vkd.vkCreateDescriptorSetLayout(.device, ref setInfo, null, ref pipeline.legacyLayout), "vkCreateDescriptorSetLayout")

        let setLayouts: [2] VkDescriptorSetLayout = [.bindless.setLayouts[0], pipeline.legacyLayout]
        var range = VkPushConstantRange{stageFlags: .pushStages, offset: 0, size: MaxPushConstantBytes}
        with var info: VkPipelineLayoutCreateInfo
        {
            .setLayoutCount         = 2
            .pSetLayouts            = setLayouts.buffer
            .pushConstantRangeCount = 1
            .pPushConstantRanges    = ref range
        }

        try check(.vkd.vkCreatePipelineLayout(.device, ref info, null, ref pipeline.layout), "vkCreatePipelineLayout")
    }

    // Creates a shader module from SPIR-V words.
    mtd createModule(words: [..] const u32)->VkShaderModule fail
    {
        var info = VkShaderModuleCreateInfo{codeSize: words.count * 4, pCode: words.buffer}
        var result: VkShaderModule
        try check(.vkd.vkCreateShaderModule(.device, ref info, null, ref result), "vkCreateShaderModule")
        return result
    }

    // Returns the largest supported sample count not above `samples`.
    mtd supportedSamples(samples: u32)->u32
    {
        var result = 1_u32
        var count  = 2_u32
        while count <= Math.min(samples, 64)
        {
            if .sampleCounts & count
            {
                result = count
            }

            count *= 2
        }

        return result
    }

    // Returns the variant of `pipeline` for a pass of these formats, compiling it on first use.
    mtd variant(pipeline: *VulkanPipeline, color: VkFormat, samples: u32, depth: bool)->VkPipeline fail
    {
        for variant in pipeline.variants where variant.color == color and variant.samples == samples and variant.depth == depth
        {
            return variant.pipeline
        }

        .counters.variantMisses += 1
        return try .createVariant(pipeline, color, samples, depth)
    }

    // Compiles the variant of `pipeline` for a pass of these formats.
    mtd createVariant(pipeline: *VulkanPipeline, color: VkFormat, samples: u32, depth: bool)->VkPipeline fail
    {
        let stages: [2] VkPipelineShaderStageCreateInfo = [
            {stage: .VK_SHADER_STAGE_VERTEX_BIT, module: pipeline.vertex, pName: "main".buffer},
            {stage: .VK_SHADER_STAGE_FRAGMENT_BIT, module: pipeline.fragment, pName: "main".buffer}]

        // One binding per vertex buffer slot the attributes read; strides are dynamic.
        var bindings: Array!{VkVertexInputBindingDescription}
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

        var assembly = VkPipelineInputAssemblyStateCreateInfo{topology: .VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST}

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

        if pipeline.depthBias != 0 or pipeline.slopeBias != 0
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
        if pipeline.colorWrite
        {
            blendAttachment.colorWriteMask = .VK_COLOR_COMPONENT_R_BIT | .VK_COLOR_COMPONENT_G_BIT | .VK_COLOR_COMPONENT_B_BIT | .VK_COLOR_COMPONENT_A_BIT
        }

        if pipeline.blend == .Alpha
        {
            blendAttachment.blendEnable         = VK_TRUE
            blendAttachment.srcColorBlendFactor = .VK_BLEND_FACTOR_ONE
            blendAttachment.dstColorBlendFactor = .VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
            blendAttachment.colorBlendOp        = .VK_BLEND_OP_ADD
            blendAttachment.srcAlphaBlendFactor = .VK_BLEND_FACTOR_ONE
            blendAttachment.dstAlphaBlendFactor = .VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
            blendAttachment.alphaBlendOp        = .VK_BLEND_OP_ADD
        }

        // A depth pass has no color image: the variant of format `VK_FORMAT_UNDEFINED` draws none.
        let hasColor = color != .VK_FORMAT_UNDEFINED
        var blend    = VkPipelineColorBlendStateCreateInfo{attachmentCount: hasColor ? 1 : 0, pAttachments: ref blendAttachment}
        let dynamicStates: [3] VkDynamicState = [.VK_DYNAMIC_STATE_VIEWPORT, .VK_DYNAMIC_STATE_SCISSOR, .VK_DYNAMIC_STATE_VERTEX_INPUT_BINDING_STRIDE]
        var dynamic = VkPipelineDynamicStateCreateInfo{dynamicStateCount: bindings.count ? 3 : 2, pDynamicStates: dynamicStates.buffer}
        var colorFormat = color
        with var rendering: VkPipelineRenderingCreateInfo
        {
            .colorAttachmentCount    = hasColor ? 1 : 0
            .pColorAttachmentFormats = ref colorFormat
            .depthAttachmentFormat   = depth ? .VK_FORMAT_D32_SFLOAT : .VK_FORMAT_UNDEFINED
        }

        with var info: VkGraphicsPipelineCreateInfo
        {
            .pNext               = ref rendering
            .stageCount          = 2
            .pStages             = stages.buffer
            .pVertexInputState   = ref vertexInput
            .pInputAssemblyState = ref assembly
            .pViewportState      = ref viewport
            .pRasterizationState = ref raster
            .pMultisampleState   = ref multisample
            .pDepthStencilState  = ref depthState
            .pColorBlendState    = ref blend
            .pDynamicState       = ref dynamic
            .layout              = pipeline.layout
        }

        var result: VkPipeline
        try check(.vkd.vkCreateGraphicsPipelines(.device, .pipelineCache, 1, ref info, null, ref result), "vkCreateGraphicsPipelines")
        pipeline.variants.add(VulkanVariant{color, samples, depth, result})
        return result
    }

    // Derives the bindless tables and the push constants from the prelude, then creates the
    // descriptor set every command buffer binds.
    mtd createTables() fail
    {
        var properties12: VkPhysicalDeviceVulkan12Properties
        var properties = VkPhysicalDeviceProperties2{pNext: ref properties12}
        .vki.vkGetPhysicalDeviceProperties2(.physical, ref properties)
        var size = MaxTableEntries
        for limit in [properties12.maxDescriptorSetUpdateAfterBindSampledImages, properties12.maxDescriptorSetUpdateAfterBindSamplers,
                      properties12.maxDescriptorSetUpdateAfterBindStorageBuffers, properties12.maxPerStageDescriptorUpdateAfterBindSampledImages,
                      properties12.maxPerStageDescriptorUpdateAfterBindSamplers, properties12.maxPerStageDescriptorUpdateAfterBindStorageBuffers,
                      properties12.maxPerStageUpdateAfterBindResources / 4]
        {
            size = Math.min(size, limit)
        }

        .tableSize = size

        var probe = String.from("#version 450\n")
        probe += VulkanPrelude
        probe += VulkanProbe
        var reflections: [3] Shader.Reflection
        let stages: [3] Shader.Stage = [.Vertex, .Fragment, .Compute]
        let mains: [3] string = [VulkanProbeVertex, VulkanProbeFragment, VulkanProbeCompute]
        for index in 3
        {
            var text = probe
            text += mains[index]
            let words = try .loadShader({text: text, stage: stages[index], fileName: "prism-tables", dialect: .Implicit})
            reflections[index] = try Shader.Reflection.parse(words.toSlice())
        }

        let layout = try Shader.Layout.merge(reflections)
        .bindless   = try PipelineLayout.create(.vkd, .device, layout, {runtimeArrayCount: size})
        .pushStages = shaderStages(layout.pushConstants.stages)

        let sizes: [3] VkDescriptorPoolSize = [{.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, size}, {.VK_DESCRIPTOR_TYPE_SAMPLER, size}, {.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, size}]
        with var poolInfo: VkDescriptorPoolCreateInfo
        {
            .flags         = .VK_DESCRIPTOR_POOL_CREATE_UPDATE_AFTER_BIND_BIT
            .maxSets       = 1
            .poolSizeCount = 3
            .pPoolSizes    = sizes.buffer
        }

        try check(.vkd.vkCreateDescriptorPool(.device, ref poolInfo, null, ref .bindlessPool), "vkCreateDescriptorPool")
        var count = size
        var variable = VkDescriptorSetVariableDescriptorCountAllocateInfo{descriptorSetCount: 1, pDescriptorCounts: ref count}
        with var info: VkDescriptorSetAllocateInfo
        {
            .pNext              = ref variable
            .descriptorPool     = me.bindlessPool
            .descriptorSetCount = 1
            .pSetLayouts        = me.bindless.setLayouts.buffer
        }

        try check(.vkd.vkAllocateDescriptorSets(.device, ref info, ref .bindlessSet), "vkAllocateDescriptorSets")
        .tableKinds.resize(size)
    }

    // Creates the null resources behind index zero of the tables and unbound legacy bindings, and
    // the default samplers.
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

        .null2D = try .createImage(imageInfo, .VK_IMAGE_VIEW_TYPE_2D, .VK_IMAGE_ASPECT_COLOR_BIT)
        imageInfo.arrayLayers = 6
        imageInfo.flags       = .VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT
        .nullCube = try .createImage(imageInfo, .VK_IMAGE_VIEW_TYPE_CUBE, .VK_IMAGE_ASPECT_COLOR_BIT)

        // Null textures read opaque black.
        let black: [4] u8 = [0, 0, 0, 255]
        try .settleImage(ref .null2D, .CopyDest)
        try .stageImage(ref .null2D, 0, 0, black)
        try .settleImage(ref .null2D, .ShaderRead)
        try .settleImage(ref .nullCube, .CopyDest)
        for face in 6
        {
            try .stageImage(ref .nullCube, 0, cast(u32, face), black)
        }

        try .settleImage(ref .nullCube, .ShaderRead)

        .nullRange = Math.min(VulkanNullBufferSize, cast(u64, .limits.maxUniformBufferRange))
        let usage = VkBufferUsageFlagBits.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | .VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | .VK_BUFFER_USAGE_TRANSFER_DST_BIT
        let zeros = try .createRawBuffer(VulkanNullBufferSize, usage, .Device)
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
        .clampSampler  = try .createVkSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, addressW: .ClampToEdge})

        for table in 3
        {
            .tableNext[table] = 1
        }

        .writeTexture(0, .null2D.view)
        .writeSampler(0, .repeatSampler)
        .writeBuffer(0, .nullBuffer, 0, VK_WHOLE_SIZE)
        try .finishUploads()
    }

    // Creates a buffer and its memory.
    mtd createRawBuffer(size: u64, usage: VkBufferUsageFlags, kind: MemoryKind)->VulkanRawBuffer fail
    {
        var buffer: VkBuffer
        var info = VkBufferCreateInfo{size: size, usage: usage, sharingMode: .VK_SHARING_MODE_EXCLUSIVE}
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
            .anisotropyEnable = desc.maxAnisotropy > 1 and me.maxAnisotropy > 1 ? VK_TRUE : VK_FALSE
            .maxAnisotropy    = Math.clamp(desc.maxAnisotropy, 1, me.maxAnisotropy)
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

    // Takes a free index of a table.
    mtd takeIndex(kind: DescriptorKind)->u32 fail
    {
        let table = cast(u32, kind)
        if not .tableFree[table].count
        {
            .collect(false)
        }

        if .tableFree[table].count
        {
            return .tableFree[table].popBack()
        }

        if .tableNext[table] >= .tableSize
        {
            fail Swag.SystemError{"the bindless table is full"}
        }

        let result = .tableNext[table]
        .tableNext[table] += 1
        return result
    }
}
