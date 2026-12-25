#global internal
#global namespace Semantic

using Core

private const DeviceSource: [..] const u8 = #include("../../../../../runtime/gpu.swg")

// Holds a table of descriptors, with the type of the elements of its buffers.
struct DeviceTable
{
    kind:    IrResourceKind     // How a shader uses its buffers
    set:     u32                // Its descriptor set
    binding: u32                // Its binding there
    element: TypeId             // Type of an element of a buffer
    format:  IrImageFormat      // How the texels of an image are
}

// Names a function of `Swag.Gpu` that has no body.
private struct DeviceName
{
    name:     string           // Its name there
    call:     IrDeviceCall     // What the device computes
    isSigned: bool             // For signed integers, when another one of the same name is for the others
}

private const DeviceNames = [
    DeviceName{"globalInvocationId", .GlobalInvocationId},
    {"localInvocationId", .LocalInvocationId},
    {"localInvocationIndex", .LocalInvocationIndex},
    {"workgroupId", .WorkgroupId},
    {"workgroupCount", .WorkgroupCount},
    {"workgroupBarrier", .ControlBarrier},
    {"memoryBarrier", .MemoryBarrier},
    {"sampleLevel", .SampleLevel},
    {"gather", .Gather},
    {"fetch", .Fetch},
    {"extent", .Extent},
    {"load", .ImageLoad},
    {"store", .ImageStore},
    {"atomicAdd", .AtomicAdd},
    {"atomicAnd", .AtomicAnd},
    {"atomicOr", .AtomicOr},
    {"atomicXor", .AtomicXor},
    {"atomicMin", .AtomicMinS, isSigned: true},
    {"atomicMin", .AtomicMinU},
    {"atomicMax", .AtomicMaxS, isSigned: true},
    {"atomicMax", .AtomicMaxU},
    {"atomicExchange", .AtomicExchange},
    {"atomicCompareExchange", .AtomicCompare}]

// Names a function of `Swag.Gpu` that gives what a table of descriptors holds.
private struct TableName
{
    name: string             // Its name there
    kind: IrResourceKind     // What the table holds
}

private const TableNames = [
    TableName{"buffer", .Buffer},
    {"readBuffer", .ReadBuffer},
    {"texture2D", .Texture},
    {"sampler", .Sampler},
    {"image2D", .Image}]

// Reads the declarations of `Swag.Gpu`, unless they are already known.
func loadDevice(program: *Program)->bool
{
    if program.library.deviceUnit != 0 or program.hasRuntime
    {
        return false
    }

    let outer = enterDeclaration(program, RootSymbol)
    defer leaveDeclaration(program, outer)

    // Its functions without a body are those of the device, as soon as they are met.
    program.library.deviceUnit = cast(u32, program.units.count)
    discard addLibrary(program, "gpu.swg", cast(string, DeviceSource), RootSymbol)
    flushPostponed(program)
    return true
}

// Reports what a shader cannot have.
private func refuse(body: *Body, node: NodeId, what: string)->Operand
{
    return body.reject(.SemaErrShaderRefused, node, {"what", what})
}

