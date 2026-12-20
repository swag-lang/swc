#global public
#global namespace Vulkan.Shader

using Core

// Gives one named resource a descriptor set and a binding, for [[Prism.Vulkan.Shader.Remap]].
struct BindingAssignment
{
    public
    {
        name:    string     // Block name of a uniform or storage block, variable name of any other resource.
        set:     u32        // Descriptor set index.
        binding: u32        // Binding index inside the set.
    }
}

// Gives one named input or output variable a location, for [[Prism.Vulkan.Shader.Remap]].
struct LocationAssignment
{
    public
    {
        name:     string     // Variable name.
        location: u32        // First location the variable occupies.
    }
}

// Renumbers the descriptor bindings and the interface locations of a SPIR-V module, by name.
//
// A compiler that numbers resources itself, as shaderc does for [[Prism.Vulkan.Shader.Dialect.Implicit]] sources,
// numbers each stage on its own, so the stages of one pipeline disagree. A remap gives every stage
// the numbers the pipeline decides, matching names the way a program link does: a uniform or
// storage block by its block name, any other resource and every interface variable by its
// variable name. Names a module does not declare are ignored, so one remap serves every stage.
// Slices are borrowed during the call.
//
// ```swag
// let blocks: [1] Vulkan.Shader.BindingAssignment = [{"Frame", 0, 0}]
// try Vulkan.Shader.Remap{bindings: blocks}.apply(words.toSlice())
// ```
struct Remap
{
    public
    {
        bindings: [..] const BindingAssignment  = []     // Set and binding of resources.
        inputs:   [..] const LocationAssignment = []     // Locations of input variables.
        outputs:  [..] const LocationAssignment = []     // Locations of output variables.
    }
}

impl Remap
{
    // Rewrites the decorations of `words` in place; the module keeps its size.
    //
    // Fails when the words are not a SPIR-V module, or when a named resource or variable of the
    // module has no binding or location decoration to rewrite.
    mtd const apply(words: [..] u32) fail
    {
        var parser = SpirvParser{words: words}
        try parser.scan()
        for id in parser.variables
        {
            let variable = parser.ids[id]
            switch words[variable.operand]
            {
            case Spv.StorageUniform, Spv.StorageUniformConstant, Spv.StorageStorageBuffer:
                let name = parser.resourceName(id)
                for assignment in .bindings where name == assignment.name
                {
                    if not variable.setAt or not variable.bindingAt
                    {
                        fail Errors.InvalidFormatError{"a SPIR-V resource to remap has no set and binding"}
                    }

                    words[variable.setAt]     = assignment.set
                    words[variable.bindingAt] = assignment.binding
                }

            case Spv.StorageInput, Spv.StorageOutput:
                let name = parser.literal(variable.nameAt)
                if name == ""
                {
                    continue
                }

                let assignments = words[variable.operand] == Spv.StorageInput ? .inputs : .outputs
                for assignment in assignments where name == assignment.name
                {
                    if not variable.locationAt
                    {
                        fail Errors.InvalidFormatError{"a SPIR-V interface variable to remap has no location"}
                    }

                    words[variable.locationAt] = assignment.location
                }
            }
        }
    }
}
