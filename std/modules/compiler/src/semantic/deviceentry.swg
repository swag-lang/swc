#global internal
#global namespace Semantic

using Core

// ------------------------------------------------------------------------------------------------
// Entry points of a device

// Writes the functions that a device starts, with what they need, and describes them in the module.
//
// These are the ones that `places` names, or all those that are not generic when it names none.
func lowerShaders(program: *Program, places: [..] const ShaderPlace)
{
    let marked = #move program.shaders
    for index in marked where places.count == 0 and program.function(index).generic == 0
    {
        program.shaders.add(index)
    }

    for ref place in places
    {
        for index in marked where isNamed(program, index, place)
        {
            let made = makeShader(program, index, place.arguments.toSlice())
            if made != NoValue
            {
                program.shaders.add(made)
            }

            break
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
    var started: Array!{u32}
    for index in program.shaders where program.function(index).target != NoValue
    {
        started.add(program.function(index).target)
    }

    refuseReached(program, started.toSlice())
    for index, i in program.shaders where program.function(index).target != NoValue and program.errors == 0
    {
        let target   = program.function(index).target
        let function = ref program.module.functions[target]
        nameShader(program, index, function)
        startPrivate(program, function)
        described[i].function = target
        program.module.device.shaders.add(#move described[i])
    }

    for table in program.tables
    {
        program.module.device.resources.add(IrResource{table.kind, table.set, table.binding, table.element == Native.Invalid ? NoValue : layoutOf(program, table.element), table.format, table.shape, table.isInteger})
    }
}

// Returns whether `place` is the function `index`.
private func isNamed(program: *Program, index: u32, place: *const ShaderPlace)->bool
{
    let info = ref program.functions[index]
    if place.name.length
    {
        let name = place.name.toString()
        return Slice.contains(cast([..] const u8, name), '.'_u8) ? program.fullName(info.symbol) == name : program.simpleName(info.symbol) == name
    }

    return info.unit == program.placed[place.source] and info.node == place.node
}

// Returns the function that some arguments make of a shader, or nothing when they are not those that it needs.
private func makeShader(program: *Program, index: u32, arguments: [..] const u64)->u32
{
    let info  = deref program.function(index)
    let count = info.generic == 0 ? 0_u32 : program.generics[info.generic - 1].paramCount
    if arguments.count != count
    {
        program.report(info.unit, .SemaErrShaderRefused, info.node, {"what", "another number of generic arguments than its parameters"})
        return NoValue
    }

    return count == 0 ? index : specializeWith(program, index, arguments)
}

// Tells the shaders that one generic function makes from each other: `trace!{true}`.
private func nameShader(program: *Program, index: u32, function: *IrFunction)
{
    for argument, i in argumentsOf(program, index)
    {
        function.name.append(i == 0 ? "!{" : ", ")
        function.name.append(argumentText(program, argument))
    }

    function.name.append(program.function(index).bindings != 0 ? "}" : "")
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
    if info.isFallible
    {
        return "an entry point that can fail"
    }

    if info.isMethod
    {
        return "a method as its entry point"
    }

    let uses  = info.attributes.uses
    let stage = shaderStage(program, uses)
    if stage == 0
    {
        return "a stage that is not known"
    }

    let given = program.attributeUses[stage - 1]
    result.stage      = deref unwrap shaderValue!{IrStage}(deviceAttribute(program, given))
    result.testsEarly = hasUse(program, uses, "EarlyDepthTest")
    result.strictFloat32 = hasUse(program, uses, "StrictFloat32")
    if result.strictFloat32
    {
        // Preserve the order of the operations before requesting their hardware behavior.
        program.function(index).attributes.flags |= .StrictFloat
    }

    result.workgroup  = [1, 1, 1]
    for i in given.valueCount
    {
        let count = cast(u32, program.attributeValues[given.firstValue + i].value.bits)
        if count == 0
        {
            return "a workgroup with a zero dimension"
        }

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

    if result.stage == .Mesh and (result.layoutOf(.Vertices) == NoValue or result.layoutOf(.Triangles) == NoValue)
    {
        return "a mesh entry point without a parameter for its vertices and one for its triangles"
    }

    let layouts    = ref program.module.device.layouts
    let primitives = result.layoutOf(.Primitives)
    if primitives != NoValue and layouts[primitives].count != layouts[result.layoutOf(.Triangles)].count
    {
        return "two arrays of different lengths for the triangles of a mesh"
    }

    return result.stage == .Vertex and info.returnType == Native.Void ? "a vertex entry point that gives no position" : ""
}

// Uses the same resolved stage attribute as readShader, including for a specialization.
func shaderStageName(program: *Program, index: u32)->string
{
    let stage = shaderStage(program, program.function(index).attributes.uses)
    return stage == 0 ? "" : deviceAttribute(program, program.attributeUses[stage - 1])
}

// Returns the host type of the push constants declared by an entry point.
func shaderPushType(program: *Program, index: u32)->TypeId
{
    resolveSignature(program, index)
    let info = deref program.function(index)
    if info.signatureState == .Failed
    {
        return Native.Invalid
    }

    for i in info.paramCount
    {
        let param = deref ref program.params[info.firstParam + i]
        if program.types.storageKind(param.type) == .Struct and shaderParameterMemory(program, param) == .Constants
        {
            return param.type
        }
    }

    return Native.Invalid
}

private func shaderParameterMemory(program: *Program, param: Parameter)->IrShaderMemory
{
    completeType(program, param.type)
    if hasUse(program, param.uses, "Specialize")
    {
        return .Specialization
    }

    return hasUse(program, param.uses, "StageInput") or hasStageField(program, param.type) ? .Inputs : .Constants
}

// Describes a parameter of an entry point, and returns what is wrong with it, or nothing.
private func addParameter(program: *Program, info: FunctionInfo, index: u32, result: *IrShader)->string
{
    let param = deref ref program.params[info.firstParam + index]
    if hasWorkgroups(result.stage) and
       result.stage != .Compute and
       program.types.kindOf(param.type) == .Pointer
    {
        return addShared(program, param.type, result)
    }

    if program.types.storageKind(param.type) != .Struct
    {
        return "a parameter that is not a structure in its entry point"
    }

    let memory   = shaderParameterMemory(program, param)
    let isChosen = memory == .Specialization
    let isInput  = memory == .Inputs
    if result.layoutOf(memory) != NoValue
    {
        return isChosen
               ? "two parameters for its specialization"
               : isInput ? "two parameters for what the previous stage gives" : "two parameters for its push constants"
    }

    if isInput and hasWorkgroups(result.stage)
    {
        return result.stage == .Mesh ? "what a task gives in a parameter that is not a pointer" : "what a previous stage gives, since nothing comes before a compute entry point"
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
    return isInput ? addFields(program, param.type, layout, .Inputs, result) : ""
}

// Describes a parameter that is the address of a memory that a task or a mesh shares with the stages around it, and
// returns what is wrong with it, or nothing.
private func addShared(program: *Program, type: TypeId, result: *IrShader)->string
{
    let pointer = deref program.types.get(type)
    let isRead  = pointer.flags & .Const != 0
    completeType(program, pointer.element)
    let target = deref program.types.get(pointer.element)
    let kind   = program.types.storageKind(pointer.element)
    var memory = IrShaderMemory.Payload
    var held   = pointer.element
    if result.stage == .Task ? isRead : not isRead and (kind != .Array or isVector(program, pointer.element))
    {
        return result.stage == .Task ? "a pointer to a constant in a task entry point" : "a pointer to something else than an array in what a mesh entry point gives"
    }

    if result.stage == .Mesh and not isRead
    {
        held = target.element
        completeType(program, held)
        memory = program.types.storageKind(held) != .Struct
                 ? .Triangles
                 : hasPosition(program, held) ? IrShaderMemory.Vertices : .Primitives
    }

    if result.layoutOf(memory) != NoValue
    {
        return "two parameters for the same thing that a stage gives to the next one"
    }

    let layout = layoutOf(program, pointer.element)
    if layout == NoValue
    {
        return "a pointer to something else than numbers, vectors, arrays and structures in its entry point"
    }

    let first = cast(u32, program.module.device.fields.count)
    result.parameters.add(IrShaderParameter{memory, layout, first})
    if memory == .Payload
    {
        return ""
    }

    let element = program.module.device.layouts[layout].element
    if memory != .Triangles
    {
        return addFields(program, held, element, memory, result)
    }

    program.module.device.fields.add(IrStageField{})
    let corners = program.module.device.layouts[element]
    return corners.kind == .Vector and corners.type == .I32 and corners.count == 3 ? "" : "triangles that are not vectors of three integers"
}

// Describes what an entry point returns, and returns what is wrong with it, or nothing.
private func addOutputs(program: *Program, info: FunctionInfo, result: *IrShader)->string
{
    if hasWorkgroups(result.stage)
    {
        return result.stage == .Compute ? "a compute entry point that returns a value" : "a task or a mesh entry point that returns a value"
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
        return addFields(program, type, layout, .Outputs, result)
    }

    // A lone value is the first color.
    program.module.device.fields.add(IrStageField{})
    return result.stage == .Vertex ? "a vertex entry point that gives no position" : ""
}

// Describes the fields of a structure that goes from a stage to the next one, and returns what is wrong, or nothing.
private func addFields(program: *Program, type: TypeId, layout: u32, memory: IrShaderMemory, result: *IrShader)->string
{
    let stage    = result.stage
    let shape    = deref program.types.structOf(type)
    let whole    = program.module.device.layouts[layout]
    let isMany   = memory == .Vertices or memory == .Primitives
    var next     = isMany ? result.locations : 0_u32
    var isPlaced = false
    for i in shape.fieldCount
    {
        let field  = program.types.fields[shape.firstField + i]
        let member = program.module.device.members[whole.first + i]
        let part   = program.module.device.layouts[member.layout]
        var added: IrStageField
        let location = stageField(program, field.uses, ref added.role)

        let number = part.kind == .Array ? program.module.device.layouts[part.element] : part
        if number.kind == .Structure or number.kind == .Array or sizeOf(number.type) != 4
        {
            return "a field that goes from a stage to another one and is not a number of 32 bits, a vector or an array of them"
        }

        let isPosition = added.role == .Position or added.role == .StrictPosition
        isPlaced = isPlaced or isPosition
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

        if added.role == .PointSize and (memory != .Outputs or stage != .Vertex or part.kind != .Scalar or part.type != .F32)
        {
            return "a point size that is not a float that a vertex entry point gives"
        }

        if added.role == .PrimitiveIndex and (memory != .Primitives or part.kind != .Scalar or part.type != .I32)
        {
            return "a primitive index that is not an integer that a mesh entry point gives to each triangle"
        }

        if added.role == .PerPrimitive and (memory == .Outputs or memory == .Vertices)
        {
            return "a value for a whole triangle in what a vertex or a fragment gives"
        }

        if hasLocation(added.role)
        {
            // Integers are the same for the whole triangle.
            added.role = memory == .Primitives ? .PerPrimitive :
                         number.type != .F32 and added.role != .PerPrimitive ? .Flat : added.role
            added.location = location != Swag.U32.Max ? location : next
            next = added.location + (part.kind == .Array ? part.count : 1)
        }

        program.module.device.fields.add(added)
    }

    // The vertices of a mesh and its triangles share the numbers.
    if isMany
    {
        result.locations = next
    }

    return stage == .Vertex and memory == .Outputs and not isPlaced ? "a vertex entry point that gives no position" : ""
}

// Returns whether a field of a structure is the place of a vertex.
private func hasPosition(program: *Program, type: TypeId)->bool
{
    let shape = deref program.types.structOf(type)
    for i in shape.fieldCount
    {
        var role: IrFieldRole
        discard stageField(program, program.types.fields[shape.firstField + i].uses, ref role)
        if role == .Position or role == .StrictPosition
        {
            return true
        }
    }

    return false
}

// Returns whether a structure says what one of its fields is for the stages of a device.
private func hasStageField(program: *Program, type: TypeId)->bool
{
    let shape = deref program.types.structOf(type)
    for i in shape.fieldCount
    {
        if shaderField(program, program.types.fields[shape.firstField + i].uses) != 0
        {
            return true
        }
    }

    return false
}

// A user attribute can have the same short name. Only a declaration of the runtime shader module counts.
private func deviceAttribute(program: *const Program, use: AttributeUse)->string
{
    if use.symbol == 0 or program.library.deviceUnit == 0 or program.symbols[use.symbol].unit != program.library.deviceUnit
    {
        return ""
    }

    return program.simpleName(use.symbol)
}

// Shader attributes share their names with the stages and field roles in the IR.
private func shaderValue!{T}(name: string)->maybe *const T
{
    for value in #typeof(T).values where (value.name orelse "") == name
    {
        return cast(*const T, unwrap value.value)
    }

    return null
}

// Defers deciding whether to emit a CPU body until the program has installed its using declarations.
func namesStage(program: *const Program, uses: u32)->bool
{
    for item in usesFrom(program, uses)
    {
        let use = program.attributeUses[item - 1]
        if use.known == 0 and shaderValue!{IrStage}(program.tokenText(use.unit, lastToken(program, use.unit, use.name))) != null
        {
            return true
        }
    }

    return false
}

func resolveShaders(program: *Program)
{
    let waiting = #move program.waitingShaders
    for index in waiting
    {
        let uses  = program.function(index).attributes.uses
        var stage = 0_u32
        for item in usesFrom(program, uses)
        {
            if program.attributeUses[item - 1].known == 0
            {
                resolveUse(program, item - 1)
                let use = program.attributeUses[item - 1]
                if shaderValue!{IrStage}(deviceAttribute(program, use)) != null
                {
                    if stage != 0
                    {
                        program.report(use.unit, .SemaErrShaderRefused, use.item, {"what", "two stages"})
                    }

                    stage = item
                }
            }
        }

        if stage != 0
        {
            program.function(index).isLazy = true
            program.shaders.add(index)
        }
        else if not program.function(index).isLazy and program.function(index).kind == .Normal
        {
            discard targetOf(program, index)
        }
    }
}

private func shaderStage(program: *const Program, uses: u32)->u32
{
    for item in usesFrom(program, uses)
    {
        let use = program.attributeUses[item - 1]
        if shaderValue!{IrStage}(deviceAttribute(program, use)) != null
        {
            return item
        }
    }

    return 0
}

func hasShaderStage(program: *const Program, uses: u32)->bool => shaderStage(program, uses) != 0

private func hasUse(program: *Program, uses: u32, name: string)->bool
{
    for item in usesFrom(program, uses)
    {
        resolveUse(program, item - 1)
        let use = program.attributeUses[item - 1]
        if deviceAttribute(program, use) == name
        {
            return true
        }
    }

    return false
}

private func shaderField(program: *Program, uses: u32)->u32
{
    var field = 0_u32
    for item in usesFrom(program, uses)
    {
        resolveUse(program, item - 1)
        let use = program.attributeUses[item - 1]
        if shaderValue!{IrFieldRole}(deviceAttribute(program, use)) != null
        {
            if field != 0
            {
                program.report(use.unit, .SemaErrShaderRefused, use.item, {"what", "two roles for one field"})
            }

            field = item
        }
    }

    return field
}

private func stageField(program: *Program, uses: u32, role: *IrFieldRole)->u32
{
    let index = shaderField(program, uses)
    if index == 0
    {
        return Swag.U32.Max
    }

    let field = program.attributeUses[index - 1]
    deref role = deref unwrap shaderValue!{IrFieldRole}(deviceAttribute(program, field))
    return field.valueCount == 0 ? Swag.U32.Max : cast(u32, program.attributeValues[field.firstValue].value.bits)
}
