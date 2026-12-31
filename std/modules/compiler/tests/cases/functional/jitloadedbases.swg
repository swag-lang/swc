#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

const Cells = 32_u32     // Integers of the array
const Table = 0_u64      // Where the address of the array is in the slot
const First = 16_u64     // Where the array is

// Writes functions that read the address of an array from memory at each access, as the methods of a list do.
struct BaseWriter
{
    dice:  IrDice
    b:     IrBuilder
    slot:  u32
    index: u32     // A variable that the code changes
    hash:  u32
}

impl BaseWriter
{
    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        discard .b.begin("bases", .I64, [.I64, .I64, .I64, .I64])
        .slot  = .b.emit(.SlotAddress, .I64, .I64, .b.slot(First + (Cells + 2) * 8), NoValue)
        .index = .b.value(.I64)
        .hash  = .b.value(.I64)
        for i in Cells + 2
        {
            .b.store(.I64, .slot, .b.constant(.I64, cast(u64, i + 1) * 0x9E37_79B9_7F4A_7C15), First + i * 8)
        }

        .b.store(.I64, .slot, .b.binary(.Add, .I64, .slot, .b.constant(.I64, First)), Table)
        .b.copy(.index, .b.binary(.And, .I64, 0, .b.constant(.I64, 15)))
        .b.copy(.hash, 1)
        for _ in 12
        {
            .access()
        }

        .b.ret(.I64, .hash)
    }

    mtd mix(value: u32)
    {
        .b.copy(.hash, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, .hash, .b.constant(.I64, 31)), value))
    }

    // Reads or writes at an index, after something that can change what the address is made of.
    mtd access()
    {
        let isKept = .dice.chance(50)
        let index  = isKept ? .index : .b.binary(.And, .I64, .dice.below(4), .b.constant(.I64, 15))
        let scale  = .dice.below(4)
        let place  = scale ? .b.binary(.Shl, .I64, index, .b.constant(.I64, scale)) : index
        let base   = .b.load(.I64, .slot, Table)
        let sum    = .dice.chance(50) ? .b.binary(.Add, .I64, place, base) : .b.binary(.Add, .I64, base, place)
        if .dice.chance(30)
        {
            .b.copy(.index, .b.binary(.And, .I64, .b.binary(.Add, .I64, .index, .b.constant(.I64, 3)), .b.constant(.I64, 15)))
        }

        if .dice.chance(20)
        {
            // The array starts elsewhere, for the next accesses only.
            let next = .b.constant(.I64, First + .dice.below(2) * 8)
            .b.store(.I64, .slot, .b.binary(.Add, .I64, .slot, next), Table)
        }

        for _ in 1 + .dice.below(5)
        {
            let type = .dice.pick([IrType.I64, .I32, .I8])
            if .dice.chance(25)
            {
                .b.store(type, sum, type == .I64 ? .hash : .b.unary(.Truncate, type, .hash), .dice.below(2) * 8)
                continue
            }

            let cell = .b.load(type, sum, .dice.below(2) * 8)
            .mix(type == .I64 ? cell : .b.unary(.ExtendU, .I64, cell))
        }

        if .dice.chance(15)
        {
            .mix(.b.binary(.Sub, .I64, sum, base))
        }

        if .dice.chance(50)
        {
            .mix(.dice.chance(50) ? index : place)
        }
    }
}

// Tells whether an access of `body` adds an index to an address that comes from memory.
func hasIndexedBase(body: *const X64.Body)->bool
{
    for ref inst in body.insts
    {
        let isAccess = inst.op == .Load or inst.op == .Store or (inst.flags & (.MemA | .MemB)) != .Zero
        if not isAccess
        {
            continue
        }

        let address = ref body.addresses[inst.c]
        if address.kind != .Value or address.index == NoValue
        {
            continue
        }

        let info = body.values[address.base]
        if info.defs == 1 and info.lastDef and body.insts[info.lastDef - 1].op == .Load
        {
            return true
        }
    }

    return false
}

#test
{
    var found = 0_u32
    let seeds = 300_u64
    for seed in seeds
    {
        var writer: BaseWriter
        writer.write(seed)
        let module = ref writer.b.module
        requireRight(module, seed)
        let body = bodyOf(module)
        found += hasIndexedBase(ref body) ? 1 : 0
        var optimized = deref module
        requireOptimized(ref optimized, module, seed)
    }

    Swag.require(found > seeds / 2, Format.toString("%", found).toString())
}

