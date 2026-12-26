#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const Words = 8_u32     // Integers of 64 bits in the memory that the code changes

const Operations: [5] IrOp   = [.Add, .Sub, .And, .Or, .Xor]
const Types:      [4] IrType = [.I8, .I16, .I32, .I64]

func bytesOf(type: IrType)->u32 => type == .I8 ? 1 : type == .I16 ? 2 : type == .I32 ? 4 : 8

// Writes changes of the integers of a stack slot, most of them with nothing between the load and the store.
func addUpdates(module: *IrModule, dice: *IrDice, count: u32)
{
    var b      = IrWriter.start(module, "updates", .I64, [.I64, .I64, .I64, .I64])
    let slot   = b.slot(Words * 8 + 8)
    let memory = b.op(.SlotAddress, .I64, slot)
    for i in Words + 1
    {
        b.store(.I64, memory, b.op(.Mul, .I64, b.op(.Add, .I64, i & 3, b.integer(.I64, i)), b.integer(.I64, 0x9E37_79B9)), i * 8)
    }

    let sum    = b.value(.I64)
    let moving = b.value(.I64)
    let held   = b.value(.I64)
    b.copy(sum, b.integer(.I64, 1))
    b.copy(moving, b.op(.And, .I64, 2, b.integer(.I64, Words - 1)))
    b.copy(held, 3)
    for count
    {
        let type  = Types[dice.below(4)]
        let place = b.op(.Add, .I64, memory, b.op(.Shl, .I64, moving, b.integer(.I64, 3)))
        let from  = dice.below(8 / bytesOf(type) + 1) * bytesOf(type)
        var load  = b.op(.Load, type, place, imm: from)
        let wide  = dice.chance(50) ? held : 1
        let small = dice.chance(60) ? cast(s64, dice.below(200)) - 100 : cast(s64, dice.below(100000)) - 50000
        var other = dice.chance(40) ? b.integer(type, small) : type == .I64 ? wide : b.op(.Truncate, type, wide)
        if dice.chance(20)
        {
            let copy = b.value(type)
            b.copy(copy, other)
            other = copy
        }

        // What comes between can write the place, or change what the store needs.
        for isLate in [false, true]
        {
            var hasChange = dice.chance(35)
            if isLate
            {
                let isTurned = dice.chance(30)
                load = b.op(Operations[dice.below(5)], type, isTurned ? other : load, isTurned ? load : other)
            }

            if not hasChange
            {
                continue
            }

            switch dice.below(7)
            {
            case 0: b.store(.I8, memory, b.integer(.I8, 77), dice.below(Words * 8))
            case 1: b.copy(moving, b.op(.And, .I64, b.op(.Add, .I64, moving, b.integer(.I64, 1)), b.integer(.I64, Words - 1)))
            case 2: b.copy(held, b.op(.Add, .I64, held, 0))
            case 3: b.copy(sum, b.op(.Xor, .I64, sum, type == .I64 ? load : b.op(.ExtendU, .I64, load)))
            case 4: b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, memory, imm: dice.below(Words) * 8)))
            case 5: b.copy(sum, b.op(.Select, .I64, sum, held, b.op(.LtS, .I64, sum, held)))
            case 6: b.copy(other, b.op(.Add, type, other, b.integer(type, 1)))
            }
        }

        // The address can be computed again, or be another one.
        let isSame = dice.chance(85)
        b.store(type, isSame ? place : b.op(.Add, .I64, memory, b.op(.Shl, .I64, moving, b.integer(.I64, 3))), load, dice.chance(90) ? from : 0)
    }

    for i in Words + 1
    {
        b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), b.op(.Load, .I64, memory, imm: i * 8)))
    }

    b.ret(b.op(.Xor, .I64, sum, b.op(.Add, .I64, held, moving)))
}

// The code of many changes does what it says, as it is written and once optimized.
#test
{
    for seed in seedCount(600)
    {
        var module: IrModule
        var dice = IrDice{seed}
        addUpdates(ref module, ref dice, 1 + dice.below(8))
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        let source = module
        optimizeModule(ref module)
        Swag.require(checkModule(ref source), Format.toString("seed %", seed).toString())
        Swag.require(checkModule(ref module, ref source), Format.toString("optimized seed %", seed).toString())
    }
}

// Tells what is around the change of an integer.
enum UpdateShape
{
    Alone
    Turned     // The integer is the second operand
    Constant
    Written     // A store that can write the same place is between both
    Moved       // The address changes in between
    Raised      // The other operand changes in between
    Shown       // The new value has another use
    Kept        // The old one has
    Tested      // One comparison makes two choices, before and after the change
}

