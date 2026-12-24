#global internal

using Core, Vulkan

private const ProbeStageCount = 3_u32

// The Prism prelude for Vulkan, inserted after the version line that replaces the version line
// of every stage: `#version 450`, or `#version 460` on a device with ray queries.
//
// Textures of every shape alias binding zero of the table set: one index names one texture,
// whatever its shape. Push constants use std430, which lays out what the contract allows in them
// as std140 does.
// Mark the assembled sampler non-uniform as well as its indices. SPIR-V requires the decoration
// on the sampled image consumed by the sampling instruction, including when both inputs vary.
const VulkanPrelude = """
                      #extension GL_EXT_demote_to_helper_invocation : require
                      #extension GL_EXT_nonuniform_qualifier : require
                      #extension GL_EXT_samplerless_texture_functions : require
                      #define PRISM_VULKAN 1
                      layout(set = 0, binding = 0) uniform texture2D prismTextures2D[];
                      layout(set = 0, binding = 0) uniform textureCube prismTexturesCube[];
                      layout(set = 0, binding = 0) uniform texture3D prismTextures3D[];
                      layout(set = 0, binding = 0) uniform texture2DArray prismTextures2DArray[];
                      layout(set = 0, binding = 0) uniform utexture2D prismUTextures2D[];
                      layout(set = 0, binding = 0) uniform texture2DMS prismTextures2DMS[];
                      layout(set = 0, binding = 1) uniform sampler prismSamplers[];
                      #define PRISM_PUSH_CONSTANTS layout(push_constant, std430) uniform PrismPushConstants
                      #define PRISM_TEXTURE_2D(name)
                      #define PRISM_TEXTURE_CUBE(name)
                      #define prismTexture2D(name, textureIndex, samplerIndex) nonuniformEXT(sampler2D(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)]))
                      #define prismTextureCube(name, textureIndex, samplerIndex) nonuniformEXT(samplerCube(prismTexturesCube[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)]))
                      #define prismTexture2DShadow(textureIndex, samplerIndex) nonuniformEXT(sampler2DShadow(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)]))
                      #define prismTexture3D(textureIndex, samplerIndex) nonuniformEXT(sampler3D(prismTextures3D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)]))
                      #define prismTextureArray(textureIndex, samplerIndex) nonuniformEXT(sampler2DArray(prismTextures2DArray[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)]))
                      #define prismUTexture2D(textureIndex) prismUTextures2D[nonuniformEXT(textureIndex)]
                      #define prismTexture2DMS(textureIndex) prismTextures2DMS[nonuniformEXT(textureIndex)]
                      #define PRISM_BUFFER(block) layout(std430, set = 0, binding = 2) buffer block
                      #define PRISM_BUFFER_INSTANCE(name) name[]
                      #define prismBuffer(name, index) name[nonuniformEXT(index)]

                      """

// The part of the prelude for storage textures, on a device with `storageTextures`: a shader
// declares an array of the storage images of one format and shape with `PRISM_IMAGE`, and indexes
// it with `prismImage`.
const VulkanImagePrelude = """
                           #define PRISM_STORAGE_TEXTURES 1
                           #define PRISM_IMAGE(format, type, name) layout(set = 0, binding = 3, format) uniform type name[]
                           #define prismImage(name, index) name[nonuniformEXT(index)]

                           """

