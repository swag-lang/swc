#global private
#global #[Swag.Safety(.Overflow, false)]     // The numbers wrap

using Core

// Vectors that stay in registers, where the front end puts them in memory.

func optimizedCopy(module: *const IrModule)->IrModule
{
    var result = deref module
    optimizeModule(ref result, .Full)
    let state = verifyModule(ref result)
    if not state.isValid()
    {
        Console.println(state.message)
    }

    Swag.require(state.isValid())
    return result
}

func countOps(function: *const IrFunction, op: IrOp)->u32
{
    var count = 0_u32
    for ref inst in function.code where inst.op == op
    {
        count += 1
    }

    return count
}

// Random work gives the same result in the interpreter, optimized or not, and as machine code.
#test
{
    for seed in seedCount(40)
    {
        Swag.require(checkVectorValues(seed))
    }
}

// An operation on lanes of a stack variable needs no memory at all.
#test
{
    var module: IrModule
    var b      = IrWriter.start(ref module, "f", .I64, [.I64])
    let first  = b.op(.SlotAddress, .I64, b.slot(16, 16))
    let second = b.op(.SlotAddress, .I64, b.slot(16, 16))
    b.store(.I64, first, 0)
    b.store(.I64, first, 0, 8)
    b.emit({op: .Vector, type: .I32, dst: NoValue, a: second, b: first, imm: first, detail: vectorDetail(.Add, false)})
    b.ret(b.op(.Load, .I64, second, imm: 8))

    let result = optimizedCopy(ref module)
    let f      = ref result.functions[0]
    Swag.require(countOps(f, .Vector) == 0 and countOps(f, .Store) == 0 and countOps(f, .Load) == 0)
    Swag.require(countOps(f, .Packed) != 0)
}

// A read across two lanes, or an address that goes elsewhere, keeps the variable in memory.
#test
{
    for isShared in [false, true]
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "f", .I64, [.I64])
        let first  = b.op(.SlotAddress, .I64, b.slot(16, 16))
        let second = b.op(.SlotAddress, .I64, b.slot(16, 16))
        b.store(.I64, first, 0)
        b.store(.I64, first, 0, 8)
        b.emit({op: .Vector, type: .I32, dst: NoValue, a: second, b: first, imm: first, detail: vectorDetail(.Add, false)})
        if isShared
        {
            b.store(.I64, 0, second)
            b.ret(b.op(.Load, .I64, second, imm: 8))
        }
        else
        {
            b.ret(b.op(.Load, .I64, second, imm: 4))
        }

        let result = optimizedCopy(ref module)
        var stores = 0_u32
        for ref inst in result.functions[0].code where inst.op == .Store and inst.type == .V128
        {
            stores += 1
        }

        Swag.require(stores == 1)
    }
}

// What a constant holds is known when nothing can change it, and only then.
#test
{
    for isFixed in 2_u32
    {
        var module: IrModule
        module.data.resize(16)
        module.data[0] = 3
        module.data[8] = 3
        var b       = IrWriter.start(ref module, "f", .I64, [.I64])
        let slot    = b.op(.SlotAddress, .I64, b.slot(16, 16))
        let address = b.value(.I64)
        b.store(.I64, slot, 0)
        b.store(.I64, slot, 0, 8)
        b.emit({op: .GlobalAddress, type: .I64, dst: address, detail: isFixed})
        b.emit({op: .Vector, type: .I64, dst: NoValue, a: slot, b: slot, imm: address, detail: vectorDetail(.Add, false)})
        b.ret(b.op(.Load, .I64, slot))
        let result = optimizedCopy(ref module)
        Swag.require(countOps(ref result.functions[0], .Load) == 1 - isFixed)
    }
}

// The copy of a vector is a value too, but not the one of another variable of the same size.
#test
{
    for isVector in 2_u32
    {
        var module: IrModule
        var b    = IrWriter.start(ref module, "f", .Void, [.I64, .I64])
        let slot = b.op(.SlotAddress, .I64, b.slot(32, 16))
        b.emit({op: .MemCopy, dst: NoValue, a: slot, b: 0, imm: 32, detail: isVector})
        b.emit({op: .MemCopy, dst: NoValue, a: 1, b: slot, imm: 32, detail: isVector})
        b.retVoid()
        let result = optimizedCopy(ref module)
        let f      = ref result.functions[0]
        Swag.require(countOps(f, .MemCopy) == (isVector ? 0_u32 : 2))
        Swag.require(countOps(f, .Load) == isVector and countOps(f, .Store) == isVector)
    }
}

