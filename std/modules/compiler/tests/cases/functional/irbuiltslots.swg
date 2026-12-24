#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

const StructBytes = 48_u32

// Adds a function that builds a structure from its default value, which is data, and from its parameters, then copies
// it to `copies` places. It returns a sum of what these places hold.
func addBuilder(module: *IrModule, dice: *IrDice, copies: u32)
{
    var touch = IrWriter.start(module, "touch", .I64, [.I64])
    touch.ret(touch.op(.Load, .I64, 0))
    touch.function().isKept = true

    var b = IrWriter.start(module, "build", .I64, [.I64, .I64, .I64, .I64])
    for i in StructBytes
    {
        module.data.add(cast(u8, i * 7 + 1))
    }

    let memory = b.op(.SlotAddress, .I64, b.slot(StructBytes * copies))
    let value  = b.op(.SlotAddress, .I64, b.slot(StructBytes))
    let data   = b.op(.GlobalAddress, .I64)
    b.function().code[b.function().code.count - 1].detail = 1
    b.function().isKept = true
    copyBytes(ref b, value, data)
    let types: [6] IrType = [.I64, .I32, .I8, .I32, .I64, .I16]
    let places: [6] u32   = [0, 8, 13, 20, 24, 38]
    let first = dice.below(6)
    for i in 2 + dice.below(4)
    {
        let field = (first + i) % 6
        let param = dice.below(4)
        let type  = types[field]
        b.store(type, value, type == .I64 ? param : b.op(.Truncate, type, param), places[field])
    }

    for i in copies
    {
        copyBytes(ref b, b.op(.Add, .I64, memory, b.integer(.I64, i * StructBytes)), value)
    }

    // The copies are in memory for good.
    var sum = b.call(.Call, .I64, 0, [memory])
    for i in StructBytes * copies / 8
    {
        let word = b.op(.Load, .I64, b.op(.Add, .I64, memory, b.integer(.I64, i * 8)))
        sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), word)
    }

    b.ret(sum)
}

func copyBytes(b: *IrWriter, target, source: u32)
{
    b.emit({op: .MemCopy, dst: NoValue, a: target, b: source, imm: StructBytes})
}

func resultOf(module: *const IrModule)->u64
{
    var interpreter: Interpreter
    requireLoaded(ref interpreter, module)
    let result = interpreter.call(1, [0x1234_5678_9ABC_DEF0, 3, 0xFFFF_FFFF_FFFF_FF00, 77])
    Swag.require(result.status == .Finished)
    return result.value
}

// A structure that a function builds and copies once is written directly in its destination, with the same bytes.
#test
{
    for seed in seedCount(200)
    {
        for copies in [1_u32, 2]
        {
            var module: IrModule
            var dice = IrDice{seed}
            addBuilder(ref module, ref dice, copies)
            let source = module
            var promoter: SlotPromoter
            discard promoter.run(ref module.functions[1])
            let after = verifyModule(ref module)
            Swag.require(after.isValid(), after.message.toString())
            Swag.require(resultOf(ref module) == resultOf(ref source), Format.toString("seed %", seed).toString())
            if copies != 1
            {
                continue
            }

            for ref inst in module.functions[1].code
            {
                Swag.require(inst.op != .MemCopy, Format.toString("seed %", seed).toString())
            }
        }
    }
}
