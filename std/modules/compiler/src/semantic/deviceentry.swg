#global internal
#global namespace Semantic

using Core

// ------------------------------------------------------------------------------------------------
// Entry points of a device

// Writes the functions that a device starts, with what they need, and describes them in the module.
//
// These are the ones that `places` names, or all of them when it names none.
func lowerShaders(program: *Program, places: [..] const ShaderPlace)
{
    if places.count != 0
    {
        let marked = #move program.shaders
        for place in places
        {
            for index in marked where program.function(index).unit == program.placed[place.source] and program.function(index).node == place.node
            {
                program.shaders.add(index)
            }
        }
    }

    var described: Array!{IrShader}
    for index in program.shaders
    {
        described.add(IrShader{})
        if describeShader(program, index, described.backPtr())
        {
            discard targetOf(program, index)
        }
    }

    lowerNeeded(program)
    for index, i in program.shaders where program.function(index).target != NoValue and program.errors == 0
    {
        described[i].function = program.function(index).target
        program.module.device.shaders.add(#move described[i])
    }

    for table in program.tables
    {
        program.module.device.resources.add(IrResource{table.kind, table.set, table.binding, table.element == Native.Invalid ? NoValue : layoutOf(program, table.element), table.format, table.shape, table.isInteger})
    }
}

// Leaves out the functions that no shader reaches.
//
// A name that the runtime has too brings all of it, for a program that uses the scope `Swag`.
func keepShaders(module: *IrModule)
{
    var kept: Array!{u32}
    for ref shader in module.device.shaders
    {
        kept.add(shader.function)
    }

    // A device has nothing to report a trap to.
    module.trapped     = NoValue
    module.interpreted = 0
    module.sources     = 0
    let moved = removeUnusedFunctions(module, kept.toSlice(), dropsData: true, workers: 1)
    for ref shader in module.device.shaders
    {
        shader.function = moved[shader.function]
    }
}

// Describes a function that a device starts, or reports why it cannot start it.
private func describeShader(program: *Program, index: u32, result: *IrShader)->bool
{
    resolveSignature(program, index)
    let info = deref program.function(index)
    if info.signatureState == .Failed
    {
        return false
    }

    let wrong = readShader(program, index, result)
    if wrong.count != 0
    {
        program.report(info.unit, .SemaErrShaderRefused, info.node, {"what", wrong})
    }

    return wrong.count == 0
}

// Does the same, and returns what is wrong, or nothing.
private func readShader(program: *Program, index: u32, result: *IrShader)->string
{
    let info = deref program.function(index)
    if info.generic != 0
    {
        return "a generic entry point"
    }

    if info.isFallible
    {
        return "an entry point that can fail"
    }

    if info.isMethod
    {
        return "a method as its entry point"
    }

    let uses  = info.attributes.uses
    let stage = numbersOf(program, uses, "Shader")
    if stage.count != 1 or stage[0] >= #typeof(IrStage).values.count
    {
        return "a stage that is not known"
    }

    let code = cast(u8, stage[0])
    result.stage      = deref cast(*const IrStage, ref code)
    result.testsEarly = hasAttribute(program, ref info.attributes, "EarlyDepthTest")
    result.workgroup  = [1, 1, 1]
    for count, i in numbersOf(program, uses, "Workgroup") where i < 3 and count != 0
    {
        result.workgroup[i] = count
    }

    // The address of what it returns comes first, when it is not a number.
    let inMemory = returnsInMemory(program, info.returnType)
    if inMemory
    {
        let wrong = addOutputs(program, info, result)
        if wrong.count != 0
        {
            return wrong
        }
    }

    for i in info.paramCount
    {
        let wrong = addParameter(program, info, i, result)
        if wrong.count != 0
        {
            return wrong
        }
    }

    if not inMemory and info.returnType != Native.Void
    {
        return addOutputs(program, info, result)
    }

    return result.stage == .Vertex and info.returnType == Native.Void ? "a vertex entry point that gives no position" : ""
}

// Describes a parameter of an entry point, and returns what is wrong with it, or nothing.
private func addParameter(program: *Program, info: FunctionInfo, index: u32, result: *IrShader)->string
{
    let param = deref ref program.params[info.firstParam + index]
    if program.types.storageKind(param.type) != .Struct
    {
        return "a parameter that is not a structure in its entry point"
    }

    completeType(program, param.type)
    let isChosen = hasUse(program, param.uses, "Specialize")
    let isInput  = not isChosen and (hasUse(program, param.uses, "StageInput") or hasStageField(program, param.type))
    let memory: IrShaderMemory = isChosen ? .Specialization : isInput ? .Inputs : .Constants
    if result.layoutOf(memory) != NoValue
    {
        return isChosen
               ? "two parameters for its specialization"
               : isInput ? "two parameters for what the previous stage gives" : "two parameters for its push constants"
    }

    if isInput and result.stage != .Vertex and result.stage != .Fragment
    {
        return "what a previous stage gives, since nothing comes before a compute entry point"
    }

    let layout = layoutOf(program, param.type)
    if layout == NoValue
    {
        return isInput
               ? "an input with something else than numbers, vectors and arrays"
               : isChosen
               ? "a specialization with something else than numbers, vectors, arrays and structures"
               : "push constants with something else than numbers, vectors, arrays and structures"
    }

    let first = cast(u32, program.module.device.fields.count)
    result.parameters.add(IrShaderParameter{memory, layout, first})
    return isInput ? addFields(program, param.type, layout, .Inputs, result.stage) : ""
}

// Describes what an entry point returns, and returns what is wrong with it, or nothing.
private func addOutputs(program: *Program, info: FunctionInfo, result: *IrShader)->string
{
    if result.stage != .Vertex and result.stage != .Fragment
    {
        return "a compute entry point that returns a value"
    }

    let type   = info.returnType
    let layout = layoutOf(program, type)
    if layout == NoValue
    {
        return "an output with something else than numbers, vectors and arrays"
    }

    let first = cast(u32, program.module.device.fields.count)
    result.parameters.add(IrShaderParameter{.Outputs, layout, first})
    if program.types.storageKind(type) == .Struct
    {
        return addFields(program, type, layout, .Outputs, result.stage)
    }

    // A lone value is the first color.
    program.module.device.fields.add(IrStageField{})
    return result.stage == .Vertex ? "a vertex entry point that gives no position" : ""
}

// Describes the fields of a structure that goes from a stage to the next one, and returns what is wrong, or nothing.
private func addFields(program: *Program, type: TypeId, layout: u32, memory: IrShaderMemory, stage: IrStage)->string
{
    let shape       = deref program.types.structOf(type)
    let whole       = program.module.device.layouts[layout]
    var next        = 0_u32
    var hasPosition = false
    for i in shape.fieldCount
    {
        let field  = program.types.fields[shape.firstField + i]
        let member = program.module.device.members[whole.first + i]
        let part   = program.module.device.layouts[member.layout]
        let given  = numbersOf(program, field.uses, "ShaderField")
        var added: IrStageField
        if given.count == 2 and given[0] < #typeof(IrFieldRole).values.count
        {
            let code = cast(u8, given[0])
            added.role = deref cast(*const IrFieldRole, ref code)
        }

        let number = part.kind == .Array ? program.module.device.layouts[part.element] : part
        if number.kind == .Structure or number.kind == .Array or sizeOf(number.type) != 4
        {
            return "a field that goes from a stage to another one and is not a number of 32 bits, a vector or an array of them"
        }

        let isPosition = added.role == .Position or added.role == .StrictPosition
        hasPosition = hasPosition or isPosition
        if isPosition and (part.kind != .Vector or part.type != .F32 or part.count != 4)
        {
            return "a position that is not a vector of four floats"
        }

        if isPosition and memory == .Outputs and stage == .Fragment
        {
            return "a position in what a fragment entry point gives"
        }

        if added.role == .Depth and (memory != .Outputs or stage != .Fragment or part.kind != .Scalar or part.type != .F32)
        {
            return "a depth that is not a float that a fragment entry point gives"
        }

        if hasLocation(added.role)
        {
            // Integers are the same for the whole triangle.
            added.role     = number.type != .F32 ? .Flat : added.role
            added.location = given.count == 2 and given[1] != Swag.U32.Max ? given[1] : next
            next           = added.location + (part.kind == .Array ? part.count : 1)
        }

        program.module.device.fields.add(added)
    }

    return stage == .Vertex and memory == .Outputs and not hasPosition ? "a vertex entry point that gives no position" : ""
}

// Returns whether a structure says what one of its fields is for the stages of a device.
private func hasStageField(program: *Program, type: TypeId)->bool
{
    let shape = deref program.types.structOf(type)
    for i in shape.fieldCount
    {
        if hasUse(program, program.types.fields[shape.firstField + i].uses, "ShaderField")
        {
            return true
        }
    }

    return false
}

private func hasUse(program: *const Program, uses: u32, name: string)->bool
{
    var attributes: Attributes
    attributes.uses = uses
    return hasAttribute(program, ref attributes, name)
}

// Returns the numbers that an attribute of the runtime gives to its parameters, or nothing when `uses` does not have it.
private func numbersOf(program: *Program, uses: u32, name: string)->Array!{u32}
{
    var result: #returntype
    var item = uses
    while item != 0
    {
        let use = program.attributeUses[item - 1]
        if use.known != 0 and program.names.get(use.known) == name
        {
            resolveUse(program, item - 1)
            let known = program.attributeUses[item - 1]
            for i in known.valueCount
            {
                result.add(cast #wrap(u32, program.attributeValues[known.firstValue + i].value.bits))
            }

            return result
        }

        item = use.previous
    }

    return result
}