// A constant that an inner loop holds in a register keeps all its bytes in memory during the calls around.
#test
{
    for type in [IrType.V128, .V256]
    {
        for hasCall in [false, true]
        {
            for bits in [0xFFFF_FFFF_FFFF_FFFF_u64, 3, 0x8000_0000, 0x1234_5678_9ABC_DEF0]
            {
                for count in [1_u32, 6, 20]
                {
                    let source = buildSpilledConstants(type, hasCall, bits, count)
                    Swag.require(verifyModule(ref source).isValid())
                    var interpreter: Interpreter
                    requireLoaded(ref interpreter, ref source)
                    let wanted = interpreter.call(1, [5, 77])
                    Swag.require(wanted.isFinished())
                    for v in VariantCount
                    {
                        let program = compileVariant(ref source, v)
                        Swag.require(program.call(1, 5, 77, 0, 0) == wanted.value, Format.toString("% % % %", type, hasCall, bits, count).toString())
                    }
                }
            }
        }
    }
}

// Writes two loops, one in the other, that mix each of `count` vectors with a constant of its own.
func buildSpilledConstants(type: IrType, hasCall: bool, bits: u64, count: u32)->IrModule
{
    var module: IrModule
    var leaf = IrWriter.start(ref module, "leaf", .I64, [.I64])
    leaf.ret(leaf.op(.Mul, .I64, 0, leaf.integer(.I64, 31)))

    var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
    let loop  = b.addBlock()
    let inner = b.addBlock()
    let after = b.addBlock()
    let end   = b.addBlock()
    let turn  = b.value(.I64)
    let from  = b.op(.SlotAddress, .I64, b.slot(sizeOf(type), 16))
    for k in sizeOf(type) / 8
    {
        b.store(.I64, from, b.op(.Mul, .I64, 1, b.integer(.I64, k * 977 + 3)), k * 8)
    }

    var constants, sums: Array!{u32}
    for i in count
    {
        constants.add(b.op(.Const, type, imm: bits - #wrap i))
        sums.add(b.value(type))
        b.copy(sums[i], b.op(.Load, type, from))
    }

    b.jump(loop)
    b.begin(loop)
    if hasCall
    {
        b.copy(1, b.call(.Call, .I64, 0, [1]))
    }

    b.copy(turn, b.integer(.I64, 4))
    b.jump(inner)
    b.begin(inner)
    for i in count
    {
        let mixed = b.value(type)
        b.emit({op: .Packed, type: type, dst: mixed, a: sums[i], b: constants[i], imm: sums[i], detail: packedDetail(.Add, .I32, type == .V256)})
        b.copy(sums[i], mixed)
    }

    b.copy(turn, b.op(.Sub, .I64, turn, b.integer(.I64, 1)))
    b.branch(b.op(.Ne, .I64, turn, b.integer(.I64, 0)), inner, after)
    b.begin(after)
    b.copy(0, b.op(.Sub, .I64, 0, b.integer(.I64, 1)))
    b.branch(b.op(.Ne, .I64, 0, b.integer(.I64, 0)), loop, end)
    b.begin(end)
    var hash = 1_u32
    for i in count
    {
        b.store(type, from, sums[i])
        for k in sizeOf(type) / 8
        {
            hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, from, imm: k * 8))
        }
    }

    b.ret(hash)
    return module
}

