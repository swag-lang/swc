#global internal
#global namespace Semantic

using Core

// What works on ranges of bytes whose size is only known when the program runs.
//
// The first and the last bytes are read before any is written, so that the ranges can overlap.
const MemoryText = #raw """

    alias Half = #simd [16] u8
    alias Wide = #simd [32] u8

    #[Swag.Inline]
    func read!{T}(address: [*] const u8, at: u64)->T => deref cast(*const T, address + at)

    #[Swag.Inline]
    func write!{T}(address: [*] u8, at: u64, value: T) { deref cast(*T, address + at) = value }

    // Copies a range of `size` to twice `size` bytes.
    #[Swag.Inline]
    func moveEnds!{T}(target: [*] u8, source: [*] const u8, count, size: u64)
    {
    let first = read!{T}(source, 0)
    let last  = read!{T}(source, count - size)
    write!{T}(target, 0, first)
    write!{T}(target, count - size, last)
    }

    func move(target: [*] u8, source: [*] const u8, count: u64)
    {
    if count >= 32 { moveLong(target, source, count) }
    else if count >= 16 { moveEnds!{Half}(target, source, count, 16) }
    else if count >= 8 { moveEnds!{u64}(target, source, count, 8) }
    else if count >= 4 { moveEnds!{u32}(target, source, count, 4) }
    else if count >= 2 { moveEnds!{u16}(target, source, count, 2) }
    else if count == 1 { target[0] = source[0] }
    }

    func moveLong(target: [*] u8, source: [*] const u8, count: u64)
    {
    if cast(u64, target) - #wrap cast(u64, source) >= count
    {
    // The target does not start inside of the source.
    let end  = count - 32
    let last = read!{Wide}(source, end)
    var at   = 0_u64
    if count >= 128
    {
    while at <= count - 128
    {
    let first  = read!{Wide}(source, at)
    let second = read!{Wide}(source, at + 32)
    let third  = read!{Wide}(source, at + 64)
    let fourth = read!{Wide}(source, at + 96)
    write!{Wide}(target, at, first)
    write!{Wide}(target, at + 32, second)
    write!{Wide}(target, at + 64, third)
    write!{Wide}(target, at + 96, fourth)
    at += 128
    }
    }

    while at < end
    {
    write!{Wide}(target, at, read!{Wide}(source, at))
    at += 32
    }

    write!{Wide}(target, end, last)
    return
    }

    let first = read!{Wide}(source, 0)
    var at    = count
    while at >= 128
    {
    at -= 128
    let one   = read!{Wide}(source, at)
    let two   = read!{Wide}(source, at + 32)
    let three = read!{Wide}(source, at + 64)
    let four  = read!{Wide}(source, at + 96)
    write!{Wide}(target, at, one)
    write!{Wide}(target, at + 32, two)
    write!{Wide}(target, at + 64, three)
    write!{Wide}(target, at + 96, four)
    }

    while at > 32
    {
    at -= 32
    write!{Wide}(target, at, read!{Wide}(source, at))
    }

    write!{Wide}(target, 0, first)
    }

    func fill(target: [*] u8, value: u8, count: u64)
    {
    if count >= 32
    {
    let pattern: Half = Swag.vecSplat(value)
    let end           = count - 32
    var at            = 0_u64
    while at < end
    {
    write!{Half}(target, at, pattern)
    write!{Half}(target, at + 16, pattern)
    at += 32
    }

    write!{Half}(target, end, pattern)
    write!{Half}(target, end + 16, pattern)
    return
    }

    let pattern = cast(u64, value) * 0x0101_0101_0101_0101_u64
    if count >= 8
    {
    write!{u64}(target, 0, pattern)
    if count > 16
    {
    write!{u64}(target, 8, pattern)
    write!{u64}(target, count - 16, pattern)
    }

    write!{u64}(target, count - 8, pattern)
    }
    else if count >= 4
    {
    let half = cast(u32, pattern >> 32)
    write!{u32}(target, 0, half)
    write!{u32}(target, count - 4, half)
    }
    else
    {
    for i in count { target[i] = value }
    }
    }

    #[Swag.Inline]
    func compareEnds!{T}(left, right: [*] const u8, count, size: u64)->s32
    {
    let last  = count - size
    let first = read!{T}(left, 0) ^ read!{T}(right, 0)
    let tail  = read!{T}(left, last) ^ read!{T}(right, last)
    if (first | tail) == 0 { return 0 }
    let at = first != 0 ? cast(u64, Swag.trailingZeros(first) >> 3) : last + cast(u64, Swag.trailingZeros(tail) >> 3)
    return cast(s32, left[at]) - cast(s32, right[at])
    }

    func compare(left, right: [*] const u8, count: u64)->s32
    {
    var at = 0_u64
    if count >= 32
    {
    // Most unequal prefixes can stop at the first vector.
    let first = Swag.vecMask(read!{Wide}(left, 0) == read!{Wide}(right, 0))
    if first != 0xFFFF_FFFF
    {
    at = cast(u64, Swag.trailingZeros(~first))
    return cast(s32, left[at]) - cast(s32, right[at])
    }

    at = 32

    // Compare pairs but preserve the byte order when locating a difference.
    if count > 96
    {
    let end = count - 96
    while at < end
    {
    let low  = read!{Wide}(left, at) == read!{Wide}(right, at)
    let high = read!{Wide}(left, at + 32) == read!{Wide}(right, at + 32)
    if Swag.vecMask(low & high) != 0xFFFF_FFFF
    {
    let both = cast(u64, Swag.vecMask(low)) | (cast(u64, Swag.vecMask(high)) << 32)
    at += cast(u64, Swag.trailingZeros(~both))
    return cast(s32, left[at]) - cast(s32, right[at])
    }

    at += 64
    }

    // Earlier pairs established any overlap as equal. Compare the last three vectors together.
    let low  = read!{Wide}(left, end) == read!{Wide}(right, end)
    let mid  = read!{Wide}(left, end + 32) == read!{Wide}(right, end + 32)
    let high = read!{Wide}(left, end + 64) == read!{Wide}(right, end + 64)
    if Swag.vecMask(low & mid & high) == 0xFFFF_FFFF { return 0 }
    let both = cast(u64, Swag.vecMask(low)) | (cast(u64, Swag.vecMask(mid)) << 32)
    at = both != 0xFFFF_FFFF_FFFF_FFFF ?
         end + cast(u64, Swag.trailingZeros(~both)) :
         end + 64 + cast(u64, Swag.trailingZeros(~Swag.vecMask(high)))
    return cast(s32, left[at]) - cast(s32, right[at])
    }

    if count > 64
    {
    let end  = count - 64
    let low  = read!{Wide}(left, end) == read!{Wide}(right, end)
    let high = read!{Wide}(left, end + 32) == read!{Wide}(right, end + 32)
    if Swag.vecMask(low & high) == 0xFFFF_FFFF { return 0 }
    let both = cast(u64, Swag.vecMask(low)) | (cast(u64, Swag.vecMask(high)) << 32)
    at = end + cast(u64, Swag.trailingZeros(~both))
    return cast(s32, left[at]) - cast(s32, right[at])
    }

    if count == 32 { return 0 }
    let last = count - 32
    // The overlap with an earlier vector is already known equal.
    let tail = Swag.vecMask(read!{Wide}(left, last) == read!{Wide}(right, last))
    if tail == 0xFFFF_FFFF { return 0 }
    at = last + cast(u64, Swag.trailingZeros(~tail))
    return cast(s32, left[at]) - cast(s32, right[at])
    }

    if count >= 16
    {
    let last = count - 16
    let low  = Swag.vecMask(read!{Half}(left, 0) == read!{Half}(right, 0))
    let high = Swag.vecMask(read!{Half}(left, last) == read!{Half}(right, last))
    if (low & high) == 0xFFFF { return 0 }
    at = low != 0xFFFF ? cast(u64, Swag.trailingZeros(~low)) : last + cast(u64, Swag.trailingZeros(~high))
    return cast(s32, left[at]) - cast(s32, right[at])
    }

    if count >= 8 { return compareEnds!{u64}(left, right, count, 8) }
    if count >= 4 { return compareEnds!{u32}(left, right, count, 4) }

    if count
    {
    // At most three bytes remain. The middle may be the first or the last.
    let middle = count >> 1
    let last   = count - 1
    let first  = cast(s32, left[0]) - cast(s32, right[0])
    let next   = cast(s32, left[middle]) - cast(s32, right[middle])
    let tail   = cast(s32, left[last]) - cast(s32, right[last])
    return first ? first : next ? next : tail
    }

    return 0
    }

    """

// Tells whether `value` is the address of something that can be read, and written with `isWritten`.
func isMemory(body: *Body, value: Operand, isWritten: bool)->bool
{
    let record = body.typeOf(value.type)
    return value.isValue() and
           TypeTable.isAddress(record.kind) and
           record.kind != .Function and
           record.kind != .Null and
           (not isWritten or not (record.flags & .Const))
}

// Stops the program when a range that starts at the address of an element does not fit in its array.
// `size` counts parts of `unit` bytes. An address that comes from elsewhere is not checked.
func checkElementRange(body: *Body, address: IrValue, size: Operand, unit: u64)
{
    let builder = ref body.builder
    for ref origin in builder.origins where origin.address == address
    {
        if unit == 0 or origin.size == 0
        {
            return
        }

        // The address can be cast: the parts are not always the elements of the array.
        let isSame = unit == origin.size
        if origin.index != NoValue
        {
            let left  = builder.compute(.Sub, .I64, builder.constant(.I64, origin.count), origin.index)
            let bytes = isSame ? left : builder.compute(.Mul, .I64, left, builder.constant(.I64, origin.size))
            let rest  = isSame or unit == 1 ? bytes : builder.compute(.DivU, .I64, bytes, builder.constant(.I64, unit))
            builder.trapWhen(builder.compare(.LeU, .I64, builder.constant(.I64, origin.count), origin.index), .Bounds)
            builder.trapWhen(builder.compare(.LtU, .I64, rest, body.scalar(size)), .Bounds)
            return
        }

        // Even an empty range must start at an element.
        let isInside = origin.known < origin.count
        let rest     = isInside ? (origin.count - origin.known) * origin.size / unit : 0_u64
        if not isInside
        {
            builder.trapWhen(builder.constant(.I8, 1), .Bounds)
        }
        else if size.kind != .Constant or size.bits > rest
        {
            builder.trapWhen(builder.compare(.LtU, .I64, builder.constant(.I64, rest), body.scalar(size)), .Bounds)
        }

        return
    }
}

// Returns the type of what an address shows, without the names given to it, or `Invalid`.
private func itemShown(types: *const TypeTable, address: Operand)->TypeId
{
    return types.plainOf(types.get(types.plainOf(address.type)).element)
}

// Returns whether an address shows numbers, which no copy makes into the address of something else.
private func showsNumbers(body: *Body, address: Operand)->bool
{
    let types = ref body.program.types
    let item  = itemShown(types, address)
    return item != Native.Invalid and
           item != Native.Void and
           isNumber(body.program, types.kindOf(item) == .Array ? types.leafOf(item) : item)
}

// Returns whether the bytes that a copy or a fill writes at `address` make values of what is there. A boolean and a closed enumeration have fewer
// values than their bytes: only a copy from the same type, or zeros when zero is one of their values, gives them one.
func writesValues(body: *Body, address, source, fill: Operand)->bool
{
    let item = writtenItem(body, address)
    let kind = body.program.types.kindOf(item)
    if kind != .Bool
    {
        if kind != .Enum
        {
            return true
        }

        completeType(body.program, item)
        let layout = body.program.types.enumOf(item)
        if layout.isFlags or layout.isOpen
        {
            return true
        }
    }

    if source.kind != .Nothing
    {
        return writtenItem(body, source) == item
    }

    return fill.kind == .Constant and fill.bits == 0 and (kind == .Bool or firstDefault(body, item).kind == .Nothing)
}

// Returns the type of the numbers that an address shows.
private func writtenItem(body: *Body, address: Operand)->TypeId
{
    let types = ref body.program.types
    let item  = itemShown(types, address)
    return item != Native.Invalid and types.kindOf(item) == .Array ? types.plainOf(types.leafOf(item)) : item
}

// Tells the checkers that the compiler works itself with an address, unless this one shows an object with `size` bytes of numbers. Zero asks for the
// type of the address alone.
func markAddress(body: *Body, address: Operand, size: u64, given, node: NodeId)
{
    let types   = ref body.program.types
    let isKnown = size == 0
                  ? types.storageKind(address.type) == .Pointer
                  : hasBytes(body, address, Operand.constant(Native.U64, size), given) and showsNumbers(body, address)
    if not isKnown
    {
        markRaw(body, .Address, node)
    }
}

// Returns whether an address shows a value that has at least `size` bytes, a constant. The address of a block says nothing of its length, except
// `ref` before a fixed array.
private func hasBytes(body: *Body, address, size: Operand, node: NodeId)->bool
{
    let types   = ref body.program.types
    let record  = types.get(types.plainOf(address.type))
    let isWhole = record.kind == .Pointer or
                  types.kindOf(types.plainOf(record.element)) == .Array and
                  body.tree().kindOf(node) == .UnaryExpr and
                  body.operatorOf(node) == .KwdRef
    return isWhole and size.kind == .Constant and size.bits <= body.sizeOf(record.element)
}

// Returns whether a function is one of `Core.Memory` that counts bytes from the addresses that it receives.
func countsBytes(program: *const Program, info: *const FunctionInfo)->bool
{
    if info.paramCount < 2 or
       info.symbol == 0 or
       program.params[info.firstParam].type == Native.Invalid
    {
        return false
    }

    let first = program.types.get(program.params[info.firstParam].type)
    if first.kind != .BlockPointer or program.types.plainOf(first.element) != Native.Void
    {
        return false
    }

    let symbol = ref program.symbols[info.symbol]
    let space  = ref program.symbols[symbol.parent]
    if program.names.get(space.name) != "Memory" or program.names.get(program.symbols[space.parent].name) != "Core"
    {
        return false
    }

    let name = program.names.get(symbol.name)
    return name == "copy" or
           name == "copyOverlapping" or
           name == "clear" or
           name == "set" or
           name == "compare"
}

// Returns whether an address shows numbers, and a value that has at least `size` bytes, a constant.
func provesBytes(body: *Body, address, size: Operand, node: NodeId)->bool => showsNumbers(body, address) and hasBytes(body, address, size, node)

// Copies, clears or compares a range of bytes.
func lowerMemory(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, values: *Array!{Operand}, needsOrder: bool)->Operand
{
    let builder = ref body.builder
    for i in kind == .MemSet ? 1 : 2 where not isMemory(body, values[i], i == 0 and kind != .MemCmp)
    {
        let isWritten = i == 0 and kind != .MemCmp
        let given     = convert(body, values[i], body.program.types.blockPointerTo(Native.Void, isWritten ? .Zero : .Const), list[i])
        return given.isError() ? given : rejectArgument(body, values[i], node)
    }

    let size = convert(body, values[2], Native.U64, list[2])
    let fill = kind == .MemSet ? convert(body, values[1], Native.U8, list[1]) : Operand.nothing()
    if size.isError() or fill.isError()
    {
        return Operand.error()
    }

    let first  = body.scalar(values[0])
    let second = kind == .MemSet ? NoValue : body.scalar(values[1])
    if not showsNumbers(body, values[0]) or
       not hasBytes(body, values[0], size, list[0]) or
       kind != .MemSet and
       (not showsNumbers(body, values[1]) or not hasBytes(body, values[1], size, list[1])) or
       kind != .MemCmp and
       not writesValues(body, values[0], kind == .MemSet ? Operand.nothing() : values[1], fill)
    {
        markRaw(body, .Memory, node)
    }

    if kind != .MemCmp
    {
        checkElementRange(body, first, size, 1)
        if second != NoValue
        {
            checkElementRange(body, second, size, 1)
        }

        // A fixed range can use the short borrow check even when a helper fills or moves it.
        if size.kind == .Constant
        {
            guardRange(body, first, NoValue, size.bits, node)
        }
        else
        {
            guardRange(body, first, body.scalar(size), 1, node)
        }

        if size.kind == .Constant and (kind == .MemCpy or kind == .MemSet and fill.kind == .Constant and fill.bits == 0)
        {
            // These lower to one write. The explicit check covers its full range, including
            // pointers into stack storage. Do not have guardWrites check the same bytes again.
            let previous = builder.isGuarded
            defer builder.isGuarded = previous
            builder.isGuarded = false
            if kind == .MemCpy
            {
                builder.copyMemory(first, 0, second, 0, size.bits)
            }
            else
            {
                builder.clearMemory(first, 0, size.bits)
            }

            return Operand.nothing()
        }
    }

    let types  = ref body.program.types
    let bytes  = types.blockPointerTo(Native.U8)
    let source = types.blockPointerTo(Native.U8, .Const)
    if kind == .MemSet
    {
        return callMemory(body, "fill", [Operand.value(bytes, first), fill, size], node)
    }

    if kind != .MemCmp
    {
        return callMemory(body, "move", [Operand.value(bytes, first), Operand.value(source, second), size], node)
    }

    if not needsOrder
    {
        let same = builder.compute(.MemEqual, .I8, first, second, body.scalar(size))
        let different = builder.compare(.Eq, .I8, same, builder.constant(.I8, 0))
        return Operand.value(Native.S32, builder.compute(.ExtendU, .I32, different))
    }

    // The ordering routine compares the bytes itself. Avoid a first scan for equality.
    let order = callMemory(body, "compare", [Operand.value(source, first), Operand.value(source, second), size], node)
    if not builder.isDead
    {
        builder.target.code.backPtr().detail = ByteOrderCall
    }

    return order
}

// Brings a place of the memory closer, whatever its address.
func lowerPrefetch(body: *Body, node: NodeId, value: Operand)->Operand
{
    let kind = body.kindOf(value.type)
    if kind == .Null
    {
        return Operand.nothing()
    }

    if not isMemory(body, value, false)
    {
        return rejectArgument(body, value, node)
    }

    body.builder.emit({op: .Prefetch, dst: NoValue, a: body.scalar(value), b: NoValue})
    return Operand.nothing()
}