// Tells what follows the read of `list[index]`, whose table is in memory.
private enum IndexShape
{
    Kept     // The index is still needed
    Scaled
    Dead         // The addition can take the register of the index
    Changed      // The index changes before the access
    Returned     // The address itself is needed
}

#test
{
    // The index goes in the access when this spares an instruction.
    for shape in IndexShape
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "read", .I64, [.I64, .I64])
        let index = b.value(.I64)
        b.copy(index, b.op(.And, .I64, 1, b.integer(.I64, 24)))
        let place = shape == .Scaled ? b.op(.Shl, .I64, index, b.integer(.I64, 3)) : index
        let sum   = b.op(.Add, .I64, place, b.op(.Load, .I64, 0))
        if shape == .Changed
        {
            b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 8)))
        }

        let cell = b.op(.Load, .I64, sum)
        switch shape
        {
        case .Kept, .Changed: b.ret(b.op(.Xor, .I64, cell, index))
        case .Returned:       b.ret(b.op(.Xor, .I64, cell, b.op(.Xor, .I64, sum, index)))
        default:              b.ret(cell)
        }

        requireValid(ref module)
        let body = bodyOf(ref module)
        Swag.require(hasIndexedBase(ref body) == (shape == .Kept or shape == .Scaled))

        var cells: [32] u64
        for k in 32
        {
            cells[k] = k + 5
        }

        let table = cast(u64, ref cells)
        for v in VariantCount
        {
            let variant = compileVariant(ref module, v)
            for i in 3_u64
            {
                let bytes      = i * 8
                let after: u64 = shape == .Kept or shape == .Returned ? bytes : shape == .Changed ? bytes + 8 : 0
                let cell:  u64 = 5 + (shape == .Scaled ? bytes : i)
                let wanted     = cell ^ after ^ (shape == .Returned ? table + bytes : 0)
                Swag.require(variant.call(0, cast(u64, ref table), bytes, 0, 0) == wanted)
            }
        }
    }
}

// Tells how the blocks of a function read two arrays with one index.
private enum ScaleShape
{
    Shared
    Stored           // One of the accesses is a store
    OwnBlock         // The block of the shift has an access too
    ManyAccesses     // One addition serves three accesses
    OtherRead        // The number of bytes is also a result
    LongShift        // An address cannot multiply by sixteen
    Variable         // The index changes after the shift
    Elsewhere        // The index comes from another block than the shift
}

private const FirstKeptScale = ScaleShape.ManyAccesses

// Writes `if a[index] { a[index] } else { b[index] }`, with the shift before the branch. The parameters are both arrays and
// the index.
private func addScaled(module: *IrModule, shape: ScaleShape)
{
    var b     = IrWriter.start(module, "scaled", .I64, [.I64, .I64, .I64])
    let left  = b.addBlock()
    let right = b.addBlock()
    let index = b.value(.I64)
    b.emit({op: .And, type: .I64, dst: index, a: 2, b: b.integer(.I64, 7)})
    if shape == .Elsewhere
    {
        let next = b.addBlock()
        b.branch(b.op(.LtU, .I64, 2, b.integer(.I64, 100)), next, right)
        b.begin(next)
    }

    let bytes = b.op(.Shl, .I64, index, b.integer(.I64, shape == .LongShift ? 4 : 3))
    if shape == .Variable
    {
        b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    }

    var total = shape == .OtherRead ? bytes : index
    if shape == .OwnBlock
    {
        total = b.op(.Add, .I64, total, b.op(.Load, .I64, b.op(.Add, .I64, 0, bytes)))
    }

    b.branch(b.op(.LtU, .I64, 2, b.integer(.I64, 2)), left, shape == .Elsewhere ? left : right)
    for array, i in [0_u32, 1]
    {
        b.begin(i == 0 ? left : right)
        if shape == .Elsewhere and i == 1
        {
            b.ret(index)
            continue
        }

        let place = b.op(.Add, .I64, array, bytes)
        if shape == .Stored and i == 1
        {
            b.store(.I64, place, total)
        }

        var sum = b.op(.Add, .I64, total, b.op(.Load, .I64, place))
        if shape == .ManyAccesses
        {
            sum = b.op(.Add, .I64, b.op(.Add, .I64, sum, b.op(.Load, .I64, place)), b.op(.Load, .I64, place))
        }

        b.ret(sum)
    }
}