// The end of a vector and the start of the next one are read without memory, from the lanes of the two.
#test
{
    for offset in [4_u64, 8, 15]
    {
        var module: IrModule
        module.data.resize(16)
        var b    = IrWriter.start(ref module, "f", .I64, [.I64, .I64])
        let pair = b.op(.SlotAddress, .I64, b.slot(32, 16))
        let part = b.op(.SlotAddress, .I64, b.slot(16, 16))
        for i in 4_u64
        {
            b.store(.I64, pair, b.op(.Mul, .I64, cast(u32, i % 2), b.integer(.I64, 0x0123_4567_89AB + i)), i * 8)
        }

        let next = b.op(.Add, .I64, pair, b.integer(.I64, 16))
        b.emit({op: .Vector, type: .I32, dst: NoValue, a: pair, b: pair, imm: pair, detail: vectorDetail(.Add, false)})
        b.emit({op: .Vector, type: .I32, dst: NoValue, a: next, b: next, imm: next, detail: vectorDetail(.Add, false)})
        let across = b.op(.Add, .I64, pair, b.integer(.I64, cast(s64, offset)))
        b.emit({op: .MemCopy, dst: NoValue, a: part, b: across, imm: 16, detail: 1})
        b.emit({op: .Vector, type: .I8, dst: NoValue, a: part, b: part, imm: part, detail: vectorDetail(.Add, false)})
        b.ret(b.op(.Xor, .I64, b.op(.Load, .I64, part), b.op(.Load, .I64, part, imm: 8)))

        let result = optimizedCopy(ref module)
        var before: Interpreter
        var after:  Interpreter
        Swag.require(before.load(ref module).isValid() and after.load(ref result).isValid())
        let one = before.call(0, [0x1234_5678_9ABC, 77])
        let two = after.call(0, [0x1234_5678_9ABC, 77])
        Swag.require(one.isFinished() and two.isFinished() and one.value == two.value)
        Swag.require(compileVariant(ref result, 0).call(0, 0x1234_5678_9ABC, 77, 0, 0) == one.value)
        Swag.require(countOps(ref result.functions[0], .Store) == 0 and countOps(ref result.functions[0], .Load) == 0)
    }
}

// An operation that the processor may not have stays behind the test of it, when any other one leaves the loop.
#test
{
    for op in [IrVector.RotateRight, .Splat]
    {
        var module: IrModule
        var b       = IrWriter.start(ref module, "f", .I64, [.I64, .I64, .I64])
        let total   = b.value(.I64)
        let counter = b.value(.I64)
        let loop    = b.addBlock()
        let has     = b.addBlock()
        let next    = b.addBlock()
        let end     = b.addBlock()
        let from    = b.op(.SlotAddress, .I64, b.slot(16, 16))
        let into    = b.op(.SlotAddress, .I64, b.slot(16, 16))
        b.store(.I64, from, 0)
        b.store(.I64, from, 2, 8)
        b.copy(total, b.integer(.I64, 0))
        b.copy(counter, b.integer(.I64, 0))
        b.jump(loop)
        b.begin(loop)
        b.branch(b.op(.Eq, .I64, b.op(.And, .I64, b.op(.Mul, .I64, 1, counter), b.integer(.I64, 6)), b.integer(.I64, 2)), has, next)
        b.begin(has)
        b.emit({op: .Vector, type: .I32, dst: NoValue, a: into, b: from, imm: from, detail: vectorDetail(op, false, op == .Splat ? 0 : 7)})

        // A division keeps the branch.
        b.copy(total, b.op(.Add, .I64, b.op(.DivU, .I64, total, b.op(.Or, .I64, counter, b.integer(.I64, 1))), b.op(.Load, .I64, into)))
        b.jump(next)
        b.begin(next)
        b.copy(counter, b.op(.Add, .I64, counter, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, counter, b.integer(.I64, 50)), loop, end)
        b.begin(end)
        b.ret(total)

        let result = optimizedCopy(ref module)
        let f      = ref result.functions[0]
        var graph: FlowGraph
        graph.build(f)
        graph.findLoops()
        var found = false
        for block in graph.order
        {
            let range = f.blocks[block]
            for at in range.first until range.first + range.count
            {
                let inst = ref f.code[at]
                if inst.op == .Packed and vectorOpOf(inst.detail) == op
                {
                    found = true
                    Swag.require((graph.loopOf[block] != NoValue) == (op == .RotateRight))
                }
            }
        }

        Swag.require(found)
    }
}

