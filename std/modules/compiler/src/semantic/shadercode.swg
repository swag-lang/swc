#global internal
#global namespace Semantic

using Core

// Asks for the code of a function that a device starts, for the program to hold it.
struct ShaderUse
{
    function: u32     // The function
    place:    u64 = NoData     // Place of its `Swag.ShaderCode` in the module data, or nothing when only its mistakes matter
    code:     u64 = NoData     // Index in shaderCode after device lowering
}

// Place of a shader without a record.
private const NoData = Swag.U64.Max

// Mirrors `Swag.ShaderCode`.
private struct CodeRecord
{
    name:                 string
    words:                [..] const u32
    stage:                u32
    workgroup:            [3] u32
    constantSize:         u32
    specializationSize:   u32
    arguments:            [..] const u64
    structures:           [..] const u64
    constantLayout:       u64
    specializationLayout: u64
    resources:            [..] const SpirvResource
    hasResourceInfo:      bool
    hasResourceTableInfo: bool
    inputs:               [..] const SpirvVarying
    outputs:              [..] const SpirvVarying
    hasVaryingInfo:       bool
    sourceFile:           string
    sourceLine:           u32
    sourceColumn:         u32
    parameterVariant:     maybe *const CodeRecord
}

// The selected entry and its argument in the original caller, before #code forwarding.
struct ShaderSelection
{
    unit: u32
    node: NodeId
    use:  u64
}

struct ShaderLink
{
    vertex, fragment: ShaderSelection
}

// Mirrors Swag.Shader.LinkedStages. The two pointers name the same records as
// separate calls to Shader.of, including for generic specializations.
private struct LinkedRecord
{
    vertex, fragment: *const CodeRecord
}

