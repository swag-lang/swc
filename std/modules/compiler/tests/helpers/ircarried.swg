#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes random loops of one block that read what the turns before wrote, or almost.
//
// A function gets two addresses, in the same variable or not, and a number of turns. The loop reads and
// writes elements at small distances from its counter, whatever their order, and computes with what it
// read. Its counter has 32 or 64 bits, starts anywhere near zero and can change in the middle of the block.
struct IrCarriedWriter
{
    dice:    IrDice
    builder: IrWriter
    type:    IrType
    index:   IrType
    counter: u32
    last:    u32     // Value written by the instruction before
}

private const CarriedBytes = 512_u32
private const CarriedTypes: [6] IrType = [.I32, .I32, .I64, .I16, .F32, .F64]
private const CarriedSums:  [4] IrOp   = [.Add, .Sub, .Xor, .Mul]

func buildCarriedModule(seed: u64)->IrModule
{
    var module: IrModule
    var writer = IrCarriedWriter{dice: IrDice{seed}, builder: IrWriter{ref module, 0, 0}}
    writer.write(ref module)
    return module
}

// Returns whether the loops of `seed` do the same in the interpreter, optimized or not, and as machine code.
func checkCarried(seed: u64)->bool
{
    var module = buildCarriedModule(seed)
    let source = module
    optimizeModule(ref module, .Full)
    return verifyModule(ref source).isValid() and
           verifyModule(ref module).isValid() and
           checkModule(ref module, ref source)
}

// Returns how many values a block loads for a loop of one block that writes them again.
func countCarried(module: *const IrModule)->u32
{
    var count = 0_u32
    for ref function in module.functions
    {
        var isLoaded: Array!{bool}
        isLoaded.resize(function.values.count)
        for ref inst in function.code where inst.op == .Load
        {
            isLoaded[inst.dst] = true
        }

        for block, i in function.blocks
        {
            let last = function.code[block.first + block.count - 1]
            if last.op != .Branch or last.a != i and last.b != i
            {
                continue
            }

            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if inst.dst != NoValue and
                   inst.op != .Load and
                   inst.op != .Branch and
                   isLoaded[inst.dst]
                {
                    count += 1
                }
            }
        }
    }

    return count
}

impl IrCarriedWriter
{
    mtd write(module: *IrModule)
    {
        .type    = .dice.pick(CarriedTypes)
        .index   = .dice.chance(50) ? IrType.I32 : IrType.I64
        .builder = IrWriter.start(module, "work", .I64, [.I64, .I64, .I64])
        .builder.function().isKept = .dice.chance(70)
        .writeLoop([0_u32, 1], 2)
        .builder.ret(.builder.integer(.I64, 0))

        .builder = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
        let b      = ref .builder
        let slots  = [b.slot(CarriedBytes, 16), b.slot(CarriedBytes, 16)]
        let hash   = b.value(.I64)
        let number = b.value(.I64)
        b.copy(hash, b.integer(.I64, 7))
        b.copy(number, 0)
        for slot in slots
        {
            for at in CarriedBytes / sizeOf(.type)
            {
                b.copy(number, b.op(.Add, .I64, b.op(.Mul, .I64, number, b.integer(.I64, 0x5851F42D4C957F2D)), b.integer(.I64, 0x14057B7EF767814F)))
                b.store(.type, b.op(.SlotAddress, .I64, slot), .numberOf(b.op(.ShrU, .I64, number, b.integer(.I64, 40))), at * sizeOf(.type))
            }
        }

        let size   = sizeOf(.type)
        let first  = b.op(.SlotAddress, .I64, slots[0], imm: 64)
        let second = b.op(.SlotAddress, .I64, .dice.pick(slots), imm: 64 + size * .dice.below(4))
        let turns  = b.op(.Add, .I64, b.op(.And, .I64, 1, b.integer(.I64, 15)), b.integer(.I64, 1))
        discard b.call(.Call, .I64, 0, [first, second, turns])
        .writeLoop([first, .dice.chance(50) ? second : b.op(.SlotAddress, .I64, slots[1], imm: 64)], turns)
        for slot in slots
        {
            for at in CarriedBytes / 8
            {
                let word  = b.op(.Load, .I64, b.op(.SlotAddress, .I64, slot), imm: at * 8)
                let mixed = b.op(.Mul, .I64, b.op(.Xor, .I64, hash, word), b.integer(.I64, 0x100000001B3))
                b.copy(hash, b.op(.Xor, .I64, mixed, b.op(.ShrU, .I64, mixed, b.integer(.I64, 29))))
            }
        }

        b.ret(hash)
    }