// A constant whose place is on the stack fills all of it.
#test
{
    for bits in [0_u64, 0x0102_0304_0506_0708]
    {
        for type in [IrType.V128, .V256]
        {
            var module: IrModule
            var leaf = IrWriter.start(ref module, "leaf", .I64, [.I64])
            leaf.ret(leaf.op(.Add, .I64, 0, 0))

            var b       = IrWriter.start(ref module, "f", .I64, [.I64])
            let vector  = b.value(type)
            let counter = b.value(.I64)
            let loop    = b.addBlock()
            let end     = b.addBlock()
            b.emit({op: .Const, type: type, dst: vector, imm: bits})
            b.copy(counter, b.integer(.I64, 0))
            b.jump(loop)
            b.begin(loop)

            // The value changes, and no register keeps it during the call.
            let detail = packedDetail(.Add, .I64, type == .V256)
            discard b.call(.Call, .I64, 0, [counter])
            b.emit({op: .Packed, type: type, dst: vector, a: vector, b: vector, imm: vector, detail: detail})
            b.copy(counter, b.op(.Add, .I64, counter, b.integer(.I64, 1)))
            b.branch(b.op(.LtU, .I64, counter, 0), loop, end)
            b.begin(end)
            var total = b.integer(.I64, 0)
            for i in sizeOf(type) / 8
            {
                let lane = b.value(.I64)
                b.emit({op: .Packed, type: .I64, dst: lane, a: vector, b: vector, imm: vector, detail: packedDetail(.Extract, .I64, type == .V256, cast(u8, i))})
                total = b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 3)), lane)
            }

            b.ret(total)
            Swag.require(verifyModule(ref module).isValid())
            let expected = bits * 8 * (type == .V256 ? 40_u64 : 4)
            for v in VariantCount
            {
                Swag.require(compileVariant(ref module, v).call(1, 3, 0, 0, 0) == expected)
            }
        }
    }
}

// A zero sign mask broadcast to all the lanes leaves every byte unchanged.
#test
{
    for wide in [false, true]
    {
        let type = wide ? IrType.V256 : .V128
        for mask in [0_u64, 0xFFFF_FFFF]
        {
            var module: IrModule
            var b    = IrWriter.start(ref module, "flip", .I64, [.I64])
            let slot = b.op(.SlotAddress, .I64, b.slot(32, 16))
            for i in 4
            {
                b.store(.I64, slot, 0, i * 8)
            }

            let data    = b.op(.Load, type, slot)
            let bits    = b.value(type)
            let flipped = b.value(type)
            let scalar  = b.integer(.I32, mask)
            b.emit({op: .Packed, type: type, dst: bits, a: scalar, b: scalar, imm: scalar, detail: packedDetail(.Splat, .I32, wide)})
            b.emit({op: .Packed, type: type, dst: flipped, a: data, b: bits, imm: data, detail: packedDetail(.Xor, .I32, wide)})
            b.store(type, slot, flipped)
            b.ret(b.op(.Load, .I64, slot, imm: wide ? 24 : 8))
            Swag.require(verifyModule(ref module).isValid())
            let after = optimizedCopy(ref module)
            for inst in after.functions[0].code where inst.op == .Packed
            {
                Swag.require(mask or vectorOpOf(inst.detail) != .Xor)
            }

            for v in VariantCount
            {
                let run = compileVariant(ref after, v)
                for x in [0_u64, 0xFF00_80F0_0102_0304, Swag.U64.Max]
                {
                    Swag.require(run.call(0, x, 0, 0, 0) == (mask ? ~x : x))
                }
            }
        }
    }
}

// A vector made from a float reads its register, without the integer of the same bits in between.
#test
{
    for type in [IrType.F32, .F64]
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "f", type == .F32 ? .I32 : .I64, [type, type])
        let word   = type == .F32 ? IrType.I32 : .I64
        let result = b.op(.SlotAddress, .I64, b.slot(32, 16))
        let sum    = b.op(.AddF, type, 0, 1)
        let splat  = b.value(.V256)
        b.emit({op: .Packed, type: .V256, dst: splat, a: b.op(.BitCast, word, sum), detail: packedDetail(.Splat, word, true)})
        b.store(.V256, result, splat)
        b.ret(b.op(.Load, word, result, imm: 16))

        let source = module
        optimizeModule(ref module, .Full)
        Swag.require(countOps(ref module.functions[0], .BitCast) == 0)
        for v in VariantCount
        {
            let fast = compileVariant(ref module, v)
            let slow = compileVariant(ref source, v)
            for x in [0.0, -1.5, 1e30, -Swag.F64.Inf]
            {
                let bits   = type == .F32 ? cast(u64, cast #bit (u32, cast(f32, x))) : cast #bit (u64, x)
                let wanted = type == .F32 ? cast(u64, cast #bit (u32, cast(f32, x) + cast(f32, x))) : cast #bit (u64, x + x)
                Swag.require(fast.callFloat(0, bits, bits, 0, 0) == wanted and slow.callFloat(0, bits, bits, 0, 0) == wanted)
            }
        }
    }
}

