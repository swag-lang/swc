#global internal
#global namespace Semantic

using Core

private const DeviceSource: [..] const u8 = #include("../../../../../runtime/gpu.swg")

// Holds a table of descriptors, with the type of the elements of its buffers.
struct DeviceTable
{
    kind:      IrResourceKind     // How a shader uses its buffers
    set:       u32                // Its descriptor set
    binding:   u32                // Its binding there
    element:   TypeId             // Type of an element of a buffer
    format:    IrImageFormat      // How the texels of an image are
    shape:     IrImageShape       // How the texels of a texture or of an image are found
    isInteger: bool               // The texels are integers
}

// Names a function of `Swag.Shader` that has no body.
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
    {"vertexIndex", .VertexIndex},
    {"instanceIndex", .InstanceIndex},
    {"fragmentPosition", .FragmentPosition},
    {"isFrontFacing", .IsFrontFacing},
    {"primitiveIndex", .PrimitiveIndex},
    {"roundEven", .RoundEven},
    {"reverseBits", .ReverseBits},
    {"packHalf2x16", .PackHalf2},
    {"packUnorm2x16", .PackUnorm2},
    {"packSnorm2x16", .PackSnorm2},
    {"packUnorm4x8", .PackUnorm4},
    {"packSnorm4x8", .PackSnorm4},
    {"unpackHalf2x16", .UnpackHalf2},
    {"unpackUnorm2x16", .UnpackUnorm2},
    {"unpackSnorm2x16", .UnpackSnorm2},
    {"unpackUnorm4x8", .UnpackUnorm4},
    {"unpackSnorm4x8", .UnpackSnorm4},
    {"dFdx", .DerivativeX},
    {"dFdy", .DerivativeY},
    {"fwidth", .DerivativeWidth},
    {"discardFragment", .Discard},
    {"demoteFragment", .Demote},
    {"emitMeshTasks", .EmitTasks},
    {"setMeshOutputs", .SetMeshCounts},
    {"sample", .Sample},
    {"workgroupBarrier", .ControlBarrier},
    {"memoryBarrier", .MemoryBarrier},
    {"sampleLevel", .SampleLevel},
    {"sampleGradient", .SampleGradient},
    {"sampleCompare", .SampleCompare},
    {"gather", .Gather},
    {"fetch", .Fetch},
    {"extent", .Extent},
    {"levelCount", .LevelCount},
    {"sampleCount", .SampleCount},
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
    {"atomicCompareExchange", .AtomicCompare},
    {"startRay", .RayStart},
    {"nextCandidate", .RayNext},
    {"acceptCandidate", .RayAccept},
    {"acceptBox", .RayAcceptBox},
    {"stopRay", .RayStop},
    {"hitKind", .HitKind},
    {"hitDistance", .HitDistance},
    {"hitCustomIndex", .HitCustomIndex},
    {"hitInstance", .HitInstance},
    {"hitTableOffset", .HitTableOffset},
    {"hitGeometry", .HitGeometry},
    {"hitPrimitive", .HitPrimitive},
    {"hitWeights", .HitWeights},
    {"isHitFrontFacing", .HitIsFrontFacing},
    {"hitObjectOrigin", .HitObjectOrigin},
    {"hitObjectDirection", .HitObjectDirection}]

// Names a function of `Swag.Shader` that gives what a table of descriptors holds.
private struct TableName
{
    name:      string             // Its name there
    kind:      IrResourceKind     // What the table holds
    shape:     IrImageShape       // How the texels are found
    isInteger: bool               // The texels are integers
}

private const TableNames = [
    TableName{"buffer", .Buffer},
    {"readBuffer", .ReadBuffer},
    {"coherentBuffer", .CoherentBuffer},
    {"texture2D", .Texture},
    {"texture2DArray", .Texture, .Planes},
    {"texture2DMultisampled", .Texture, .Samples},
    {"texture2DInteger", .Texture, isInteger: true},
    {"texture3D", .Texture, .Volume},
    {"textureCube", .Texture, .Cube},
    {"sampler", .Sampler},
    {"image2D", .Image},
    {"image2DArray", .Image, .Planes},
    {"image3D", .Image, .Volume}]

// Reads the declarations of `Swag.Shader`, unless they are already known.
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
// Layouts

// Tells whether a type is `Swag.Shader.RayQuery`.
func isRay(program: *Program, type: TypeId)->bool
{
    if not program.machine.isDevice or program.types.storageKind(type) != .Struct
    {
        return false
    }

    let shape = program.types.structOf(type)
    return shape.symbol != 0 and
           program.symbols[shape.symbol].unit == program.library.deviceUnit and
           program.names.get(shape.name) == "RayQuery"
}