#test
{
    // The shift that two blocks share goes away when each address can do it.
    for shape in ScaleShape
    {
        var module: IrModule
        addScaled(ref module, shape)
        requireValid(ref module)
        let body   = bodyOf(ref module)
        var shifts = 0_u32
        for ref inst in body.insts where inst.op == .Shl
        {
            shifts += 1
        }

        Swag.require(shifts == (shape < FirstKeptScale ? 0_u32 : 1))
        for v in VariantCount
        {
            let variant = compileVariant(ref module, v)
            for index in 0_u64 until 4
            {
                var cells: [32] u64
                for k in 32
                {
                    cells[k] = k * 7 + 1
                }

                let place    = cast(u64, ref cells)
                let expected = runOver(ref module, 0, cells, [place, place + 64, index])
                for k in 32
                {
                    cells[k] = k * 7 + 1
                }

                Swag.require(variant.call(0, place, place + 64, index, 0) == expected)
            }
        }
    }
}

// A shift that only the first turn of a loop computes stays: the number changes at the next one, and the shift does not.
#test
{
    var module: IrModule
    var b      = IrWriter.start(ref module, "first", .I64, [.I64, .I64])
    let head   = b.addBlock()
    let start  = b.addBlock()
    let access = b.addBlock()
    let done   = b.addBlock()
    let turn   = b.value(.I64)
    let total  = b.value(.I64)
    b.copy(turn, b.integer(.I64, 0))
    b.copy(total, b.integer(.I64, 0))
    b.jump(head)
    b.begin(head)
    let number = b.op(.Add, .I64, turn, b.integer(.I64, 1))
    b.branch(b.op(.Eq, .I64, turn, b.integer(.I64, 0)), start, access)
    b.begin(start)
    let bytes = b.op(.Shl, .I64, number, b.integer(.I64, 3))
    b.jump(access)
    b.begin(access)
    b.copy(total, b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 100)), b.op(.Load, .I64, b.op(.Add, .I64, 0, bytes))))
    b.copy(turn, number)
    b.branch(b.op(.LtU, .I64, turn, 1), head, done)
    b.begin(done)
    b.ret(total)

    let cells = [5_u64, 6, 7, 8]
    for v in VariantCount
    {
        let variant = compileVariant(ref module, v)
        Swag.require(variant.call(0, cast(u64, ref cells), 3, 0, 0) == 60606)
    }
}

// The number of a function is not taken for a value when a call of another block gives the index.
#test
{
    const Functions = 200_u32

    var module: IrModule
    for i in Functions
    {
        var callee = IrWriter.start(ref module, Format.toString("callee%", i).toString(), .I64, [.I64])
        callee.ret(callee.op(.And, .I64, 0, callee.integer(.I64, 24)))
    }

    var b     = IrWriter.start(ref module, "caller", .I64, [.I64, .I64])
    let next  = b.addBlock()
    let done  = b.addBlock()
    let index = b.call(.Call, .I64, Functions - 1, [1])
    b.branch(b.op(.LtU, .I64, 1, b.integer(.I64, 100)), next, done)
    b.begin(next)
    b.ret(b.op(.Load, .I64, b.op(.Add, .I64, index, b.op(.Load, .I64, 0))))
    b.begin(done)
    b.ret(1)
    requireValid(ref module)

    let cells = [5_u64, 6, 7, 8]
    let table = cast(u64, ref cells)
    for v in VariantCount
    {
        let variant = compileVariant(ref module, v)
        Swag.require(variant.call(Functions, cast(u64, ref table), 16, 0, 0) == 7)
        Swag.require(variant.call(Functions, cast(u64, ref table), 100, 0, 0) == 100)
    }
}

// Every step of the computation of an argument is in the register of this argument.
#test
{
    var module: IrModule
    var callee = IrWriter.start(ref module, "callee", .I64, [.I64, .I64])
    callee.ret(callee.op(.Sub, .I64, 0, 1))
    var b     = IrWriter.start(ref module, "caller", .I64, [.I64, .I64, .I64])
    let one   = b.op(.Add, .I64, 1, 2)
    let two   = b.op(.Mul, .I64, 1, one)
    let three = b.op(.Xor, .I64, 1, two)
    let given = b.call(.Call, .I64, 0, [three, 1])
    b.ret(b.op(.Add, .I64, given, b.integer(.I64, 1)))
    requireValid(ref module)

    var body:      X64.Body
    var allocator: X64.Allocator
    let abi = X64.abiOf(.SystemV)
    body.build(ref module, 1)
    allocator.run(ref module, 1, ref body, ref abi, ref abi)
    for step in [one, two, three]
    {
        Swag.require(allocator.places[step] == X64.Rdi)
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref module, v)
        Swag.require(variant.call(1, 9, 5, 3, 0) == ((5 * 8) ^ 5) - 5 + 1)
    }
}