// Builds a loop that widens the lanes of a vector to twice their size, in the two halves of another one. With
// `isRead`, a turn reads what the turn before left there.
func buildWidening(type: IrType, hasZeros, isRead: bool)->IrModule
{
    var module: IrModule
    module.data.resize(16)
    var b     = IrWriter.start(ref module, "f", .I64, [.I64, .I64, .I64, .I64])
    let table = b.op(.SlotAddress, .I64, b.slot(64, 16))
    let bytes = b.op(.SlotAddress, .I64, b.slot(16, 16))
    let zero  = b.op(.SlotAddress, .I64, b.slot(16, 16))
    let half  = b.op(.SlotAddress, .I64, b.slot(16, 16))
    let whole = b.op(.SlotAddress, .I64, b.slot(32, 16))
    let total = b.op(.SlotAddress, .I64, b.slot(32, 16))
    let turn  = b.value(.I64)
    let hash  = b.value(.I64)
    b.emit({op: .MemZero, dst: NoValue, a: whole, imm: 32})
    b.emit({op: .MemZero, dst: NoValue, a: total, imm: 32})
    b.copy(turn, b.integer(.I64, 0))
    b.copy(hash, b.integer(.I64, 0))
    let loop = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let from = b.op(.Add, .I64, table, b.op(.And, .I64, turn, b.integer(.I64, 31)))
    b.store(.I64, from, b.op(.Mul, .I64, 0, b.op(.Add, .I64, turn, b.integer(.I64, 3))))
    b.store(.I64, from, b.op(.Xor, .I64, 1, turn), 8)
    b.emit({op: .MemCopy, dst: NoValue, a: bytes, b: from, imm: 16, detail: 1})
    b.emit({op: .MemZero, dst: NoValue, a: zero, imm: 16})
    if not hasZeros
    {
        b.store(.I64, zero, b.integer(.I64, 5))
    }

    for isHigh in [false, true]
    {
        let op = isHigh ? IrVector.UnpackHigh : .UnpackLow
        b.emit({op: .Vector, type: type, dst: NoValue, a: half, b: bytes, imm: zero, detail: vectorDetail(op, false)})
        if isHigh and isRead
        {
            // What the variable holds in the other half still matters here.
            b.copy(hash, b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, whole, imm: 24)))
        }

        let place = b.op(.Add, .I64, whole, b.integer(.I64, isHigh ? 16 : 0))
        b.emit({op: .MemCopy, dst: NoValue, a: place, b: half, imm: 16, detail: 1})
    }

    b.emit({op: .Vector, type: .I16, dst: NoValue, a: total, b: total, imm: whole, detail: vectorDetail(.Add, true)})
    b.copy(turn, b.op(.Add, .I64, turn, b.integer(.I64, 1)))
    let done = b.addBlock()
    b.branch(b.op(.Ne, .I64, turn, b.integer(.I64, 100)), loop, done)
    b.begin(done)
    for i in 4_u64
    {
        b.copy(hash, b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, total, imm: i * 8)))
    }

    b.ret(hash)
    return module
}

// Widening the two halves of a vector is one operation, and writing both waits for nothing that the variable held.
#test
{
    const Opcodes: [3] u8 = [0x30, 0x33, 0x35]
    for type, i in [IrType.I8, .I16, .I32]
    {
        for flags in 4_u32
        {
            let hasZeros = flags & 1 != 0
            let isRead   = flags & 2 != 0
            let module   = buildWidening(type, hasZeros, isRead)
            let result   = optimizedCopy(ref module)
            Swag.require(checkVectors(ref module, ref result, 0, 0x8123_4567_89AB_CDEF))

            let program  = expect JitProgram.compile(ref result)
            let code     = Swag.makeSlice(cast(*const u8, program.address(0)), program.machineCodeSize())
            var isWhole  = false
            var isJoined = false
            for at in code.count - 6
            {
                // `vpmovzx` to 32 bytes, and `vinserti128` of the low half.
                isWhole  = isWhole or code[at] == 0xC4 and (code[at + 1] & 0x1F) == 2 and code[at + 2] == 0x7D and code[at + 3] == Opcodes[i]
                isJoined = isJoined or code[at] == 0xC4 and (code[at + 1] & 0x1F) == 3 and code[at + 3] == 0x38 and code[at + 5] == 0
            }

            Swag.require(isWhole == (hasZeros and not isRead))
            Swag.require(isJoined == isRead)
        }
    }
}
