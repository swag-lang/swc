#global #[Swag.StrictSafety]
#global public
#global namespace Vulkan

using Core

// Returns the Vulkan descriptor type of a resource kind reflected by [[Gpu.Vulkan.Shader.Reflection]].
func descriptorType(kind: Vulkan.Shader.ResourceKind)->VkDescriptorType
{
    switch kind
    {
    case .Sampler:               return .VK_DESCRIPTOR_TYPE_SAMPLER
    case .CombinedImageSampler:  return .VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
    case .SampledImage:          return .VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE
    case .StorageImage:          return .VK_DESCRIPTOR_TYPE_STORAGE_IMAGE
    case .UniformTexelBuffer:    return .VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER
    case .StorageTexelBuffer:    return .VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER
    case .UniformBuffer:         return .VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER
    case .StorageBuffer:         return .VK_DESCRIPTOR_TYPE_STORAGE_BUFFER
    case .InputAttachment:       return .VK_DESCRIPTOR_TYPE_INPUT_ATTACHMENT
    case .AccelerationStructure: return .VK_DESCRIPTOR_TYPE_ACCELERATION_STRUCTURE_KHR
    }
}

// Returns the Vulkan shader stages of a set of [[Gpu.Vulkan.Shader.Stage]] values.
func shaderStages(stages: Vulkan.Shader.StageFlags)->VkShaderStageFlags
{
    // The bits of Vulkan.Shader.StageFlags match VkShaderStageFlagBits by contract.
    return cast(VkShaderStageFlags, cast(u32, stages))
}

// Overrides the size of one runtime-sized descriptor array in a reflected layout.
struct RuntimeDescriptorCount
{
    public
    {
        set:     u32     // Descriptor set index.
        binding: u32     // Binding number within the set.
        count:   u32     // Number of entries to allocate for the array.
    }
}

// Options of [[Gpu.Vulkan.PipelineLayout.create]].
struct PipelineLayoutOptions
{
    public
    {
        // Default descriptor count of a runtime-sized array binding, such as a bindless texture table.
        //
        // Zero requires an entry in [[Gpu.Vulkan.PipelineLayoutOptions.runtimeArrayCounts]] for each array.
        // A runtime-sized binding is created partially bound,
        // updatable after bind and while unused entries are pending, which needs the matching
        // descriptor indexing features on the device. The runtime-sized array of highest binding number in its set also has a
        // variable count up to this value, as Vulkan allows for that binding only: allocate its
        // set with a `VkDescriptorSetVariableDescriptorCountAllocateInfo`.
        runtimeArrayCount: u32

        // Set index created for `vkCmdPushDescriptorSet` rather than allocated from a pool.
        //
        // The default names no set. A push descriptor set cannot hold runtime-sized arrays, and
        // needs `VK_KHR_push_descriptor` on the device.
        pushDescriptorSet: u32 = Swag.U32.Max

        // Per-binding counts for runtime-sized arrays. The first matching entry takes precedence
        // over [[Gpu.Vulkan.PipelineLayoutOptions.runtimeArrayCount]] and must have a positive count.
        runtimeArrayCounts: [..] const RuntimeDescriptorCount = []
    }
}

// The descriptor set layouts and pipeline layout of a pipeline, built from its reflection.
//
// One descriptor set layout is created per set index of the [[Gpu.Vulkan.Shader.Layout]], including empty
// sets below the highest one, and one push-constant range when the shaders read push constants.
// The owner destroys the layouts with [[Gpu.Vulkan.PipelineLayout.destroy]] before the device.
struct PipelineLayout
{
    public readonly
    {
        setLayouts: Array!{VkDescriptorSetLayout}     // Descriptor set layouts, by set index.
        layout:     VkPipelineLayout     // The pipeline layout over them.
    }
}

