#global #[Swag.StrictSafety]
#global public
#global namespace Vulkan.Shader

using Core

// The descriptor bindings and push-constant range of a pipeline, merged from its stages.
//
// A backend creates one descriptor set layout per set index below [[Gpu.Vulkan.Shader.Layout.setCount]] and
// one pipeline layout from them and [[Gpu.Vulkan.Shader.Layout.pushConstants]].
struct Layout
{
    public readonly
    {
        bindings:      Array!{Binding}       // Bindings of every stage, sorted by set and binding.
        pushConstants: PushConstantRange     // Union of the push-constant ranges; size zero when none.
        setCount:      u32     // One more than the highest set index used, or zero.
    }
}

impl Layout
{
    // Merges the reflections of the stages of one pipeline.
    //
    // A binding that several stages declare appears once, with the union of their stages. Fails
    // when two stages declare the same set and binding with a different kind or array size.
    func merge(stages: [..] const Reflection)->Layout fail
    {
        var result: #returntype
        var first = Swag.U32.Max
        var end   = 0_u32
        for stage in stages
        {
            for binding in stage.bindings
            {
                result.setCount = Swag.max(result.setCount, binding.set + 1)
                if let existing = result.find(binding.set, binding.binding)
                {
                    if existing.kind != binding.kind or existing.count != binding.count
                    {
                        fail Errors.InvalidFormatError{"two shader stages declare one binding with different resources"}
                    }

                    existing.stages |= binding.stages
                    continue
                }

                result.bindings.add({binding.set, binding.binding, binding.kind, binding.count, binding.stages, binding.name, binding.dimension})
            }

            let range = stage.pushConstants
            if range.size
            {
                first = Swag.min(first, range.offset)
                end   = Swag.max(end, range.offset + range.size)
                result.pushConstants.stages |= range.stages
            }
        }

        if end
        {
            result.pushConstants.offset = first
            result.pushConstants.size   = end - first
        }

        result.bindings.sort(func(a, b: Binding)->s32 => compareSlots(a, b))
        return result
    }

    // Returns the layout of a descriptor set zero that holds `bindings`, sorted by binding, for shaders that read `pushConstants`.
    func ofTables(bindings: [..] const Binding, pushConstants: PushConstantRange)->Layout
    {
        var result: #returntype
        result.bindings.add(bindings)
        result.pushConstants = pushConstants
        result.setCount      = 1
        return result
    }

    private mtd find(set, binding: u32)->maybe *Binding
    {
        for ref existing in .bindings where existing.set == set and existing.binding == binding
        {
            return existing
        }

        return null
    }
}