func lowerShaderLink(body: *Body, node, vertex, fragment, pushType: NodeId)->Operand
{
    let program = body.program
    let given   = pushType == 0 ? Native.Invalid : resolveType(body, pushType)
    if pushType != 0 and given == Native.Invalid
    {
        return Operand.error()
    }

    var link: ShaderLink
    let vs = namedShaderCode(body, vertex, given, pushType, "Vertex", ref link.vertex)
    if vs.isError()
    {
        return vs
    }

    let fs = namedShaderCode(body, fragment, given, pushType, "Fragment", ref link.fragment)
    if fs.isError()
    {
        return fs
    }

    let space = program.find(runtimeScope(program), program.names.intern("Shader"))
    let id    = program.find(space, program.names.intern("LinkedStages"))
    if id == 0
    {
        return body.unsupported(node, "a shader link without Swag.Shader.LinkedStages")
    }

    resolveSymbol(program, id)
    let type = program.symbols[id].type
    completeType(program, type)
    if program.types.sizeOf(type) != #sizeof(LinkedRecord)
    {
        return body.unsupported(node, "an incompatible Swag.Shader.LinkedStages layout")
    }

    if program.quiet == 0
    {
        program.shaderLinks.add(link)
    }

    let place = program.addData(#sizeof(LinkedRecord), #alignof(LinkedRecord))
    program.relocate(place + #offsetof(LinkedRecord.vertex), vs.bits)
    program.relocate(place + #offsetof(LinkedRecord.fragment), fs.bits)
    return Operand.data(program.types.pointerTo(type, .Const), place)
}

// Use the emitted interfaces, not the size or field names of the source structs.
// As in Gpu.checkGraphicsVaryings, only the fragment's interpolation matters.
private func checkShaderLinks(program: *Program)
{
    if program.errors != 0
    {
        return
    }

    for link in program.shaderLinks
    {
        let a = program.shaderUses[link.vertex.use].code
        let b = program.shaderUses[link.fragment.use].code
        if a == NoData or b == NoData
        {
            program.report(link.fragment.unit, .SemaErrShaderRefused, link.fragment.node, {"what", "linking stages without compiled interfaces"})
            continue
        }

        let vertex   = ref program.shaderCode[a]
        let fragment = ref program.shaderCode[b]
        for input in fragment.inputs
        {
            var reason = "no matching vertex output"
            if input.role == .PerPrimitive or (input.kind != 0 and input.role != .Flat)
            {
                reason = "invalid fragment interpolation"
            }
            else
            {
                for output in vertex.outputs where output.location == input.location
                {
                    reason = output.kind != input.kind or output.width != input.width or
                             output.lanes != input.lanes or output.arrayLength != input.arrayLength
                             ? "incompatible vertex and fragment types" : ""
                    break
                }
            }

            if reason.count
            {
                program.report(link.fragment.unit, .SemaErrShaderLink, link.fragment.node,
                               {"value", Format.toString("%", input.location)}, {"what", reason})
                break
            }
        }
    }

    program.shaderLinks.clear()
}

// Evaluates `Swag.shaderOf(function)`, whose record is filled by [[compileShaders]].
func lowerShaderOf(body: *Body, argument, pushType, stage: NodeId)->Operand
{
    let given = pushType == 0 ? Native.Invalid : resolveType(body, pushType)
    if pushType != 0 and given == Native.Invalid
    {
        return Operand.error()
    }

    var wanted = ""
    if stage != 0
    {
        let value = evaluateConstant(body, stage, runtimeType(body.program, "ShaderStage"), 0)
        if value.isError()
        {
            return Operand.error()
        }

        // ShaderCode.stage stores the ordinal of IrStage. Do not truncate a
        // forged enum value before checking it against the available stages.
        if value.bits >= #typeof(IrStage).values.count
        {
            return body.reject(.SemaErrShaderRefused, stage, {"what", "a stage outside Swag.Shader.Stage"})
        }

        wanted = unwrap #typeof(IrStage).values[value.bits].name
    }

    return namedShaderCode(body, argument, given, pushType, wanted)
}

private func namedShaderCode(body: *Body, argument: NodeId, given: TypeId, pushType: NodeId, wanted: string,
                             selection: maybe *ShaderSelection = null)->Operand
{
    let program  = body.program
    let tree     = body.tree()
    let hasGiven = tree.kindOf(argument) == .GenericArgListExpr
    let value    = evaluate(body, hasGiven ? tree.child(argument, Slot.GenericArgListExpr.What) : argument)
    if value.isError()
    {
        return value
    }

    if value.kind == .Code
    {
        let captured = body.codes[value.first]
        if captured.binders != 0 or captured.condition != 0 or captured.isLoop
        {
            return body.reject(.SemaErrShaderNotNamed, argument)
        }

        // Resolve a macro argument in its caller's scope without taking the function's CPU address.
        let site  = siteOf(body)
        let views = body.views.count
        openView(body, captured.site.resume, captured.site.view)
        let view = body.view
        enterSite(body, ref captured.site)
        body.view = view
        defer
        {
            enterSite(body, ref site)
            body.views.resize(views)
        }

        return namedShaderCode(body, captured.node, given, given != Native.Invalid ? captured.node : 0, wanted, selection)
    }

    if value.kind == .Functions
    {
        let choices = functionsNamed(body, value.first)
        for index in program.shaders where choices.count == 1 and program.symbols[choices[0]].index == index
        {
            if not hasGiven and program.function(index).generic == 0
            {
                return checkedShaderCode(body, index, argument, given, pushType, wanted, selection)
            }

            let arguments = hasGiven ? tree.childList(argument, Slot.GenericArgListExpr.Arguments) : []
            let function  = specializeAlone(body, index, arguments, argument)
            if function == NoValue
            {
                return Operand.error()
            }

            for kept in argumentsOf(program, function) where kept.kind != .Constant
            {
                return body.reject(.SemaErrShaderRefused, argument, {"what", "a generic argument that is not a number, a boolean or a value of an enumeration"})
            }

            return checkedShaderCode(body, function, argument, given, pushType, wanted, selection)
        }
    }

    return body.reject(.SemaErrShaderNotNamed, argument)
}

// Optional type checking happens before the signature is erased into a ShaderCode pointer.
private func checkedShaderCode(body: *Body, index: u32, argument: NodeId, given: TypeId, pushType: NodeId, wanted: string,
                               selection: maybe *ShaderSelection)->Operand
{
    let program = body.program
    if pushType != 0
    {
        let expected = shaderPushType(program, index)
        // Linked draws require the fragment push type. A vertex such as
        // Canvas.cover can omit it, but a declared type must agree.
        let optional = selection != null and wanted == "Vertex"
        if expected == Native.Invalid and not optional
        {
            return body.reject(.SemaErrShaderRefused, pushType, {"what", "a push constant binding because it declares no push constants"})
        }

        if expected != Native.Invalid and given != expected
        {
            return body.reject(.SemaErrShaderPushType, pushType, {"type", program.typeName(given)}, {"requested-type", program.typeName(expected)})
        }
    }

    if wanted.count != 0
    {
        let actual = shaderStageName(program, index)
        if actual != wanted
        {
            return body.reject(.SemaErrShaderStage, argument, {"what", actual}, {"expected", wanted})
        }
    }

    let type = runtimeType(program, "ShaderCode")
    let use  = shaderUse(program, index, type)
    if selection
    {
        deref selection = {body.unit, argument, use}
    }

    return Operand.data(program.types.pointerTo(type, .Const), program.shaderUses[use].place)
}

// Returns the generic arguments of a function, or nothing when it is not made from a generic one.
func argumentsOf(program: *Program, function: u32)->[..] const Operand
    where result from program
{
    let number = program.function(function).bindings
    if number == 0
    {
        return []
    }

    let instance = program.instances[number - 1]
    let first    = instance.firstArg
    return program.genericArgs.toSlice()[first until first + program.generics[instance.generic].paramCount]
}

// Returns whether some data is the record of a shader, whose content is not known yet.
func isShaderRecord(program: *const Program, place: u64)->bool
{
    for use in program.shaderUses where use.place == place
    {
        return true
    }

    return false
}

// Returns the use of a shader with a host-visible record.
private func shaderUse(program: *Program, function: u32, type: TypeId)->u64
{
    for use, i in program.shaderUses where use.function == function and use.place != NoData
    {
        return i
    }

    completeType(program, type)

    // Nothing reads it before it is filled, so that its value is not taken for the one of a constant.
    let place = program.addData(program.types.sizeOf(type), 8, isVariable: true)
    program.shaderUses.add(ShaderUse{function, place})
    return program.shaderUses.count - 1
}

// Compiles the shaders that the program names, and those of its own module, which it may only write.
//
// They are lowered as another program from the same sources, since the target changes what these mean. Nothing is done
// for a program that already has an error, or that has no shader.
func compileShaders(program: *Program, sources: [..] const LoweringSource, options: LoweringOptions)
{
    if program.machine.isDevice or
       program.errors != 0 or
       options.facts != null or
       options.proposal != null
    {
        return
    }

    let first = program.shaderCount
    let uses  = pendingShaders(program)
    if uses.isEmpty()
    {
        // A later part can link stages compiled by an earlier one.
        checkShaderLinks(program)
        return
    }

    var places: Array!{ShaderPlace}
    for use in uses
    {
        let info = ref program.functions[use.function]
        for unit, source in program.placed where unit == info.unit
        {
            var place = ShaderPlace{source: cast(u32, source), node: info.node}
            for argument in argumentsOf(program, use.function)
            {
                place.arguments.add(argument.bits)
            }

            places.add(#move place)
        }
    }

    if places.count != uses.count
    {
        return
    }

    var lowered = lowerDevice(sources,
                              {
                                  arch: .SpirV,
                                  shaders: places.toSlice(),
                                  modules: options.modules,
                                  config: options.config,
                                  configuration: options.configuration,
                                  tags: options.tags,
                                  cpu: options.cpu,
                                  system: options.system,
                                  workers: options.workers,
                                  canStop: options.canStop,
                                  contractsFloats: options.contractsFloats,
                                  hasTests: false,
                                  skipsValues: true},
                              program.parts)
    if lowered.errorCount != 0
    {
        return
    }

    var codes = compileLowered(ref lowered.module, options.workers)
    for ref code, i in codes
    {
        let use = uses[i]
        if code.failure.count != 0
        {
            reportShader(program, code)
        }
        else if use.place != NoData
        {
            let entry = program.function(use.function)
            let shader = lowered.module.device.shaders[i]
            writeCode(program, use, code, shader, entry.unit, entry.node)
            if shader.stage == .Compute and code.constantSize > PortablePushBytes
            {
                writeParameterVariant(program, use, code, ref lowered.module, cast(u32, i))
            }
        }

        program.shaderUses[first + i].code = program.shaderCode.count
        program.shaderCode.add(#move code)
    }

    checkShaderLinks(program)
}

// A separate physical entry preserves the original SPIR-V, layout and resource
// offsets for explicit pipelines. It comes from the same optimized function.
private func writeParameterVariant(program: *Program, use: ShaderUse, logical: *const SpirvShader, module: *IrModule, index: u32)
{
    let size = program.types.sizeOf(runtimeType(program, "ShaderCode"))
    if size < #sizeof(CodeRecord)
    {
        return
    }

    let physical = compileParameterShader(module, index, logical)
    if physical.words.isEmpty()
    {
        return
    }

    let place = program.addData(size, 8, isVariable: true)
    let entry = program.function(use.function)
    writeCode(program, {use.function, place}, ref physical, module.device.shaders[index], entry.unit, entry.node)
    program.relocate(use.place + #offsetof(CodeRecord.parameterVariant), place)
}

// Optimizes a module made for a device, and compiles each of its shaders.
func compileLowered(module: *IrModule, workers: u32)->Array!{SpirvShader}
{
    markConstants(module, workers)
    optimizeModule(module, .Full, workers)
    var codes: #returntype
    codes.resize(module.device.shaders.count)
    forEachIndex(codes.count, workers, func|module, ref codes|(i: u64)
    {
        codes[i] = compileShader(module, cast(u32, i))
    })

    return codes
}

// Returns the shaders to compile: those that the program names since the last time, and those of its own module.
//
// A generic one is only compiled for the arguments that the program names.
private func pendingShaders(program: *Program)->Array!{ShaderUse}
{
    var result: #returntype
    result.add(program.shaderUses.toSlice()[program.shaderCount until program.shaderUses.count])
    for index in program.shaders where program.function(index).generic == 0 and not program.units[program.function(index).unit].isLazy
    {
        var isKnown = false
        for use in program.shaderUses where use.function == index
        {
            isKnown = true
        }

        if not isKnown
        {
            // Another part of the program can still name it.
            let use = ShaderUse{index}
            program.shaderUses.add(use)
            result.add(use)
        }
    }

    program.shaderCount = program.shaderUses.count
    return result
}

// Reports what a device cannot do where the source asks for it.
private func reportShader(program: *Program, code: *const SpirvShader)
{
    var place = 0_u32
    for unit in program.placed where program.units[unit].base <= code.position
    {
        place = unit
    }

    let unit  = ref program.units[place]
    let start = code.position - unit.base
    program.reportAt(place, .SemaErrShaderRefused, start, 1, {"what", code.failure})
}

// A generated range has no declared entry point to resolve in a second program.
func kernelRecord(body: *Body, node: NodeId, module: *IrModule)->Operand
{
    let program = body.program
    if not verifyModule(module).isValid()
    {
        return body.rejectToken(.SemaErrParallelGpu, node, {"what", "a valid device function"})
    }

    var code = compileShader(module, 0)
    if code.failure.count != 0
    {
        return body.reject(.SemaErrShaderRefused, node, {"what", code.failure})
    }

    let type = runtimeType(program, "ShaderCode")
    completeType(program, type)
    let place = program.addData(program.types.sizeOf(type), 8, isVariable: true)
    writeCode(program, {NoValue, place}, ref code, module.device.shaders[0], body.unit, node)
    program.shaderCode.add(#move code)
    return Operand.data(program.types.pointerTo(type, .Const), place)
}

// Fills the record of a shader in the module data.
private func writeCode(program: *Program, use: ShaderUse, code: *const SpirvShader, shader: IrShader, unit: u32, node: NodeId)
{
    let place = use.place
    let words = program.addData(code.words.count * 4, 4)
    for word, i in code.words
    {
        program.writeData(words + i * 4, 4, word)
    }

    program.relocate(place + #offsetof(CodeRecord.name), program.addText(code.name))
    program.writeData(place + #offsetof(CodeRecord.name) + 8, 8, code.name.count)
    program.relocate(place + #offsetof(CodeRecord.words), words)
    program.writeData(place + #offsetof(CodeRecord.words) + 8, 8, code.words.count)
    program.writeData(place + #offsetof(CodeRecord.stage), 4, cast(u32, shader.stage))
    for count, i in shader.workgroup
    {
        program.writeData(place + #offsetof(CodeRecord.workgroup) + i * 4, 4, count)
    }

    program.writeData(place + #offsetof(CodeRecord.constantSize), 4, code.constantSize)
    program.writeData(place + #offsetof(CodeRecord.specializationSize), 4, code.specializationSize)
    var arguments: Array!{u64}
    if use.function != NoValue
    {
        for argument in argumentsOf(program, use.function)
        {
            arguments.add(argument.bits)
        }
    }

    writeNumbers(program, place + #offsetof(CodeRecord.arguments), arguments.toSlice())
    writeNumbers(program, place + #offsetof(CodeRecord.structures), code.structures.toSlice())
    program.writeData(place + #offsetof(CodeRecord.constantLayout), 8, code.constantLayout)
    program.writeData(place + #offsetof(CodeRecord.specializationLayout), 8, code.specializationLayout)
    program.writeData(place + #offsetof(CodeRecord.hasResourceInfo), 1, code.hasResourceInfo ? 1 : 0)
    program.writeData(place + #offsetof(CodeRecord.hasResourceTableInfo), 1, code.hasResourceTableInfo ? 1 : 0)
    if code.resources.count != 0
    {
        let first = program.addData(code.resources.count * #sizeof(SpirvResource), 4)
        for ref resource, i in code.resources
        {
            let at = first + i * #sizeof(SpirvResource)
            program.writeData(at + #offsetof(SpirvResource.set), 4, resource.set)
            program.writeData(at + #offsetof(SpirvResource.binding), 4, resource.binding)
            program.writeData(at + #offsetof(SpirvResource.descriptorOffset), 4, resource.descriptorOffset)
            program.writeData(at + #offsetof(SpirvResource.stride), 4, resource.stride)
            program.writeData(at + #offsetof(SpirvResource.format), 4, resource.format)
            program.writeData(at + #offsetof(SpirvResource.kind), 1, cast(u8, resource.kind))
            program.writeData(at + #offsetof(SpirvResource.access), 1, cast(u8, resource.access))
            program.writeData(at + #offsetof(SpirvResource.dimension), 1, cast(u8, resource.dimension))
        }

        program.relocate(place + #offsetof(CodeRecord.resources), first)
        program.writeData(place + #offsetof(CodeRecord.resources) + 8, 8, code.resources.count)
    }

    program.writeData(place + #offsetof(CodeRecord.hasVaryingInfo), 1, code.hasVaryingInfo ? 1 : 0)
    writeVaryings(program, place + #offsetof(CodeRecord.inputs), code.inputs.toSlice())
    writeVaryings(program, place + #offsetof(CodeRecord.outputs), code.outputs.toSlice())

    // These optional trailing fields do not participate in shader identity or layout checks.
    if program.types.sizeOf(runtimeType(program, "ShaderCode")) >= #offsetof(CodeRecord.parameterVariant)
    {
        let file     = program.units[unit].source
        let offset   = positionOf(program, unit, node) - program.units[unit].base
        let location = (cast #unconst (*SourceFile, file)).locationOf(offset)
        let path     = displayPath(program.sourceRoot, file.path.toString())
        let source   = Path.isRooted(path) ? Path.fileName(path) orelse "" : path
        var shown    = String.from(source)
        Path.normalize(ref shown)
        program.relocate(place + #offsetof(CodeRecord.sourceFile), program.addText(shown.toString()))
        program.writeData(place + #offsetof(CodeRecord.sourceFile) + 8, 8, shown.length)
        program.writeData(place + #offsetof(CodeRecord.sourceLine), 4, location.line)
        program.writeData(place + #offsetof(CodeRecord.sourceColumn), 4, location.column)
    }
}

// Writes the graphics interface reflected by the emitted stage.
private func writeVaryings(program: *Program, place: u64, values: [..] const SpirvVarying)
{
    if not values.count
    {
        return
    }

    let first = program.addData(values.count * #sizeof(SpirvVarying), #alignof(SpirvVarying))
    for value, i in values
    {
        let at = first + i * #sizeof(SpirvVarying)
        program.writeData(at + #offsetof(SpirvVarying.location), 4, value.location)
        program.writeData(at + #offsetof(SpirvVarying.arrayLength), 4, value.arrayLength)
        program.writeData(at + #offsetof(SpirvVarying.width), 1, value.width)
        program.writeData(at + #offsetof(SpirvVarying.lanes), 1, value.lanes)
        program.writeData(at + #offsetof(SpirvVarying.kind), 1, value.kind)
        program.writeData(at + #offsetof(SpirvVarying.role), 1, cast(u8, value.role))
    }

    program.relocate(place, first)
    program.writeData(place + 8, 8, values.count)
}

// Writes some numbers in the module data, and a slice of them at `place`.
private func writeNumbers(program: *Program, place: u64, numbers: [..] const u64)
{
    if not numbers.count
    {
        return
    }

    let first = program.addData(numbers.count * 8, 8)
    for number, i in numbers
    {
        program.writeData(first + i * 8, 8, number)
    }

    program.relocate(place, first)
    program.writeData(place + 8, 8, numbers.count)
}
