#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Math

// Completes the interface of a stage from the code of its functions: the size of the arrays the
// shader leaves unsized, and the bindings and locations it leaves to the compiler, as glslang
// chooses them.
struct InterfacePass
{
    late unit:   *Unit
    late module: *ShaderModule
    sizes:       Array!{UnsizedArray}
    firstSizes:  Array!{u32}     // By global, place of its first entry in `sizes` plus one.
    taken:       Array!{ResourceSlot}
}

// An unsized array: a variable, or a member of a block when `member` is not [[Unassigned]].
private struct UnsizedArray
{
    variable:  Ref
    block:     TypeId
    member:    u32
    length:    u32      // One more than the greatest constant index.
    isDynamic: bool     // An index is no constant: the array stays without a size.
}

private struct ResourceSlot
{
    set:     u32
    binding: u32
}

impl InterfacePass
{
    mtd run(unit: *Unit)
        where .module keeps unit
        where .unit keeps unit
        where ends .firstSizes
        where ends .sizes
        where ends .taken
        where ends any ShaderModule.types.members
        where ends any ShaderModule.types.types
    {
        let isImplicit   = unit.source.dialect == .Implicit
        let mapsBindings = isImplicit or unit.source.compileOptions.autoBindUniforms
        .unit   = unit
        .module = unit.module
        .sizes.clear()
        .taken.clear()
        if unit.stream.invariantFrom != Unassigned
        {
            .makeOutputsInvariant()
        }

        .findUnsized()
        if .sizes.count or mapsBindings
        {
            .readUses()
            .sizeArrays()
        }

        if mapsBindings
        {
            .assignBindings()
        }

        if isImplicit or unit.source.compileOptions.autoMapLocations
        {
            .assignLocations()
        }
    }

    // Applies `#pragma STDGL invariant(all)`: to the outputs that follow it, and to the built-in ones.
    private mtd makeOutputsInvariant()
    {
        let types = ref .module.types
        for ref variable, index in .module.globals where variable.kind == .Variable and variable.storage == .Output
        {
            if not variable.isBlock
            {
                if index >= .module.firstInvariant or variable.builtIn != Unassigned
                {
                    variable.flags |= .Invariant
                }

                continue
            }

            let type      = types.get(variable.type)
            let block     = type.kind == .Struct ? type : types.get(type.element)
            let isBuiltin = types.members[block.first].builtIn != Unassigned
            if index >= .module.firstInvariant or isBuiltin
            {
                for member in block.length
                {
                    types.members[block.first + member].flags |= .Invariant
                }
            }
        }
    }