// The part of the prelude for ray queries, on a device with `rayQuery`: a shader declares the
// array of top level acceleration structures with `PRISM_ACCELERATION_STRUCTURES`, and indexes it
// with a dynamically uniform index.
const VulkanRayQueryPrelude = """
                              #extension GL_EXT_ray_query : require
                              #define PRISM_RAY_QUERY 1
                              #define PRISM_ACCELERATION_STRUCTURES(name) layout(set = 0, binding = 4) uniform accelerationStructureEXT name[]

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
                        value += textureLod(prismTexture3D(indices.x, indices.y), vec3(0.0), 0.0);
                        value += textureLod(prismTextureArray(indices.x, indices.y), vec3(0.0), 0.0);
                        value.x += float(texelFetch(prismUTexture2D(indices.x), ivec2(0), 0).x);
                        value += texelFetch(prismTexture2DMS(indices.x), ivec2(0), 0);
                        value.x += float(prismBuffer(prismProbeBuffers, indices.z).prismProbeWords[0]);
                    #ifdef PRISM_STORAGE_TEXTURES
                        value += imageLoad(prismImage(prismProbeImages, indices.w), ivec2(0));
                    #endif
                    #ifdef PRISM_RAY_QUERY
                        rayQueryEXT query;
                        rayQueryInitializeEXT(query, prismProbeStructures[indices.w], gl_RayFlagsNoneEXT, 0xFF, vec3(0.0), 0.0, vec3(1.0), 1.0);
                        rayQueryProceedEXT(query);
                        value.x += rayQueryGetIntersectionTypeEXT(query, false) == gl_RayQueryCommittedIntersectionNoneEXT ? 0.0 : 1.0;
                    #endif
                        return value;
                    }

                    """

// Declarations of the probe for the optional tables, before [[VulkanProbe]].
const VulkanProbeImages     = "PRISM_IMAGE(rgba8, image2D, prismProbeImages);\n"
const VulkanProbeStructures = "PRISM_ACCELERATION_STRUCTURES(prismProbeStructures);\n"

const VulkanProbeVertex   = "void main() { gl_Position = prismProbeRead(); }\n"
const VulkanProbeFragment = "layout(location = 0) out vec4 prismProbeColor;\nvoid main() { prismProbeColor = prismProbeRead(); }\n"
const VulkanProbeCompute  = "layout(local_size_x = 1) in;\nvoid main() { prismBuffer(prismProbeBuffers, 0).prismProbeWords[1] = uint(prismProbeRead().x); }\n"

// Bytes of the null buffer behind index zero of the buffer table.
const VulkanNullBufferSize = 65536_u64

// A buffer and its memory, before it becomes a resource.
struct VulkanRawBuffer
{
    buffer:     VkBuffer
    allocation: VulkanAllocation
}