impl PipelineLayout
{
    // Creates the descriptor set layouts and the pipeline layout that `shaders` describes.
    //
    // Fails with a [[Gpu.Vulkan.ResultError]] when the device rejects a layout, or with a
    // [[Core.Errors.UnsupportedFormatError]] for a runtime-sized array with no positive descriptor
    // count or in the push descriptor set. Nothing is left created on failure.
    func create(vkd: DeviceTable, device: VkDevice, shaders: Vulkan.Shader.Layout, options: PipelineLayoutOptions = {})->PipelineLayout fail
    {
        var result: #returntype
        defer #fail result.destroy(vkd, device)

        for set in shaders.setCount
        {
            var bindings: Array!{VkDescriptorSetLayoutBinding}
            var flags:    Array!{VkDescriptorBindingFlags}
            var updateAfterBind = false
            let pushed = set == options.pushDescriptorSet
            for binding in shaders.bindings where binding.set == set
            {
                var count = binding.count
                var bindingFlags: VkDescriptorBindingFlags
                if count == 0
                {
                    count = options.runtimeArrayCount
                    for entry in options.runtimeArrayCounts where entry.set == set and entry.binding == binding.binding
                    {
                        count = entry.count
                        break
                    }

                    if count == 0 or pushed
                    {
                        fail Errors.UnsupportedFormatError{"A runtime-sized descriptor array requires a positive descriptor count and a set that supports allocation."}
                    }

                    bindingFlags = .VK_DESCRIPTOR_BINDING_PARTIALLY_BOUND_BIT |
                                   .VK_DESCRIPTOR_BINDING_UPDATE_AFTER_BIND_BIT |
                                   .VK_DESCRIPTOR_BINDING_UPDATE_UNUSED_WHILE_PENDING_BIT
                    updateAfterBind = true
                }

                #[Swag.Trusted("No immutable sampler is given, so the count goes with no block")]
                {
                    bindings.add({binding: binding.binding,
                                  descriptorType: descriptorType(binding.kind),
                                  descriptorCount: count,
                                  stageFlags: shaderStages(binding.stages)})
                }
                flags.add(bindingFlags)
            }

            // Bindings are sorted, so the last one has the highest number: the only one Vulkan lets
            // vary in count.
            if flags.count and flags.back().has(.VK_DESCRIPTOR_BINDING_UPDATE_AFTER_BIND_BIT)
            {
                flags[flags.count - 1] |= VkDescriptorBindingFlagBits.VK_DESCRIPTOR_BINDING_VARIABLE_DESCRIPTOR_COUNT_BIT
            }

            var setLayout: VkDescriptorSetLayout
            #[Swag.Trusted("Each count is that of the array it goes with, which Vulkan only reads during the call")]
            {
                with var flagsInfo: VkDescriptorSetLayoutBindingFlagsCreateInfo
                {
                    .bindingCount  = cast(u32, flags.count)
                    .pBindingFlags = flags.buffer
                }

                var layoutFlags: VkDescriptorSetLayoutCreateFlags
                if updateAfterBind
                {
                    layoutFlags = .VK_DESCRIPTOR_SET_LAYOUT_CREATE_UPDATE_AFTER_BIND_POOL_BIT
                }
                else if pushed
                {
                    layoutFlags = .VK_DESCRIPTOR_SET_LAYOUT_CREATE_PUSH_DESCRIPTOR_BIT_KHR
                }

                with var info: VkDescriptorSetLayoutCreateInfo
                {
                    .pNext        = updateAfterBind ? ref flagsInfo : null
                    .flags        = layoutFlags
                    .bindingCount = cast(u32, bindings.count)
                    .pBindings    = bindings.buffer
                }

                try check(vkd.vkCreateDescriptorSetLayout(device, ref info, null, ref setLayout), "vkCreateDescriptorSetLayout")
            }
            result.setLayouts.add(setLayout)
        }

        with var range: VkPushConstantRange
        {
            .stageFlags = shaderStages(shaders.pushConstants.stages)
            .offset     = shaders.pushConstants.offset
            .size       = shaders.pushConstants.size
        }

        #[Swag.Trusted("The set layout count is that of the array, and one range is given or none")]
        {
            with var info: VkPipelineLayoutCreateInfo
            {
                .setLayoutCount         = cast(u32, result.setLayouts.count)
                .pSetLayouts            = result.setLayouts.buffer
                .pushConstantRangeCount = range.size ? 1 : 0
                .pPushConstantRanges    = ref range
            }

            try check(vkd.vkCreatePipelineLayout(device, ref info, null, ref result.layout), "vkCreatePipelineLayout")
        }
        return result
    }

    // Destroys the pipeline layout and the descriptor set layouts. Repeated calls have no effect.
    mtd destroy(vkd: DeviceTable, device: VkDevice)
        where ends .setLayouts
    {
        if .layout != cast(VkPipelineLayout, 0)
        {
            vkd.vkDestroyPipelineLayout(device, .layout, null)
            .layout = cast(VkPipelineLayout, 0)
        }

        for setLayout in .setLayouts
        {
            vkd.vkDestroyDescriptorSetLayout(device, setLayout, null)
        }

        .setLayouts.clear()
    }
}
