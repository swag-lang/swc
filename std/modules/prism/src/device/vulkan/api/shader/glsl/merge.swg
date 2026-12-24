#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Math

// Moves the types and constants of an overlay to the tables of its module.
//
// An entry moves when the code merged so far first names it. Functions merge in their order, so
// the tables of the module do not depend on which thread compiled which function.
struct OverlayMerge
{
    late module:    *ShaderModule
    late types:     *TypeTable     // The overlays.
    late constants: *ConstantTable
    typeIds:        Array!{TypeId}     // The type of the module for each one of the overlay, or zero.
    constantIds:    Array!{Ref}
}

impl OverlayMerge
{
    mtd bind(module: *ShaderModule, types: *TypeTable, constants: *ConstantTable)
        where .constants keeps constants
        where .module keeps module
        where .types keeps types
        where ends .constantIds
        where ends .typeIds
    {
        .module    = module
        .types     = types
        .constants = constants
        .typeIds.resize(types.types.count)
        .constantIds.resize(constants.constants.count)
        Memory.clear(.typeIds.storage(), .typeIds.count * #sizeof(TypeId))
        Memory.clear(.constantIds.storage(), .constantIds.count * #sizeof(Ref))
    }

    // Renames what the instructions of `function` name in the overlay.
    mtd merge(function: *FunctionIr)
        where ends any ShaderModule.constants.constants
        where ends any ShaderModule.constants.parts
    {
        .rename(function.variables.words.toSlice())
        .rename(function.code.words.toSlice())
    }

    private mtd rename(words: [..] u32)
    {
        visitIds(words) #code
        {
            if deref id & RefOverlay
            {
                deref id = .moveOver(deref id)
            }
        }
    }

    private mtd moveOver(id: Ref)->Ref
    {
        return id & RefKindMask == RefType ? .moveType(id) : .moveConstant(id)
    }

    private mtd moveType(id: TypeId)->TypeId
    {
        if not (id & RefOverlay)
        {
            return id
        }

        let known = .typeIds[refIndex(id)]
        if known
        {
            return known
        }

        let target = ref .module.types
        var type   = deref .types.get(id)
        var result: TypeId
        if type.kind == .Function
        {
            var parameters: Array!{TypeId}
            for index in type.length
            {
                parameters.add(.moveType(.types.parameter(id, index)))
            }

            result = target.function(.moveType(type.element), parameters.toSlice())
        }
        else if type.kind == .Struct
        {
            var members: Array!{TypeMember}
            for index in type.length
            {
                var member = deref .types.member(id, index)
                member.type = .moveType(member.type)
                members.add(member)
            }

            if type.distinct
            {
                result = target.structType(type.name, members.toSlice(), type.isBlock)
            }
            else
            {
                result = target.resultStruct(members[0].type, members[1].type)
            }
        }
        else
        {
            type.element   = .moveType(type.element)
            type.lengthRef = .moveConstant(type.lengthRef)
            result         = target.add(type)
        }

        .typeIds[refIndex(id)] = result
        return result
    }

    private mtd moveConstant(id: Ref)->Ref
    {
        if not (id & RefOverlay)
        {
            return id
        }

        let known = .constantIds[refIndex(id)]
        if known
        {
            return known
        }

        var constant = deref .constants.get(id)
        constant.type = .moveType(constant.type)
        var parts: Array!{Ref}
        for index in constant.count
        {
            let part = .constants.part(id, index)
            parts.add(isConstantOperand(constant, index) ? .moveConstant(part) : part)
        }

        let result = .module.constants.add(constant, parts.toSlice())
        .constantIds[refIndex(id)] = result
        return result
    }
}

// Returns whether part `index` of `constant` is a constant, and not a literal of its operation.
func isConstantOperand(constant: Constant, index: u32)->bool
{
    if constant.kind != .SpecOperation
    {
        return true
    }

    let shape = spvShape(constant.opcode)
    return index < shape.count ? shape.ids & (1_u32 << index) != 0 : shape.tail == .Ids
}

// Returns the bits of the 16-bit float below `value` in magnitude, as glslang rounds them.
private func halfBits(value: f32)->u32
{
    const MantissaShift = 13_u32     // Bits that a half loses.
    const HiddenBit     = 0x0080_0000_u32
    const Infinity      = 0x7C00_u32
    let bits     = cast #bit(u32, value)
    let sign     = (bits >> 16) & 0x8000
    let exponent = cast(s32, (bits >> 23) & 0xFF) - 127 + 15
    let mantissa = bits & (HiddenBit - 1)
    if exponent >= 31
    {
        let isNan = (bits >> 23) & 0xFF == 0xFF and mantissa != 0
        return sign | Infinity | (isNan ? (mantissa >> MantissaShift) | 1 : 0)
    }

    if exponent > 0
    {
        return sign | (cast(u32, exponent) << 10) | (mantissa >> MantissaShift)
    }

    // A denormal half, or zero.
    let shift = MantissaShift + 1 + cast(u32, -exponent)
    return shift < 25 ? sign | ((mantissa | HiddenBit) >> shift) : sign
}

impl ConstantTable
{
    // Rounds the value of each float constant to its type, and gives it the bits `OpConstant` takes.
    //
    // Constants that become equal are one from then on: `renamed` gets the [[Ref]] of each constant,
    // and the result tells whether one changed.
    mtd roundFloats(renamed: *Array!{Ref})->bool
        where ends renamed
    {
        const Float16Type = TypeTable.scalarType(.Float16)
        var changed = false
        .slots.clear()
        renamed.resize(.constants.count)
        for index in .constants.count
        {
            let constant = ref .constants[index]
            let parts    = Swag.makeSlice(.parts.storage() + constant.first, constant.count)
            if constant.kind == .Scalar or constant.kind == .Specialization
            {
                if constant.type == TypeFloat
                {
                    constant.low  = cast #bit(u32, cast(f32, f64Of(constant)))
                    constant.high = 0
                }
                else if constant.type == Float16Type
                {
                    constant.low  = halfBits(cast(f32, f64Of(constant)))
                    constant.high = 0
                }
            }
            else if changed
            {
                for ref part, place in parts where isConstantOperand(deref constant, cast(u32, place))
                {
                    deref part = renamed[refIndex(deref part)]
                }
            }

            let id = .rehash(cast(u32, index), parts)
            renamed[index] = id
            if id != RefConstant | cast(u32, index)
            {
                changed = true
            }
        }

        return changed
    }

    // Puts constant `index` back in the hash table, and returns the [[Ref]] of the first one equal to it.
    private mtd rehash(index: u32, parts: [..] const Ref)->Ref
    {
        let constant = ref .constants[index]
        let hash     = hashOf(constant, parts)
        for candidate in .slots.probe(hash) where .isSame(candidate, constant, parts)
        {
            return RefConstant | candidate
        }

        .slots.insert(hash, index)
        return RefConstant | index
    }
}

impl ShaderModule
{
    // Rounds the float constants once the front end no longer computes with them.
    mtd roundConstants(renamed: *Array!{Ref})
        where ends renamed
    {
        if not .constants.roundFloats(renamed)
        {
            return
        }

        func rename(renamed: *Array!{Ref}, words: [..] u32)
        {
            visitIds(words) #code
            {
                if isConstant(deref id)
                {
                    deref id = renamed[refIndex(deref id)]
                }
            }
        }

        for index in .functionCount
        {
            rename(renamed, .functions[index].variables.words.toSlice())
            rename(renamed, .functions[index].code.words.toSlice())
        }
    }
}
