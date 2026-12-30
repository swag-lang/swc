#global internal
#global namespace Semantic

using Core

// Stops a program that leaves the bounds of what it reads.
//
// Without a source that catches a panic, the kind of the mistake and its place are enough: a trap costs nothing
// where it is not reached. Such a source can read the message, which the runtime then writes with the numbers.

// Returns whether a source of the program can read the message of a panic.
private func readsPanics(body: *Body)->bool
{
    let program = body.program
    return not program.hasRuntime and
           not program.units[body.unit].isOwn and
           catchesPanics(program)
}

// Calls the function `name` of the runtime with `values` and the place of `node` when `isWrong` is one.
private func stopWhen(body: *Body, isWrong: IrValue, name: string, values: [..] const Operand, node: NodeId)
{
    let builder = ref body.builder
    if builder.isDead
    {
        return
    }

    discard loadContext(body.program)
    let failed = builder.addBlock()
    let passed = builder.addBlock()
    let mark   = body.defers.count
    builder.branch(isWrong, failed, passed)
    beginAfter(builder, failed)
    var all: Array!{Operand}
    all.add(values)
    all.add(expressionLocation(body, node))
    body.locate(node)
    discard callLibrary(body, name, all.toSlice(), node)
    discard setAside(body, mark)
    if not builder.isDead
    {
        builder.trap(.Bounds)
    }

    beginAfter(builder, passed)
}

// Stops when the element `index` is not one of `count`.
func checkIndex(body: *Body, index, count: IrValue, isSigned: bool, node: NodeId)
{
    let isWrong = body.builder.compare(.LeU, .I64, count, index)
    if not readsPanics(body)
    {
        body.builder.trapWhen(isWrong, .Bounds)
        return
    }

    stopWhen(body,
             isWrong,
             "__indexPanic",
             [Operand.value(Native.U64, index), Operand.value(Native.U64, count), Operand.constant(Native.Bool, isSigned ? 1 : 0)],
             node)
}

// Tells how the bounds of a slice are written, as the runtime reads it.
#[Swag.EnumFlags]
enum SliceShape: u8
{
    Zero         = 0
    SignedStart  = 1
    SignedEnd    = 2
    InclusiveEnd = 4
    HasLength    = 8
}

// Stops when `isWrong` is one, for the elements from `first` to the one before `last`.
func checkSlice(body: *Body, isWrong, first, last, count: IrValue, shape: SliceShape, node: NodeId)
{
    if not readsPanics(body)
    {
        body.builder.trapWhen(isWrong, .Bounds)
        return
    }

    let limit = count == NoValue ? Operand.constant(Native.U64, 0) : Operand.value(Native.U64, count)
    let flags = count == NoValue ? shape : shape | .HasLength
    stopWhen(body,
             isWrong,
             "__sliceBoundsPanic",
             [Operand.value(Native.U64, first), Operand.value(Native.U64, last), limit, Operand.constant(Native.U8, cast(u8, flags))],
             node)
}

// The largest included bound has no exclusive end. Check it before adding one.
func exclusiveRuntimeSliceEnd(body: *Body, first, includedEnd, count: IrValue, shape: SliceShape, node: NodeId)->IrValue
{
    let builder = ref body.builder
    body.locate(node)
    let largest = builder.constant(.I64, Swag.U64.Max)
    let wraps   = builder.compare(.Eq, .I64, includedEnd, largest)
    checkSlice(body, wraps, first, builder.constant(.I64, 0), count, shape, node)
    return builder.compute(.Add, .I64, includedEnd, builder.constant(.I64, 1))
}

// Stops when a loop would run a negative number of times.
func checkCount(body: *Body, count: Operand, node: NodeId)
{
    let kind = body.kindOf(count.type)
    if count.kind == .Constant or not TypeTable.isSigned(kind) or not body.has(.BoundCheck)
    {
        return
    }

    let builder = ref body.builder
    let type    = body.irType(count.type)
    body.locate(node)
    let value   = body.scalar(count)
    let isWrong = builder.compare(.LtS, type, value, builder.constant(type, 0))
    if not readsPanics(body)
    {
        builder.trapWhen(isWrong, .BadCount)
        return
    }

    stopWhen(body, isWrong, "__loopCountPanic", [Operand.value(Native.S64, resize(body, value, kind, .I64))], node)
}