// Returns `text` with its `#version` line replaced by `prelude`: the version line of the device
// and the Vulkan prelude.
func vulkanSource(text: string, prelude: string)->String
{
    var result = String.from(prelude)
    var body   = text
    var index  = 0_u64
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
    // Returns one stage of Prism GLSL as the device compiles it: the device's version line and
    // prelude, then the text.
    mtd stageText(text: string)->String fail
    {
        if not text.count
        {
            fail Errors.BadParameterError{"the Vulkan device compiles GLSL, and the pipeline has none for one of its stages"}
        }

        return vulkanSource(text, .prelude)
    }

    // Returns a task or mesh stage of Prism GLSL as the device compiles it: the device's version
    // line, the mesh shader extension and the prelude, then the text.
    mtd meshStageText(text: string)->String fail
    {
        if not .meshShaders
        {
            fail Errors.BadParameterError{"the device has no mesh shaders"}
        }

        return vulkanSource(text, .meshPrelude)
    }

    // Returns the cook source of a stage whose text [[VulkanDevice.stageText]] returned.
    mtd stageSource(glsl: string, stage: Vulkan.Shader.Stage, fileName: string)->Vulkan.Shader.Source
        where result from me or glsl or fileName
    {
        // The driver has less to read. The optimizer shares the large functions, since a driver that
        // gets a copy for each call takes much longer to compile a traced shader.
        return {text: glsl, stage: stage, fileName: fileName, dialect: .Implicit, compileOptions: {optimization: .Performance}, features: .shaderFeatures}
    }

    // Returns the SPIR-V of `source`, loading it from a tier or compiling it on the calling
    // thread. The pipeline name identifies failures independently of the stage's cache key.
    mtd loadStage(source: Vulkan.Shader.Source, name: string, blocking = true)->Array!{u32} fail
    {
        var stageWork = .beginPipelineWork("Load pipeline SPIR-V")
        var cooked    = .shaderCache.cook(source)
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

        return #move cooked.words
    }

    // Checks that the resources of every stage are the tables and that the push constants fit.
    //
    // The stages are read one by one, and not merged: the texture shapes alias one binding, so a
    // stage that indexes one shape declares a runtime array where the unused shape keeps the one
    // element the compiler gives an unsized array, which [[Prism.Vulkan.Shader.Layout.merge]] refuses.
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
        // A mesh pipeline runs its task stage, when it has one, and its mesh stage in place of the
        // vertex stage, and reads no vertex input.
        let meshed     = pipeline.mesh != cast(VkShaderModule, 0)
        var stages: [3] VkPipelineShaderStageCreateInfo
        var stageCount = 0_u32
        if meshed
        {
            if pipeline.task != cast(VkShaderModule, 0)
            {
                stages[stageCount] = {stage: .VK_SHADER_STAGE_TASK_BIT_EXT, module: pipeline.task, pName: "main".buffer}
                stageCount         += 1
            }

            stages[stageCount] = {stage: .VK_SHADER_STAGE_MESH_BIT_EXT, module: pipeline.mesh, pName: "main".buffer}
        }
        else
        {
            stages[stageCount] = {stage: .VK_SHADER_STAGE_VERTEX_BIT, module: pipeline.vertex, pName: "main".buffer}
        }

        stages[stageCount + 1] = {stage: .VK_SHADER_STAGE_FRAGMENT_BIT, module: pipeline.fragment, pName: "main".buffer}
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
        if pipeline.colorWrite
        {
            blendAttachment.colorWriteMask = .VK_COLOR_COMPONENT_R_BIT |
                                             .VK_COLOR_COMPONENT_G_BIT |
                                             .VK_COLOR_COMPONENT_B_BIT |
                                             .VK_COLOR_COMPONENT_A_BIT
        }

        if pipeline.blend != .Opaque
        {
            let destination = pipeline.blend == .Alpha ? VkBlendFactor.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA : VkBlendFactor.VK_BLEND_FACTOR_ONE
            blendAttachment.blendEnable         = VK_TRUE
            blendAttachment.srcColorBlendFactor = .VK_BLEND_FACTOR_ONE
            blendAttachment.dstColorBlendFactor = destination
            blendAttachment.colorBlendOp        = .VK_BLEND_OP_ADD
            blendAttachment.srcAlphaBlendFactor = .VK_BLEND_FACTOR_ONE
            blendAttachment.dstAlphaBlendFactor = destination
            blendAttachment.alphaBlendOp        = .VK_BLEND_OP_ADD
        }

        // A depth pass has no color image: its variant has no color format and draws none. Every
        // color image blends and writes alike.
        var blendAttachments: [MaxColorImages] VkPipelineColorBlendAttachmentState
        for index in colors.count
        {
            blendAttachments[index] = blendAttachment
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
            .pipelineCacheLock.lockShared()
            defer .endDriverBuild()
            try check(.vkd.vkCreateGraphicsPipelines(.device, .pipelineCache, 1, ref info, null, ref result), "vkCreateGraphicsPipelines")
        }

        .nameObject(.VK_OBJECT_TYPE_PIPELINE, cast(u64, result), pipeline.name)
        pipeline.variants.add(VulkanVariant{colors, samples, depth, result})
        return result
    }

    // Derives the bindless tables and the push constants from the prelude, then creates the
    // descriptor set every command buffer binds.
    mtd createTables() fail
    {
        var properties12: VkPhysicalDeviceVulkan12Properties
        var properties = VkPhysicalDeviceProperties2{pNext: ref properties12}
        .vki.vkGetPhysicalDeviceProperties2(.physical, ref properties)
        var limits: [DescriptorTableCount] u32
        limits[cast(u32, DescriptorKind.Texture)] = Math.min(properties12.maxDescriptorSetUpdateAfterBindSampledImages, properties12.maxPerStageDescriptorUpdateAfterBindSampledImages)
        limits[cast(u32, DescriptorKind.Sampler)] = Math.min(properties12.maxDescriptorSetUpdateAfterBindSamplers, properties12.maxPerStageDescriptorUpdateAfterBindSamplers)
        limits[cast(u32, DescriptorKind.Buffer)]  = Math.min(properties12.maxDescriptorSetUpdateAfterBindStorageBuffers, properties12.maxPerStageDescriptorUpdateAfterBindStorageBuffers)
        if .storageImages
        {
            limits[cast(u32, DescriptorKind.StorageTexture)] = Math.min(properties12.maxDescriptorSetUpdateAfterBindStorageImages, properties12.maxPerStageDescriptorUpdateAfterBindStorageImages)
        }

        if .rayQuery
        {
            var accelProperties = VkPhysicalDeviceAccelerationStructurePropertiesKHR{}
            var properties2     = VkPhysicalDeviceProperties2{pNext: ref accelProperties}
            .vki.vkGetPhysicalDeviceProperties2(.physical, ref properties2)
            limits[cast(u32, DescriptorKind.AccelerationStructure)] = Math.min(accelProperties.maxDescriptorSetUpdateAfterBindAccelerationStructures, accelProperties.maxPerStageDescriptorUpdateAfterBindAccelerationStructures)
        }

        // All tables are visible to every stage and come from the same update-after-bind pool.
        // Apply the shared budget before each binding's own limit.
        let tables = 3_u32 + cast(u32, .storageImages) + cast(u32, .rayQuery)
        let budget = Math.min(properties12.maxPerStageUpdateAfterBindResources, properties12.maxUpdateAfterBindDescriptorsInAllPools)
        let share  = Math.min(MaxTableEntries, budget / tables)
        for limit, index in limits
        {
            .tableSizes[index] = Math.min(share, limit)
        }

        // The version line and the prelude every stage starts with, for the features of the device.
        // The features also enter every shader key, apart from the text they select.
        // The task and mesh stages declare their extension before the declarations.
        let version = .rayQuery ? "#version 460\n" : "#version 450\n"
        var body    = String.from(VulkanPrelude)
        if .storageImages
        {
            body += VulkanImagePrelude
        }

        if .rayQuery
        {
            body += VulkanRayQueryPrelude
        }

        .shaderFeatures = Format.toString("storageImages=% rayQuery=%", .storageImages, .rayQuery)
        .prelude        = String.from(version)
        .prelude        += body
        .meshPrelude    = String.from(version)
        .meshPrelude    += "#extension GL_EXT_mesh_shader : require\n"
        .meshPrelude    += body

        var probe = .prelude
        if .storageImages
        {
            probe += VulkanProbeImages
        }

        if .rayQuery
        {
            probe += VulkanProbeStructures
        }

        probe += VulkanProbe
        var reflections: [ProbeStageCount] Vulkan.Shader.Reflection
        let stages:      [ProbeStageCount] Vulkan.Shader.Stage = [.Vertex, .Fragment, .Compute]
        let mains:       [ProbeStageCount] string = [VulkanProbeVertex, VulkanProbeFragment, VulkanProbeCompute]
        for index in ProbeStageCount
        {
            var text = probe
            text += mains[index]
            let words = try .loadStage(.stageSource(text, stages[index], "prism-tables"), "prism-tables")
            reflections[index] = try Vulkan.Shader.Reflection.parse(words.toSlice())
        }

        // The task and mesh stages see the tables and the push constants as the others do. They
        // are added to the layout rather than probed, so that a program whose baked shaders hold no
        // mesh stage still opens.
        var layout = try Vulkan.Shader.Layout.merge(reflections)
        if .meshShaders
        {
            layout.addStages(.Task | .Mesh)
        }

        var counts: Array!{RuntimeDescriptorCount}
        var sizes:  Array!{VkDescriptorPoolSize}
        for binding in layout.bindings
        {
            let count = .tableSizes[binding.binding]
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

        if .tableNext[table] >= .tableSizes[table]
        {
            fail Swag.SystemError{Errors.mkString(Format.toString("the bindless table % is full (% entries, % free)", kind, .tableNext[table], .tableFree[table].count))}
        }

        let result = .tableNext[table]
        .tableNext[table] += 1
        return result
    }
}