    // Lists the unsized arrays. The end of a storage buffer has no size, and is none of them.
    private mtd findUnsized()
    {
        let types = ref .module.types
        .firstSizes.resize(.module.globals.count)
        Memory.clear(.firstSizes.storage(), .firstSizes.count * #sizeof(u32))
        for index in .module.globals.count
        {
            let variable = ref .module.globals[index]
            if variable.kind != .Variable
            {
                continue
            }

            let id    = RefGlobal | cast(u32, index)
            let first = .sizes.count
            var type  = variable.type
            let kind  = types.get(type).kind
            if kind == .RuntimeArray
            {
                .sizes.add({variable: id, block: type, member: Unassigned})
            }

            if kind == .RuntimeArray or kind == .Array
            {
                type = types.get(type).element
            }

            if variable.isBlock and types.get(type).kind == .Struct
            {
                // The end of a storage buffer keeps no size.
                let count = types.get(type).length - (variable.storage == .StorageBuffer ? 1 : 0)
                for member in count where types.get(types.member(type, member).type).kind == .RuntimeArray
                {
                    .sizes.add({variable: id, block: type, member: member})
                }
            }

            if .sizes.count != first
            {
                .firstSizes[index] = cast(u32, first) + 1
            }
        }
    }

    // Reads the access chains of the unsized arrays, and marks the variables the entry point reaches.
    private mtd readUses()
    {
        let module = .module
        for ref variable in module.globals
        {
            variable.used = false
        }

        for index in module.functionCount
        {
            let function = ref module.functions[index]
            let words    = function.code.words.toSlice()
            if function.reachable
            {
                visitIds(words) #code
                {
                    if isGlobal(deref id)
                    {
                        module.globalAt(deref id).used = true
                    }
                }
            }

            if not .sizes.count
            {
                continue
            }

            // Words of an access chain before its indices: the opcode, the type, the result, the base.
            const ChainHead = 4_u64
            var at = 0_u64
            while at < words.count
            {
                let size = words[at] >> 16
                if words[at] & 0xFFFF == cast(u32, SpvOp.AccessChain) and isGlobal(words[at + 3])
                {
                    .readChain(words[at + 3], Swag.makeSlice(words.buffer + at + ChainHead, size - ChainHead))
                }

                at += size
            }
        }
    }

    private mtd readChain(variable: Ref, indices: [..] const u32)
    {
        if not .firstSizes[refIndex(variable)] or not indices.count
        {
            return
        }

        // The index of a member follows the one of the array of blocks, if any.
        let isBlock     = .module.types.get(.module.globalAt(variable).type).kind == .Struct
        let memberPlace = isBlock ? 0_u64 : 1
        for place in .firstSizes[refIndex(variable)] - 1 until cast(u32, .sizes.count) where .sizes[place].variable == variable
        {
            let entry = ref .sizes[place]
            if entry.member == Unassigned
            {
                .noteIndex(entry, indices[0])
            }
            else if memberPlace + 1 < indices.count and .module.constants.get(indices[memberPlace]).low == entry.member
            {
                .noteIndex(entry, indices[memberPlace + 1])
            }
        }
    }

    private mtd noteIndex(entry: *UnsizedArray, index: Ref)
    {
        if isConstant(index) and .module.constants.get(index).kind == .Scalar
        {
            entry.length = Math.max(entry.length, .module.constants.get(index).low + 1)
        }
        else
        {
            entry.isDynamic = true
        }
    }

    // Gives the arrays the size their constant indices ask for, one at least.
    private mtd sizeArrays()
    {
        let types = ref .module.types
        for entry in .sizes
        {
            let length = Math.max(entry.length, 1_u32)
            if entry.member != Unassigned
            {
                // A block with a layout takes it again from its source.
                let laidOut = types.get(entry.block).source
                let source  = laidOut ? laidOut : entry.block
                let element = types.get(types.member(source, entry.member).type).element
                let sized   = types.array(element, length)
                types.members[types.get(source).first + entry.member].type = sized
                if laidOut
                {
                    types.layOutAgain(entry.block)
                }
            }
            else if not entry.isDynamic and not .module.globalAt(entry.variable).isIndexed
            {
                .module.retype(entry.variable, types.array(types.get(entry.block).element, length))
            }
        }
    }

    // Numbers the resources without a binding: each takes the first number free in its set, in the
    // order of the declarations. The stated numbers are taken first. A resource that no code
    // reaches gets zero.
    private mtd assignBindings()
    {
        func isResource(variable: *const Global)->bool
        {
            return variable.kind == .Variable and
                   (variable.storage == .UniformConstant or
                    variable.storage == .Uniform or
                    variable.storage == .StorageBuffer)
        }

        for ref variable in .module.globals where isResource(variable) and variable.binding != Unassigned
        {
            .taken.add({variable.set == Unassigned ? 0 : variable.set, variable.binding})
        }

        for ref variable in .module.globals where isResource(variable) and variable.binding == Unassigned
        {
            variable.binding = 0
            if not variable.used
            {
                continue
            }

            let set = variable.set == Unassigned ? 0 : variable.set
            while .isTaken(set, variable.binding)
            {
                variable.binding += 1
            }

            .taken.add({set, variable.binding})
        }
    }

    private mtd const isTaken(set, binding: u32)->bool
    {
        for slot in .taken where slot.set == set and slot.binding == binding
        {
            return true
        }

        return false
    }

    // Numbers the inputs and the outputs without a location one after the other, whatever the
    // stated locations are.
    private mtd assignLocations()
    {
        let types      = ref .module.types
        let stage      = .module.stage
        var nextInput  = 0_u32
        var nextOutput = 0_u32
        for ref variable in .module.globals where variable.kind == .Variable and variable.location == Unassigned
        {
            let isInput = variable.storage == .Input
            if (not isInput and variable.storage != .Output) or variable.builtIn != Unassigned
            {
                continue
            }

            // The array over the vertices of a primitive takes no location.
            var type      = variable.type
            var isArrayed = stage == .TessellationControl
            if isInput and (stage == .Geometry or stage == .TessellationEvaluation)
            {
                isArrayed = true
            }

            if not isInput and stage == .Mesh
            {
                isArrayed = true
            }

            if isArrayed and not (variable.flags & .Patch) and types.get(type).kind == .Array
            {
                type = types.get(type).element
            }

            if types.get(type).kind == .Struct
            {
                let member = types.member(type, 0)
                if member.builtIn != Unassigned or (variable.isBlock and member.location != Unassigned)
                {
                    continue
                }
            }

            let next = isInput ? ref nextInput : ref nextOutput
            variable.location = deref next
            deref next        += types.locationCount(type)
        }
    }
}