// Compiles `p[i] = p[i] op v`, and returns how many instructions do an operation of `type` in memory.
func updatesIn(shape: UpdateShape, op: IrOp, type: IrType)->u32
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "update", .I64, [.I64, .I64, .I64, .I64])
    let index = b.value(.I64)
    let other = b.value(type)
    let sum   = b.value(.I64)
    b.copy(index, 1)
    b.copy(sum, 3)
    b.copy(other, type == .I64 ? 2 : b.op(.Truncate, type, 2))
    let scale = b.integer(.I64, bytesOf(type) == 8 ? 3 : bytesOf(type) == 4 ? 2 : bytesOf(type) == 2 ? 1 : 0)
    let place = b.op(.Add, .I64, 0, b.op(.Shl, .I64, index, scale))
    let truth = shape == .Tested ? b.op(.LtS, .I64, 2, 3) : 0
    if shape == .Tested
    {
        b.copy(sum, b.op(.Select, .I64, index, sum, truth))
    }

    let old   = b.op(.Load, type, place, imm: 8)
    let right = shape == .Constant ? b.integer(type, 99) : other
    let new   = b.op(op, type, shape == .Turned ? right : old, shape == .Turned ? old : right)
    let one   = b.integer(.I64, 1)
    switch shape
    {
    case .Written: b.store(.I8, 3, b.integer(.I8, 5))
    case .Moved:   b.copy(index, b.op(.Add, .I64, index, one))
    case .Raised:  b.copy(other, b.op(.Add, type, other, b.integer(type, 1)))
    default:       break
    }

    let after = shape == .Moved ? b.op(.Add, .I64, 0, b.op(.Shl, .I64, index, scale)) : place
    b.store(type, after, new, 8)
    if shape == .Shown or shape == .Kept
    {
        let shown = shape == .Shown ? new : old
        b.copy(sum, type == .I64 ? shown : b.op(.ExtendU, .I64, shown))
    }

    if shape == .Tested
    {
        b.copy(sum, b.op(.Xor, .I64, sum, b.op(.Select, .I64, 2, 3, truth)))
    }

    if shape == .Raised
    {
        b.copy(sum, type == .I64 ? other : b.op(.ExtendU, .I64, other))
    }

    b.ret(sum)
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)

    // The memory and the result are those of the same operations, whatever the registers.
    var memory: [Words] u64
    for v in VariantCount
    {
        for i in memory.count
        {
            memory[i] = 0x1234_5678_9ABC_DEF0_u64 * (i * 2 + 1)
        }

        // The last argument is a number, or the address that a store writes.
        let variant = compileVariant(ref module, v)
        let bytes   = cast([*] u8, ref memory[0])
        let value   = 0x55AA_1122_3344_0F0F_u64
        let last    = shape == .Written ? cast(u64, bytes + 8 + bytesOf(type)) : 9
        let start   = readAt(bytes + 8 + bytesOf(type), type)
        let result  = variant.call(0, cast(u64, bytes), 1, value, last)
        let added   = shape == .Constant ? 99_u64 : value
        let left    = shape == .Turned ? added : start
        let term    = shape == .Turned ? start : added
        let raw     = op == .Add ? left + term : op == .Sub ? left - term : op == .And ? left & term : op == .Or ? left | term : left ^ term
        let mask    = type == .I64 ? Swag.U64.Max : (1_u64 << (bytesOf(type) * 8)) - 1
        let wanted  = raw & mask
        Swag.require(readAt(bytes + 8 + bytesOf(type) * (shape == .Moved ? 2 : 1), type) == wanted, Format.toString("% % %", shape, op, type).toString())
        switch shape
        {
        case .Shown:  Swag.require(result == wanted)
        case .Kept:   Swag.require(result == start)
        case .Tested: Swag.require(result == (cast #bit(s64, value) < cast #bit(s64, last) ? 1 ^ value : 0))
        case .Raised: Swag.require(result == ((value + 1) & mask))
        default:      Swag.require(result == last)
        }
    }

    let program = expect JitProgram.compile(ref module)
    let code    = Swag.makeSlice(cast(*const u8, program.address(0)), program.machineCodeSize())
    let number  = cast(u8, op == .Add ? 0 : op == .Or ? 1 : op == .And ? 4 : op == .Sub ? 5 : 6)
    let isByte  = type == .I8
    var count   = 0_u32
    for i in code.count - 3
    {
        // The address has an index and a short distance. A constant can be added instead of subtracted.
        let form    = code[i + 1]
        let isUsed  = (form & 0xC7) == 0x44
        let isPlain = code[i] == (number << 3) + (isByte ? 0 : 1)
        let isShort = code[i] == (isByte ? 0x80 : 0x83) and (((form >> 3) & 7) == number or op == .Sub and ((form >> 3) & 7) == 0)

        // The constant of an addition to a register can look like the start of the next instruction.
        let isInside = i >= 2 and code[i - 2] == 0x83 and code[i - 1] >= 0xC0
        count += isUsed and (isPlain or isShort) and not isInside ? 1 : 0
    }

    return count
}

func readAt(at: *const u8, type: IrType)->u64
{
    var value: u64
    Memory.copy(cast(*u8, ref value), at, bytesOf(type))
    return value
}

// One instruction changes the integer, when it can.
#test
{
    for shape in UpdateShape
    {
        for op in Operations
        {
            for type in Types
            {
                let isOne = shape == .Alone or shape == .Constant or shape == .Tested or shape == .Turned and op != .Sub
                Swag.require(updatesIn(shape, op, type) == (isOne ? 1 : 0), Format.toString("% % %", shape, op, type).toString())
            }
        }
    }
}