// ------------------------------------------------------------------------------------------------
// Entry points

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

    for index in program.shaders where checkShader(program, index)
    {
        discard targetOf(program, index)
    }

    lowerNeeded(program)
    for index in program.shaders where program.function(index).target != NoValue and program.errors == 0
    {
        let info   = deref program.function(index)
        let params = program.paramsOf(index)
        var shader = IrShader{function: info.target, workgroup: readWorkgroup(program, info)}
        if params.count != 0
        {
            shader.constants = layoutOf(program, params[0].type)
        }

        program.module.device.shaders.add(shader)
    }

    for table in program.tables
    {
        program.module.device.resources.add(IrResource{table.kind, table.set, table.binding, table.element == Native.Invalid ? NoValue : layoutOf(program, table.element), table.format})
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

// Checks the signature of a function that a device starts.
private func checkShader(program: *Program, index: u32)->bool
{
    resolveSignature(program, index)
    let info = deref program.function(index)
    if info.signatureState == .Failed
    {
        return false
    }

    var wrong  = ""
    let params = program.paramsOf(index)
    if info.generic != 0
    {
        wrong = "a generic entry point"
    }
    else if info.isFallible
    {
        wrong = "an entry point that can fail"
    }
    else if info.isMethod
    {
        wrong = "a method as its entry point"
    }
    else if info.returnType != Native.Void
    {
        wrong = "a compute entry point that returns a value"
    }
    else if params.count > 1 or params.count == 1 and program.types.storageKind(params[0].type) != .Struct
    {
        wrong = "an entry point with another parameter than the structure of its push constants"
    }
    else if params.count == 1 and layoutOf(program, params[0].type) == NoValue
    {
        wrong = "push constants with something else than numbers, vectors, arrays and structures"
    }

    if wrong.count != 0
    {
        program.report(info.unit, .SemaErrShaderRefused, info.node, {"what", wrong})
    }

    return wrong.count == 0
}

// Returns the number of invocations that `Swag.Workgroup` gives, which is one in each direction without it.
private func readWorkgroup(program: *Program, info: FunctionInfo)->[3] u32
{
    var result: #returntype = [1, 1, 1]
    var item = info.attributes.uses
    while item != 0
    {
        let use = program.attributeUses[item - 1]
        if use.known != 0 and program.names.get(use.known) == "Workgroup"
        {
            let tree = program.treeOf(use.unit)
            for child, i in tree.childList(use.call, Slot.CallExpr.Arguments) where use.call != 0
            {
                let isNamed = tree.kindOf(child) == .NamedArgument
                let name    = isNamed ? program.names.get(program.nameOf(use.unit, tree.node(child).token)) : ""
                let place   = name == "x" ? 0_u64 : name == "y" ? 1 : name == "z" ? 2 : i
                let count   = readNumber(program, use.unit, isNamed ? tree.child(child, Slot.NamedArgument.Value) : child)
                if place < 3 and count != 0
                {
                    result[place] = count
                }
            }
        }

        item = use.previous
    }

    return result
}

// ------------------------------------------------------------------------------------------------
// Layouts

// Describes how the values of a type are in the memory of a device, or returns `NoValue` for one that cannot be there.
func layoutOf(program: *Program, type: TypeId)->u32
{
    let layout = localLayoutOf(program, type)
    return layout != NoValue and not program.module.device.layouts[layout].hasAddress ? layout : NoValue
}

// Does the same for a variable of a function, which can also hold addresses: they are followed when it is compiled.
func localLayoutOf(program: *Program, type: TypeId)->u32
{
    completeType(program, type)
    let device = ref program.module.device
    if let known = program.layouts.tryFind(type)
    {
        return known.value
    }

    let types  = ref program.types
    let record = deref types.get(type)
    let kind   = types.storageKind(type)
    var layout = IrLayout{size: cast(u32, types.sizeOf(type))}
    if isVector(program, type)
    {
        layout.kind  = .Vector
        layout.type  = irTypeOf(types.storageKind(record.element))
        layout.count = cast(u32, record.count)
        if vectorTypeOf(layout.type, layout.count) == .Void
        {
            return NoValue
        }
    }
    else if kind == .Array
    {
        layout.kind    = .Array
        layout.element = localLayoutOf(program, record.element)
        layout.stride  = cast(u32, types.sizeOf(record.element))
        layout.count   = cast(u32, record.count)
        if layout.element == NoValue
        {
            return NoValue
        }

        layout.hasAddress = device.layouts[layout.element].hasAddress
    }
    else if kind == .Struct or kind == .Record
    {
        let shape = deref types.structOf(type)
        layout.kind = .Structure
        layout.name = program.typeName(type)
        var members: Array!{IrLayoutMember}
        for i in shape.fieldCount
        {
            let field = types.fields[shape.firstField + i]
            let part  = localLayoutOf(program, field.type)
            if part == NoValue
            {
                return NoValue
            }

            layout.hasAddress = layout.hasAddress or device.layouts[part].hasAddress

            members.add(IrLayoutMember{String.from(field.name != 0 ? program.names.get(field.name) : ""), cast(u32, field.offset), part})
        }

        layout.first = cast(u32, device.members.count)
        layout.count = cast(u32, members.count)
        device.members.add(members.toSlice())
    }
    else if TypeTable.isAddress(kind)
    {
        layout.kind       = .Scalar
        layout.type       = .I64
        layout.count      = 1
        layout.hasAddress = true
    }
    else if TypeTable.isNumeric(kind) or kind == .Bool or kind == .Rune
    {
        layout.kind  = .Scalar
        layout.type  = irTypeOf(kind)
        layout.count = 1
    }
    else
    {
        return NoValue
    }

    let index = cast(u32, device.layouts.count)
    device.layouts.add(#move layout)
    program.layouts.add(type, index)
    return index
}

// ------------------------------------------------------------------------------------------------
// Global variables

// Gives its memory to a `groupshared` variable, and returns the number of its table, from one on.
func reserveWorkgroup(program: *Program, symbol: SymbolId, type: TypeId)->u64
{
    if layoutOf(program, type) == NoValue
    {
        let info = deref ref program.symbols[symbol]
        program.report(info.unit, .SemaErrShaderRefused, info.node, {"what", "a 'groupshared' variable with something else than numbers, vectors, arrays and structures"})
    }

    program.tables.add(DeviceTable{.Workgroup, 0, symbol, type})
    return program.tables.count
}

// Returns the place of a variable that has several copies in a program.
func deviceVariable(body: *Body, symbol: Symbol, node: NodeId)->Operand
{
    if body.program.treeOf(symbol.unit).node(symbol.node).modifiers & NodeModifier.StoreGroup == 0
    {
        return refuse(body, node, "a 'tls' variable")
    }

    let table = cast(u32, symbol.value.count - 1)
    return Operand.place(symbol.value.type, tableAddress(body, table, body.builder.constant(.I32, 0)), flags: symbol.value.flags)
}

// Gives the address of what a table holds at `index`.
private func tableAddress(body: *Body, table: u32, index: IrValue)->IrValue
{
    let address = body.builder.newValue(.I64)
    body.builder.emit({op: .ResourceAddress, type: .I64, dst: address, a: index, b: NoValue, detail: table})
    return address
}

// ------------------------------------------------------------------------------------------------
// Calls

// Calls a function of `Swag.Gpu`, which only a device has.
func callDevice(body: *Body, function: u32, values: [..] const Operand, result: TypeId, site: *const CallSite)->Operand
{
    let program = body.program
    let name    = program.names.get(program.symbols[program.function(function).symbol].name)
    let builder = ref body.builder
    body.locate(site.node)
    if not program.machine.isDevice
    {
        // The rest is written as if it gave something, for the code after it to be checked.
        builder.trapWhen(builder.constant(.I8, 1), .Unreachable)
        return result == Native.Void ? Operand.nothing() : body.isAggregate(result) ? body.addStorage(result) : Operand.value(result, builder.constant(body.irType(result), 0))
    }

    for item in TableNames where item.name == name
    {
        return callTable(body, item.kind, values, result, site)
    }

    var arguments: Array!{IrValue}
    for value in values
    {
        arguments.add(isVector(program, value.type) ? laneValue(body, value) : body.scalar(value))
    }

    let isSigned = values.count != 0 and TypeTable.isSigned(program.types.storageKind(values[values.count - 1].type))
    for ref item in DeviceNames where item.name == name and (isSigned or not item.isSigned)
    {
        if result == Native.Void
        {
            discard emitDevice(body, item.call, .Void, arguments.toSlice())
            return Operand.nothing()
        }

        return isVector(program, result)
               ? keepLanes(body, result, emitDevice(body, item.call, laneTypeOf(shapeOf(body, result)), arguments.toSlice()))
               : Operand.value(result, emitDevice(body, item.call, body.irType(result), arguments.toSlice()))
    }

    return body.unsupported(site.node, "this function of 'Swag.Gpu'")
}

// Gives the address of what a table of descriptors holds: the first element of a buffer, or an image.
private func callTable(body: *Body, kind: IrResourceKind, values: [..] const Operand, result: TypeId, site: *const CallSite)->Operand
{
    let program = body.program
    if values[0].kind != .Constant or values[1].kind != .Constant
    {
        return refuse(body, site.node, "a descriptor set or a binding that is not a constant")
    }

    var table = DeviceTable{kind, cast(u32, values[0].bits), cast(u32, values[1].bits), Native.Invalid}
    if kind == .Image
    {
        if values[3].kind != .Constant or values[3].bits >= #typeof(IrImageFormat).values.count
        {
            return refuse(body, site.node, "an image whose format is not a constant")
        }

        let code = cast(u8, values[3].bits)
        table.format = deref cast(*const IrImageFormat, ref code)
    }
    else if kind == .Buffer or kind == .ReadBuffer
    {
        table.element = body.typeOf(result).element
        if layoutOf(program, table.element) == NoValue
        {
            return refuse(body, site.node, Format.toString("a buffer of '%', which holds something else than numbers, vectors, arrays and structures", program.typeName(table.element)))
        }
    }

    var index = 0_u64
    while index < program.tables.count and program.tables[index] != table
    {
        index += 1
    }

    if index == program.tables.count
    {
        program.tables.add(table)
    }

    return Operand.value(result, tableAddress(body, cast(u32, index), body.scalar(values[2])))
}