// Describes how the values of a type are in the memory of a device, or returns `NoValue` for one that cannot be there.
func layoutOf(program: *Program, type: TypeId)->u32
{
    let layout = localLayoutOf(program, type)
    return layout != NoValue and not program.module.device.layouts[layout].isLocal ? layout : NoValue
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

        layout.isLocal = device.layouts[layout.element].isLocal
    }
    else if isRay(program, type)
    {
        layout.kind    = .Ray
        layout.isLocal = true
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

            layout.isLocal = layout.isLocal or device.layouts[part].isLocal

            members.add(IrLayoutMember{String.from(field.name != 0 ? program.names.get(field.name) : ""), cast(u32, field.offset), part})
        }

        layout.first = cast(u32, device.members.count)
        layout.count = cast(u32, members.count)
        device.members.add(members.toSlice())
    }
    else if TypeTable.isAddress(kind)
    {
        layout.kind    = .Scalar
        layout.type    = .I64
        layout.count   = 1
        layout.isLocal = true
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
    let isGroup = body.program.treeOf(symbol.unit).node(symbol.node).modifiers & NodeModifier.StoreGroup != 0
    let table   = isGroup ? cast(u32, symbol.value.count - 1) : privateTable(body, symbol)
    if table == NoValue
    {
        return refuse(body, node, "a 'tls' variable with something else than numbers, vectors, arrays and structures")
    }

    return Operand.place(symbol.value.type, tableAddress(body, table, body.builder.constant(.I32, 0)), flags: symbol.value.flags)
}

// Returns the table of a `tls` variable, which each invocation has a copy of, or [[Compiler.NoValue]] when it holds
// something that a device does not have.
//
// Its binding is the place of its initial value in the module data, which [[startPrivate]] copies.
private func privateTable(body: *Body, symbol: Symbol)->u32
{
    let program = body.program
    let place   = cast(u32, symbol.value.bits)
    for table, i in program.tables where table.kind == .Private and table.binding == place
    {
        return cast(u32, i)
    }

    // Only the data of the program can hold the address of something.
    let size = program.types.sizeOf(symbol.value.type)
    for at in program.module.relocations where at.offset >= place and at.offset < place + size
    {
        return NoValue
    }

    if layoutOf(program, symbol.value.type) == NoValue
    {
        return NoValue
    }

    program.tables.add(DeviceTable{.Private, 0, place, symbol.value.type})
    return cast(u32, program.tables.count - 1)
}

// Makes an entry point start by giving their initial value to the `tls` variables of the program.
//
// Any function that it calls can use them. The optimizer drops those that nothing reads.
func startPrivate(program: *Program, function: *IrFunction)
{
    var added: Array!{IrInst}
    for table, i in program.tables where table.kind == .Private
    {
        let index  = function.addValue(.I32)
        let target = function.addValue(.I64)
        let source = function.addValue(.I64)
        added.add(IrInst{op: .Const, type: .I32, dst: index, a: NoValue, b: NoValue})
        added.add(IrInst{op: .ResourceAddress, type: .I64, dst: target, a: index, b: NoValue, detail: cast(u32, i)})
        added.add(IrInst{op: .GlobalAddress, type: .I64, dst: source, a: NoValue, b: NoValue, imm: table.binding, detail: 1})
        added.add(IrInst{op: .MemCopy, type: .Void, dst: NoValue, a: target, b: source, imm: program.types.sizeOf(table.element)})
    }

    if added.isEmpty()
    {
        return
    }

    let count = cast(u32, added.count)
    let first = function.blocks[0].first
    for ref block, i in function.blocks where i != 0 and block.first >= first
    {
        block.first += count
    }

    function.blocks[0].count += count
    function.code.insertAt(first, added.toSlice())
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

// Calls a function of `Swag.Shader`, which only a device has.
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

    for ref item in TableNames where item.name == name
    {
        return callTable(body, item, values, result, site)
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

    return body.unsupported(site.node, "this function of 'Swag.Shader'")
}

// Gives the address of what a table of descriptors holds: the first element of a buffer, or an image.
private func callTable(body: *Body, name: *const TableName, values: [..] const Operand, result: TypeId, site: *const CallSite)->Operand
{
    let program = body.program
    if values[0].kind != .Constant or values[1].kind != .Constant
    {
        return refuse(body, site.node, "a descriptor set or a binding that is not a constant")
    }

    let kind  = name.kind
    var table = DeviceTable{kind, cast(u32, values[0].bits), cast(u32, values[1].bits), Native.Invalid, shape: name.shape, isInteger: name.isInteger}
    if kind == .Image
    {
        if values[3].kind != .Constant or values[3].bits >= #typeof(IrImageFormat).values.count
        {
            return refuse(body, site.node, "an image whose format is not a constant")
        }

        let code = cast(u8, values[3].bits)
        table.format = deref cast(*const IrImageFormat, ref code)
    }
    else if kind == .Buffer or kind == .ReadBuffer or kind == .CoherentBuffer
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
