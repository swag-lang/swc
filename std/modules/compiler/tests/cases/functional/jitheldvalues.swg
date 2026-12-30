#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

const PoolCount = 26_u32

// Writes functions whose results are more than the registers can hold, and are most often read right after they are
// written: one goes to the stack, and the next instruction has it in a scratch register still.
struct HeldWriter
{
    dice: IrDice
    b:    IrBuilder
    pool: [PoolCount] u32
    type: IrType
    last: u32
}

impl HeldWriter
{
    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        .type = .dice.pick([IrType.I32, .I32, .I64, .F64, .F32])
        discard .b.begin("held", .I64, [.I64, .I64, .I64, .I64])
        for i in PoolCount
        {
            let bits = .b.binary(.Add, .I64, .b.binary(.Mul, .I64, i & 3, .b.constant(.I64, i * 77 + 3)), .b.constant(.I64, i))
            .pool[i] = .b.value(.type)
            .b.copy(.pool[i], .fromBits(bits))
        }

        let turn = .b.value(.I64)
        let body = .b.newBlock()
        let next = .b.newBlock()
        .b.copy(turn, .b.constant(.I64, 0))
        .last = .pool[0]
        .b.jump(body)
        .b.enter(body)
        for _ in 60
        {
            .step()
        }

        .b.copy(turn, .b.binary(.Add, .I64, turn, .b.constant(.I64, 1)))
        .last = .pool[0]
        .b.branch(.b.compare(.LtU, .I64, turn, .b.constant(.I64, 3)), body, next)
        .b.enter(next)
        var hash = .b.constant(.I64, 7)
        for value in .pool
        {
            hash = .b.binary(.Add, .I64, .b.binary(.Mul, .I64, hash, .b.constant(.I64, 31)), .toBits(value))
        }

        .b.ret(.I64, hash)
    }

    mtd fromBits(bits: u32)->u32
    {
        if .type == .I64
        {
            return bits
        }

        let half = .b.emit(.Truncate, .I32, .I32, bits)
        return .type == .I32 ? half : .b.emit(.IntToFloatS, .type, .type, .b.binary(.And, .I32, half, .b.constant(.I32, 0xFFFF)))
    }

    // A value without a number becomes zero, whose bits are the same everywhere.
    mtd toBits(value: u32)->u32
    {
        if .type == .I64
        {
            return value
        }

        if .type == .I32
        {
            return .b.emit(.ExtendU, .I64, .I64, value)
        }

        let isSmall = .b.compare(.LtF, .type, value, .number(1000000))
        return .b.emit(.ExtendU, .I64, .I64, isSmall)
    }

    mtd number(x: f64)->u32
    {
        return .b.constant(.type, .type == .F64 ? cast #bit(u64, x) : cast(u64, cast #bit(u32, cast(f32, x))))
    }

    // Computes one result from the last one, on either side, and puts it in the pool.
    mtd step()
    {
        let other  = .pool[.dice.below(PoolCount)]
        let place  = .dice.below(PoolCount)
        let again  = .dice.chance(80) ? .last : .pool[.dice.below(PoolCount)]
        let isLeft = .dice.chance(50)
        let a      = isLeft ? again : other
        let b      = isLeft ? other : again
        var result: u32
        if .type == .F32 or .type == .F64
        {
            result = .b.binary(.dice.pick([IrOp.AddF, .SubF, .MulF]), .type, a, b)
            if .dice.chance(30)
            {
                result = .b.binary(.dice.pick([IrOp.AddF, .SubF]), .type, .b.binary(.MulF, .type, a, b), .pool[.dice.below(PoolCount)])
            }

            // The numbers stay small enough to compare.
            result = .b.binary(.MulF, .type, result, .number(0.0009765625))
        }
        else
        {
            switch .dice.below(8)
            {
            case 0:
                result = .b.binary(.Mul, .type, a, b)

            case 1:
                result = .b.binary(.Mul, .type, a, .b.constant(.type, .dice.pick([3_u64, 7, 40, 1000003])))

            case 2:
                let bits  = .type == .I64 ? 64_u64 : 32
                let count = 1 + .dice.below(30)
                result = .b.binary(.Or, .type, .b.binary(.Shl, .type, a, .b.constant(.type, count)), .b.binary(.ShrU, .type, a, .b.constant(.type, bits - count)))

            case 3:
                let isLess = .b.compare(.dice.pick([IrOp.LtU, .LtS, .Eq]), .type, a, b)
                result = .b.emit(.ExtendU, .type, .type, isLess)

            default:
                result = .b.binary(.dice.pick([IrOp.Add, .Sub, .Xor, .And, .Or, .Add, .Xor]), .type, a, b)
            }
        }

        .b.copy(.pool[place], result)
        .last = .pool[place]
    }
}

// Returns how many times `code` writes the scratch register r10 to the stack and has the next instruction read this
// place in an operation between integers.
func countRereads(code: [..] const u8)->u32
{
    var count = 0_u32
    for i in 0 until code.count - 12
    {
        if code[i] & 0xF7 == 0x44 and
           code[i + 1] == 0x89 and
           code[i + 2] == 0x54 and
           code[i + 3] == 0x24
        {
            let at     = code[i + 5] & 0xF0 == 0x40 ? i + 6 : i + 5
            let opcode = code[at]
            let isAlu  = opcode < 0x40 and opcode & 7 == 3
            if isAlu and
               code[at + 1] & 0xC7 == 0x44 and
               code[at + 2] == 0x24 and
               code[at + 3] == code[i + 4]
            {
                count += 1
            }
        }
    }

    return count
}

// The value that just went to the stack is read from the register that still holds it, whatever the operation and
// the side it is on.
#test
{
    for seed in seedCount(300)
    {
        var writer: HeldWriter
        writer.write(seed)
        let module = ref writer.b.module
        Swag.require(verifyModule(module).isValid(), verifyModule(module).message)
        Swag.require(checkModule(module), Format.toString("seed %", seed).toString())

        var emitter = X64.Emitter{module: module, abi: X64.abiOf(.SystemV), isNative: true}
        emitter.begin()
        emitter.emit(0)
        emitter.asm.finish()
        let bytes = emitter.asm.code.toSlice()[emitter.functions[0] until emitter.functions[0] + emitter.sizes[0]]
        Swag.require(countRereads(bytes) == 0, Format.toString("seed % reads % values again", seed, countRereads(bytes)).toString())
    }
}