    // Returns a small number of the current type.
    private mtd numberOf(bits: u32)->u32
    {
        let b     = ref .builder
        let small = b.op(.And, .I64, bits, b.integer(.I64, 1023))
        switch .type
        {
        case .I64:       return small
        case .F32, .F64: return b.op(.IntToFloatS, .type, small)
        default:         return b.op(.Truncate, .type, small)
        }
    }

    // Writes a loop of one to sixteen turns, with a test at its start as a front end does.
    private mtd writeLoop(addresses: [2] u32, turns: u32)
    {
        let b     = ref .builder
        let step  = 1 + .dice.below(8) / 6
        let start = .dice.below(4)
        let test  = b.addBlock()
        let body  = b.addBlock()
        let done  = b.addBlock()
        let limit = b.op(.Add, .I64, turns, b.integer(.I64, start))
        let end   = .index == .I32 ? b.op(.Truncate, .I32, limit) : limit
        .counter = b.value(.index)
        .last    = b.value(.type)
        b.copy(.last, .numberOf(turns))
        b.copy(.counter, b.integer(.index, start))
        b.jump(test)

        b.begin(test)
        let op = .dice.chance(50) ? IrOp.LtU : IrOp.LtS
        b.branch(b.op(op, .index, .counter, end), body, done)

        b.begin(body)
        let count  = 2 + .dice.below(5)
        let stepAt = .dice.chance(30) ? .dice.below(count) : count
        for i in count
        {
            if i == stepAt
            {
                b.copy(.counter, b.op(.Add, .index, .counter, b.integer(.index, step)))
            }

            .writeAccess(.dice.chance(70) ? addresses[0] : addresses[1], i == count - 1 or .dice.chance(40))
        }

        if stepAt == count
        {
            b.copy(.counter, b.op(.Add, .index, .counter, b.integer(.index, step)))
        }

        b.jump(test)
        b.begin(done)
    }

    private mtd writeAccess(base: u32, isStore: bool)
    {
        let b    = ref .builder
        let size = sizeOf(.type)

        // The distance is in the index, in the instruction, or not even a number of elements.
        let distance = cast(s64, .dice.below(5)) - 2
        let isInside = .dice.chance(50)
        let moved    = isInside and distance ? b.op(.Add, .index, .counter, b.integer(.index, distance)) : .counter
        let wide     = .index == .I64 ? moved : b.op(.dice.chance(50) ? .ExtendU : .ExtendS, .I64, moved)
        let address  = b.op(.Add, .I64, base, b.op(.Mul, .I64, wide, b.integer(.I64, size)))
        let odd      = .dice.chance(10) ? cast(s64, size / 2) : 0
        let offset   = cast #bit (u64, (isInside ? 0_s64 : distance * size) + odd)
        if isStore
        {
            b.store(.type, address, .last, offset)
            return
        }

        let value = b.op(.Load, .type, address, imm: offset)
        if isFloat(.type)
        {
            // The numbers stay finite and exact.
            let half = .type == .F32 ? b.float32(0.5) : b.float(0.5)
            b.copy(.last, b.op(.AddF, .type, b.op(.MulF, .type, .last, half), value))
        }
        else
        {
            b.copy(.last, b.op(.dice.pick(CarriedSums), .type, .last, value))
        }
    }
}
