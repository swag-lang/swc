#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes functions that test the overflow of sums, differences and products the way that the semantic pass does.
struct OverflowWriter
{
    dice:   IrDice
    b:      IrWriter
    values: [6] u32     // Variables of 64 bits
    lost:   u32         // Variable that counts the operations that lose a part of their result
    tests:  u32
}

impl OverflowWriter
{
    mtd write()
    {
        let b = ref .b
        .lost = b.value(.I64)
        b.copy(.lost, b.integer(.I64, 0))
        for i in .values.count
        {
            .values[i] = b.value(.I64)
            b.copy(.values[i], i < 4 ? cast(u32, i) : b.integer(.I64, .dice.pick([1_s64, -1, 100, Swag.S64.Min])))
        }

        for _ in 2 + .dice.below(10)
        {
            .test()
        }

        var hash = .lost
        for value in .values
        {
            hash = b.op(.Xor, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), value)
        }

        b.ret(hash)
    }

    // Returns a variable as a value of `type`, sometimes a small one.
    mtd operand(type: IrType)->u32
    {
        let b     = ref .b
        let value = .dice.pick(.values)
        let kind  = .dice.below(4)
        let whole = kind == 0 ? b.op(.And, .I64, value, b.integer(.I64, 255)) : kind == 1 ? b.op(.ShrS, .I64, value, b.integer(.I64, 32)) : value
        return type == .I64 ? whole : b.op(.Truncate, type, whole)
    }

    mtd test()
    {
        let b     = ref .b
        let type  = .dice.pick([IrType.I32, .I64])
        let op    = .dice.pick([IrOp.Add, .Sub, .Mul])
        let isS   = .dice.chance(70)
        let ext   = isS ? IrOp.ExtendS : .ExtendU
        let isK   = .dice.chance(30)
        let k     = .dice.pick([1_s64, -1, 3, 8, 10, -7, 0x7FFF_FFFF])
        let left  = .operand(type)
        let right = isK ? b.integer(type, k) : .dice.chance(10) ? left : .operand(type)
        let zero  = b.integer(type, 0)
        var result, failed: u32
        if op == .Mul and type == .I32
        {
            let whole = b.op(.Mul, .I64, b.op(ext, .I64, left), b.op(ext, .I64, right))
            result = b.op(.Truncate, .I32, whole)
            failed = b.op(.Ne, .I64, b.op(ext, .I64, result), whole)
        }
        else if op == .Mul
        {
            let high = b.op(.MulHigh, .I64, left, right)
            let last = b.integer(.I64, 63)
            result = b.op(.Mul, .I64, left, right)
            if isS
            {
                let first  = b.op(.And, .I64, b.op(.ShrS, .I64, left, last), right)
                let second = b.op(.And, .I64, b.op(.ShrS, .I64, right, last), left)
                failed = b.op(.Ne, .I64, b.op(.Sub, .I64, b.op(.Sub, .I64, high, first), second), b.op(.ShrS, .I64, result, last))
            }
            else
            {
                failed = b.op(.Ne, .I64, high, zero)
            }
        }
        else
        {
            let isSum = op == .Add
            result = b.op(op, type, left, right)
            if not isS
            {
                failed = isSum ? b.op(.LtU, type, result, left) : b.op(.LtU, type, left, right)
            }
            else if isK
            {
                failed = (k < 0) != isSum ? b.op(.LtS, type, result, left) : b.op(.LtS, type, left, result)
            }
            else
            {
                let first  = b.op(.Xor, type, left, isSum ? result : right)
                let second = b.op(.Xor, type, isSum ? right : left, result)
                failed = b.op(.LtS, type, b.op(.And, type, first, second), zero)
            }
        }

        // Something that changes the flags can come between the operation and the jump, or change a variable.
        let target = .dice.pick(.values)
        if .dice.chance(25)
        {
            b.copy(target, b.op(.Add, .I64, target, b.integer(.I64, 5)))
        }

        let over = b.addBlock()
        let next = b.addBlock()
        b.branch(failed, over, next)
        b.begin(over)
        b.copy(.lost, b.op(.Add, .I64, b.op(.Mul, .I64, .lost, b.integer(.I64, 7)), b.integer(.I64, 1)))
        b.jump(next)
        b.begin(next)
        if .dice.chance(80)
        {
            b.copy(target, type == .I64 ? result : b.op(ext, .I64, result))
        }

        .tests += 1
    }
}

func countChecked(module: *const IrModule)->u32
{
    let body = bodyOf(module)
    var count: u32
    for ref inst in body.insts where inst.form == .Checked
    {
        count += 1
    }

    return count
}

// The carry of a word addition tells whether the unsigned result wrapped.
#test
{
    for increment in [1_u64, 127, 128, 32768, 65535]
    {
        for unrelated in [false, true]
        {
            var module: IrModule
            var b        = IrWriter.start(ref module, "narrowSum", .I64, [.I64, .I64])
            let overflow = b.addBlock()
            let done     = b.addBlock()
            let left     = b.op(.Truncate, .I16, 0)
            let other    = unrelated ? b.op(.Truncate, .I16, 1) : left
            let sum      = b.op(.Add, .I16, left, b.integer(.I16, cast(s64, increment)))
            b.branch(b.op(.LtU, .I16, sum, other), overflow, done)
            b.begin(overflow)
            b.ret(b.integer(.I64, 65536))
            b.begin(done)
            b.ret(b.op(.ExtendU, .I64, sum))
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(countChecked(ref module) == (unrelated ? 0 : 1))
            for variant in VariantCount
            {
                let compiled = compileVariant(ref module, variant)
                for value in [0_u64, 1, 127, 128, 32767, 32768, 65534, 65535]
                {
                    let result = (value + increment) & 0xFFFF
                    let limit  = unrelated ? 12345_u64 : value
                    let wanted = result < limit ? 65536_u64 : result
                    Swag.require(compiled.call(0, value, limit, 0, 0) == wanted)
                    Swag.require(compiled.call(0, value | 0xABCD_0000, limit | 0x1234_0000, 0, 0) == wanted)
                }
            }
        }
    }
}

// A variable word sum can compare either operand, including the same operand twice.
#test
{
    for mode in 4
    {
        var module: IrModule
        var b        = IrWriter.start(ref module, "variableNarrowSum", .I64, [.I64, .I64, .I64])
        let overflow = b.addBlock()
        let done     = b.addBlock()
        let left     = b.op(.Truncate, .I16, 0)
        let right    = mode == 2 ? left : b.op(.Truncate, .I16, 1)
        let other    = mode == 1 ? right : mode == 3 ? b.op(.Truncate, .I16, 2) : left
        let sum      = b.op(.Add, .I16, left, right)
        b.branch(b.op(.LtU, .I16, sum, other), overflow, done)
        b.begin(overflow)
        b.ret(b.integer(.I64, 65536))
        b.begin(done)
        b.ret(b.op(.ExtendU, .I64, sum))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == (mode == 3 ? 0 : 1))
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            for a in [0_u64, 1, 32767, 32768, 65534, 65535]
            {
                for value in [0_u64, 1, 32767, 32768, 65534, 65535]
                {
                    let addend = mode == 2 ? a : value
                    let result = (a + addend) & 0xFFFF
                    let limit  = mode == 1 ? addend : mode == 3 ? 12345_u64 : a
                    let wanted = result < limit ? 65536_u64 : result
                    Swag.require(compiled.call(0, a | 0xABCD_0000, value | 0x1234_0000, 12345, 0) == wanted)
                }
            }
        }
    }
}

// Borrow from a word difference answers the unsigned comparison in the original order only.
#test
{
    for mode in 3
    {
        var module: IrModule
        var b        = IrWriter.start(ref module, "narrowDifference", .I64, [.I64, .I64, .I64])
        let overflow = b.addBlock()
        let done     = b.addBlock()
        let left     = b.op(.Truncate, .I16, 0)
        let right    = b.op(.Truncate, .I16, 1)
        let other    = mode == 2 ? b.op(.Truncate, .I16, 2) : right
        let result   = b.op(.Sub, .I16, left, right)
        let isLess   = mode == 1 ? b.op(.LtU, .I16, right, left) : b.op(.LtU, .I16, left, other)
        b.branch(isLess, overflow, done)
        b.begin(overflow)
        b.ret(b.integer(.I64, 65536))
        b.begin(done)
        b.ret(b.op(.ExtendU, .I64, result))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == (mode == 0 ? 1 : 0))
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            for leftValue in [0_u64, 1, 32767, 32768, 65534, 65535]
            {
                for rightValue in [0_u64, 1, 32767, 32768, 65534, 65535]
                {
                    let difference = (leftValue + 65536 - rightValue) & 0xFFFF
                    let shouldTrap = mode == 1 ? rightValue < leftValue : leftValue < (mode == 2 ? 12345_u64 : rightValue)
                    let wanted     = shouldTrap ? 65536_u64 : difference
                    Swag.require(compiled.call(0, leftValue | 0xABCD_0000, rightValue | 0x1234_0000, 12345, 0) == wanted)
                }
            }
        }
    }
}

// A difference can read its second word from memory only while that load is unchanged.
#test
{
    for overwrites in [false, true]
    {
        var module: IrModule
        var b        = IrWriter.start(ref module, "loadedNarrowDifference", .I64, [.I64, .I64, .I64])
        let overflow = b.addBlock()
        let done     = b.addBlock()
        let loaded   = b.op(.Load, .I16, 0)
        if overwrites
        {
            b.store(.I16, 0, b.integer(.I16, 99))
        }

        let x      = b.op(.Truncate, .I16, 1)
        let mask   = b.op(.Truncate, .I16, 2)
        let left   = b.op(.And, .I16, b.op(.Mul, .I16, x, x), mask)
        let result = b.op(.Sub, .I16, left, loaded)
        b.branch(b.op(.LtU, .I16, left, loaded), overflow, done)
        b.begin(overflow)
        b.ret(b.integer(.I64, 65536))
        b.begin(done)
        b.ret(b.op(.ExtendU, .I64, result))
        Swag.require(verifyModule(ref module).isValid())
        let body = bodyOf(ref module)
        var found, memory: bool
        for ref inst in body.insts where inst.op == .Sub and inst.form == .Checked
        {
            found  = true
            memory = inst.flags & .MemB != .Zero
        }

        Swag.require(found and memory == (not overwrites))
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            var sample   = 2_u16
            let address  = cast(u64, ref sample)
            Swag.require(compiled.call(0, address, 2, 0xFFFF, 0) == 2)
            Swag.require(sample == (overwrites ? 99 : 2))
            sample = 5
            Swag.require(compiled.call(0, address, 2, 0xFFFF, 0) == 65536)
            Swag.require(sample == (overwrites ? 99 : 5))
        }
    }
}

// Replacing the compared operand after the sum makes carry an invalid answer.
#test
{
    var module: IrModule
    var b        = IrWriter.start(ref module, "changedNarrowOperand", .I64, [.I64, .I64, .I64])
    let overflow = b.addBlock()
    let done     = b.addBlock()
    let left     = b.value(.I16)
    b.copy(left, b.op(.Truncate, .I16, 0))
    let right = b.op(.Truncate, .I16, 1)
    let sum   = b.op(.Add, .I16, left, right)
    b.copy(left, b.op(.Truncate, .I16, 2))
    b.branch(b.op(.LtU, .I16, sum, left), overflow, done)
    b.begin(overflow)
    b.ret(b.integer(.I64, 65536))
    b.begin(done)
    b.ret(b.op(.ExtendU, .I64, sum))
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(countChecked(ref module) == 0)
    for variant in VariantCount
    {
        let compiled = compileVariant(ref module, variant)
        Swag.require(compiled.call(0, 65535, 1, 0, 0) == 0)
        Swag.require(compiled.call(0, 1, 1, 3, 0) == 65536)
    }
}

// A delayed word load can feed the addition unless a store changes that load.
#test
{
    for overwrites in [false, true]
    {
        var module: IrModule
        var b        = IrWriter.start(ref module, "loadedNarrowSum", .I64, [.I64, .I64, .I64])
        let overflow = b.addBlock()
        let done     = b.addBlock()
        let loaded   = b.op(.Load, .I16, 0)
        if overwrites
        {
            b.store(.I16, 0, b.integer(.I16, 99))
        }

        let x      = b.op(.Truncate, .I16, 1)
        let mask   = b.op(.Truncate, .I16, 2)
        let amount = b.op(.And, .I16, b.op(.Mul, .I16, x, x), mask)
        let sum    = b.op(.Add, .I16, loaded, amount)
        b.branch(b.op(.LtU, .I16, sum, loaded), overflow, done)
        b.begin(overflow)
        b.ret(b.integer(.I64, 65536))
        b.begin(done)
        b.ret(b.op(.ExtendU, .I64, sum))
        Swag.require(verifyModule(ref module).isValid())
        let body = bodyOf(ref module)
        var found, memory: bool
        for ref inst in body.insts where inst.op == .Add and inst.form == .Checked
        {
            found  = true
            memory = inst.flags & .MemB != .Zero
        }

        Swag.require(found and memory == (not overwrites))
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            var sample   = 65534_u16
            let address  = cast(u64, ref sample)
            Swag.require(compiled.call(0, address, 1, 0xFFFF, 0) == 65535)
            Swag.require(sample == (overwrites ? 99 : 65534))
            sample = 65534
            Swag.require(compiled.call(0, address, 2, 0xFFFF, 0) == 65536)
            Swag.require(sample == (overwrites ? 99 : 65534))
        }
    }
}

// The fused operation reports overflow before the protected store.
#test
{
    const Position = 313_u32
    var module: IrModule
    var b    = IrWriter.start(ref module, "narrowTrap", .I64, [.I64, .I64])
    let stop = b.addBlock()
    let done = b.addBlock()
    let left = b.op(.Truncate, .I16, 1)
    let sum  = b.op(.Add, .I16, left, b.integer(.I16, 1))
    b.branch(b.op(.LtU, .I16, sum, left), stop, done)
    b.begin(stop)
    b.emit({op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Overflow), position: Position})
    b.begin(done)
    b.store(.I16, 0, sum)
    b.ret(b.op(.ExtendU, .I64, sum))
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(countChecked(ref module) == 1)
    for variant in VariantCount
    {
        let compiled = compileVariant(ref module, variant)
        var stored   = 17_u16
        let address  = cast(u64, ref stored)
        Swag.require(compiled.call(0, address, 65534, 0, 0) == 65535)
        Swag.require(compiled.program.trap().reason == .None and stored == 65535)
        stored = 17
        discard compiled.call(0, address, 65535, 0, 0)
        let trapped = compiled.program.trap()
        Swag.require(trapped.reason == .Trap and trapped.code == .Overflow and trapped.position == Position)
        Swag.require(stored == 17)
    }
}

// A checked byte or word negation must trap on its own signed minimum.
#test
{
    for type in [IrType.I8, .I16]
    {
        let least = type == .I8 ? -128_s64 : -32768_s64
        let most  = type == .I8 ? 127_s64 : 32767_s64
        var module: IrModule
        var b     = IrWriter.start(ref module, "narrowNegation", .I64, [.I64])
        let stop  = b.addBlock()
        let done  = b.addBlock()
        let value = b.op(.Truncate, type, 0)
        b.branch(b.op(.Eq, type, value, b.integer(type, least)), stop, done)
        b.begin(stop)
        b.trap(.Overflow)
        b.begin(done)
        b.ret(b.op(.ExtendS, .I64, b.op(.Neg, type, value)))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == 1)
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            discard compiled.call(0, cast #bit(u64, least), 0, 0, 0)
            Swag.require(compiled.program.trap().code == .Overflow)
            for input in [least + 1, -1_s64, 0, 1, most]
            {
                let got = compiled.call(0, cast #bit(u64, input), 0, 0, 0)
                Swag.require(compiled.program.trap().reason == .None and got == cast #bit(u64, -input))
            }
        }
    }
}

// A comparison with a different value cannot use the negation's overflow flag.
#test
{
    for type in [IrType.I8, .I16]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "otherNarrowNegation", .I64, [.I64])
        let stop  = b.addBlock()
        let done  = b.addBlock()
        let value = b.op(.Truncate, type, 0)
        b.branch(b.op(.Eq, type, value, b.integer(type, 7)), stop, done)
        b.begin(stop)
        b.trap(.Overflow)
        b.begin(done)
        b.ret(b.op(.ExtendS, .I64, b.op(.Neg, type, value)))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == 0)
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            discard compiled.call(0, 7, 0, 0, 0)
            Swag.require(compiled.program.trap().code == .Overflow)
            Swag.require(compiled.call(0, 3, 0, 0, 0) == cast #bit(u64, -3_s64))
            Swag.require(compiled.program.trap().reason == .None)
        }
    }
}

// A signed narrow sum needs the overflow flag, not the unsigned carry.
#test
{
    var module: IrModule
    var b    = IrWriter.start(ref module, "signedNarrowSum", .I64, [.I64])
    let less = b.addBlock()
    let more = b.addBlock()
    let left = b.op(.Truncate, .I16, 0)
    let sum  = b.op(.Add, .I16, left, b.integer(.I16, 1))
    b.branch(b.op(.LtS, .I16, sum, left), less, more)
    b.begin(less)
    b.ret(b.integer(.I64, 1))
    b.begin(more)
    b.ret(b.integer(.I64, 0))
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(countChecked(ref module) == 1)
    for index in VariantCount
    {
        let compiled = compileVariant(ref module, index)
        Swag.require(compiled.call(0, 32767, 0, 0, 0) == 1)
        Swag.require(compiled.call(0, 65535, 0, 0, 0) == 0)
    }
}

// Most tests read the flags of the operation, and none changes what the function computes.
#test
{
    let seeds = seedCount(400)
    var tests, checked: u32
    for seed in seeds
    {
        var module: IrModule
        var writer = OverflowWriter{dice: IrDice{seed}, b: IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64]), lost: 0, tests: 0}
        writer.write()
        let source = module
        requireValid(ref module)
        requireRight(ref module, seed)
        tests   += writer.tests
        checked += countChecked(ref module)
        requireOptimized(ref module, ref source, seed)
    }

    Swag.require(checked > tests / 2, Format.toString("% of %", checked, tests).toString())
}

#[Swag.CallingConvention(.C)]
alias CheckedProduct = func(*const s32, *const s32)->s64

// A folded load can give the signed product its low word. Another use still needs the full sign extension.
#test
{
    for shared in [false, true]
    {
        var module: IrModule
        var b        = IrWriter.start(ref module, "multiply", .I64, [.I64, .I64])
        let overflow = b.addBlock()
        let done     = b.addBlock()
        let x        = b.op(.ExtendS, .I64, b.op(.Load, .I32, 0))
        let y        = b.op(.ExtendS, .I64, b.op(.Load, .I32, 1))
        let wide     = b.op(.Mul, .I64, x, y)
        let low      = b.op(.Truncate, .I32, wide)
        let back     = b.op(.ExtendS, .I64, low)
        b.branch(b.op(.Ne, .I64, wide, back), overflow, done)
        b.begin(overflow)
        b.ret(shared ? x : b.integer(.I64, Swag.S64.Max))
        b.begin(done)
        b.ret(b.op(.ExtendS, .I64, low))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == (shared ? 0 : 1))
        let program = expect JitProgram.compile(ref module)
        var run: CheckedProduct
        #[Swag.Trusted("The JIT program holds a function emitted with the CheckedProduct signature")]
        {
            run = cast(CheckedProduct, program.address(0))
        }
        for xValue in [Swag.S32.Min, -46341, -1, 0, 1, 46340, Swag.S32.Max]
        {
            for yValue in [Swag.S32.Min, -46341, -1, 0, 1, 46340, Swag.S32.Max]
            {
                let value = cast(s64, xValue) * yValue
                let fits  = value >= Swag.S32.Min and value <= Swag.S32.Max
                Swag.require(run(ref xValue, ref yValue) == (fits ? value : shared ? cast(s64, xValue) : Swag.S64.Max))
            }
        }
    }
}

#[Swag.CallingConvention(.C)]
alias SampleProduct = func(s64, s64)->s64

// A square subtracts the same sign correction twice. A third use after
// the branch keeps the correction live and its operations change the flags.
#test
{
    for shared in [false, true]
    {
        var module: IrModule
        var b         = IrWriter.start(ref module, "square", .I64, [.I64, .I64])
        let overflow  = b.addBlock()
        let done      = b.addBlock()
        let last      = b.integer(.I64, 63)
        let high      = b.op(.MulHigh, .I64, 0, 0)
        let low       = b.op(.Mul, .I64, 0, 0)
        let taken     = b.op(.And, .I64, b.op(.ShrS, .I64, 0, last), 0)
        let corrected = b.op(.Sub, .I64, b.op(.Sub, .I64, high, taken), taken)
        b.branch(b.op(.Ne, .I64, corrected, b.op(.ShrS, .I64, low, last)), overflow, done)
        b.begin(overflow)
        b.ret(shared ? taken : b.integer(.I64, -1))
        b.begin(done)
        b.ret(low)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == (shared ? 0 : 1))
        let program = expect JitProgram.compile(ref module)
        var run: SampleProduct
        #[Swag.Trusted("The JIT program holds a function emitted with the SampleProduct signature")]
        {
            run = cast(SampleProduct, program.address(0))
        }
        const Last = 3037000499_s64
        for x in [Swag.S64.Min, -Last - 1, -Last, -1, 0, 1, Last, Last + 1, Swag.S64.Max]
        {
            let failure = shared ? (x < 0 ? x : 0) : -1
            Swag.require(run(x, 0) == (x >= -Last and x <= Last ? x * x : failure))
        }
    }
}

// The bias must leave room for every possible sample, including the largest one.
#test
{
    for type in [IrType.I8, IrType.I16]
    {
        let mask  = cast(s64, maskOf(type))
        let first = cast(s64, Swag.S32.Min)
        let last  = cast(s64, Swag.S32.Max) - mask
        for bias in [first - 1, first, -128_s64, last, last + 1]
        {
            var module: IrModule
            var b        = IrWriter.start(ref module, "sample", .I64, [.I64, .I64])
            let overflow = b.addBlock()
            let done     = b.addBlock()
            let sample   = b.op(.ExtendU, .I64, b.op(.Truncate, type, 0))
            let x        = b.op(.Add, .I64, sample, b.integer(.I64, bias))
            let y        = b.op(.ExtendS, .I64, b.op(.Truncate, .I32, 1))
            let wide     = b.op(.Mul, .I64, x, y)
            let low      = b.op(.Truncate, .I32, wide)
            let back     = b.op(.ExtendS, .I64, low)
            b.branch(b.op(.Ne, .I64, wide, back), overflow, done)
            b.begin(overflow)
            b.ret(b.integer(.I64, Swag.S64.Max))
            b.begin(done)
            b.ret(b.op(.ExtendS, .I64, low))
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(countChecked(ref module) == (bias >= first and bias <= last ? 1 : 0))
            let program = expect JitProgram.compile(ref module)
            var run: SampleProduct
            #[Swag.Trusted("The JIT program holds a function emitted with the SampleProduct signature")]
            {
                run = cast(SampleProduct, program.address(0))
            }
            for value in [0_s64, 1, mask - 1, mask]
            {
                for gain in [Swag.S32.Min, -1, 0, 1, Swag.S32.Max]
                {
                    let result = (value + bias) * gain
                    let fits   = result >= Swag.S32.Min and result <= Swag.S32.Max
                    Swag.require(run(value, gain) == (fits ? result : Swag.S64.Max))
                }
            }
        }
    }
}

// A result shared by two paths has a local definition before both signs are read.
// Writing it between the reads invalidates that proof.
#test
{
    for op in [IrOp.Add, .Sub]
    {
        for changed in [false, true]
        {
            var b: IrBuilder
            discard b.begin("signs", .I64, [.I64, .I64, .I64, .I64])
            let result = b.value(.I64)
            let other  = b.newBlock()
            let sum    = b.newBlock()
            let lost   = b.newBlock()
            let done   = b.newBlock()
            b.branch(b.compare(.Eq, .I64, 2, 3), other, sum)
            b.enter(other)
            b.copy(result, 2)
            b.jump(done)
            b.enter(sum)
            b.raw(op, .I64, result, 0, 1, 0)
            let left = b.binary(.Xor, .I64, 0, result)
            if changed
            {
                b.copy(result, 3)
            }

            let right = b.binary(.Xor, .I64, op == .Add ? 1 : 0, op == .Add ? result : 1)
            let signs = b.binary(.And, .I64, left, right)
            b.branch(b.compare(.LtS, .I64, signs, b.constant(.I64, 0)), lost, done)
            b.enter(lost)
            b.ret(.I64, 3)
            b.enter(done)
            b.ret(.I64, result)
            Swag.require(verifyModule(ref b.module).isValid())
            Swag.require(countChecked(ref b.module) == (changed ? 0 : 1))
            Swag.require(checkModule(ref b.module))
        }
    }
}

// Both incoming paths supply a factor. A rewrite after the high half,
// the low half or the first correction makes the sign test a different one.
#test
{
    for change in 4
    {
        var module: IrModule
        var b        = IrWriter.start(ref module, "factors", .I64, [.I64, .I64, .I64, .I64])
        let first    = b.addBlock()
        let other    = b.addBlock()
        let join     = b.addBlock()
        let overflow = b.addBlock()
        let done     = b.addBlock()
        let x        = b.value(.I64)
        b.branch(b.op(.Eq, .I64, 2, 3), first, other)
        b.begin(first)
        b.copy(x, 0)
        b.jump(join)
        b.begin(other)
        b.copy(x, 2)
        b.jump(join)
        b.begin(join)
        let last = b.integer(.I64, 63)
        let high = b.op(.MulHigh, .I64, 1, x)
        if change == 1
        {
            b.copy(x, 3)
        }

        let low = b.op(.Mul, .I64, x, 1)
        if change == 2
        {
            b.copy(x, 3)
        }

        let left = b.op(.And, .I64, b.op(.ShrS, .I64, x, last), 1)
        if change == 3
        {
            b.copy(x, 3)
        }

        let right     = b.op(.And, .I64, b.op(.ShrS, .I64, 1, last), x)
        let corrected = b.op(.Sub, .I64, b.op(.Sub, .I64, high, left), right)
        b.branch(b.op(.Ne, .I64, corrected, b.op(.ShrS, .I64, low, last)), overflow, done)
        b.begin(overflow)
        b.ret(3)
        b.begin(done)
        b.ret(low)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == (change == 0 ? 1 : 0))
        Swag.require(checkModule(ref module))
    }
}

// A signed division can detect overflow when it negates the minimum.
// It must report the original trap, even when operands live on the stack.
#test
{
    enum Guard
    {
        Direct
        WrongDivisor
        Changed
        DifferentTrap
        EarlierDivision
    }

    for kind in Guard
    {
        for type in [IrType.I32, .I64]
        {
            for op in [IrOp.DivS, .RemS]
            {
                var module: IrModule
                var b       = IrWriter.start(ref module, "divide", type, [type, type, type, type])
                let stop    = b.addBlock()
                let next    = b.addBlock()
                let mask    = maskOf(type)
                let minimum = (mask >> 1) + 1
                let first   = b.op(.Eq, type, 0, b.op(.Const, type, imm: minimum))
                let last    = b.op(.Eq, type, kind == .WrongDivisor ? 2 : 1, b.integer(type, -1))
                if kind == .Changed
                {
                    b.copy(1, 2)
                }

                b.branch(b.op(.And, .I8, last, first), stop, next)
                b.begin(stop)
                let reason = kind == .DifferentTrap ? IrTrap.Assert : IrTrap.Overflow
                b.trap(reason)
                b.function().code.backPtr().position = 171
                b.begin(next)
                if kind == .EarlierDivision
                {
                    discard b.op(.DivU, type, 0, 3)
                }

                b.ret(b.op(op, type, 0, 1))
                Swag.require(verifyModule(ref module).isValid())
                let body = bodyOf(ref module)
                var found = false
                for ref inst in body.insts where inst.form == .CheckedDiv
                {
                    found = true
                }

                Swag.require(found == (kind == .Direct))
                for i in VariantCount
                {
                    let variant = compileVariant(ref module, i)
                    discard variant.call(0, minimum, mask, mask, 0)
                    let trap = variant.program.trap()
                    Swag.require(trap.reason == .Trap and trap.code == reason and trap.position == 171)
                    let value = variant.call(0, minimum + 1, mask, mask, 1)
                    Swag.require(variant.program.trap().reason == .None and (value & mask) == (op == .DivS ? minimum - 1 : 0))
                    discard variant.call(0, minimum, 0, 0, 1)
                    Swag.require(variant.program.trap().code == .DivideByZero)
                }
            }
        }
    }
}

// The check of a signed division can still be present when the prover has marked its divisor as positive.
#test
{
    for type in [IrType.I32, .I64]
    {
        for op in [IrOp.DivS, .RemS]
        {
            var module: IrModule
            var b       = IrWriter.start(ref module, "positive", type, [type, type])
            let guard   = b.addBlock()
            let stop    = b.addBlock()
            let next    = b.addBlock()
            let mask    = maskOf(type)
            let minimum = (mask >> 1) + 1
            b.branch(b.op(.LtS, type, b.integer(type, 0), 1), guard, stop)
            b.begin(guard)
            let first = b.op(.Eq, type, 0, b.op(.Const, type, imm: minimum))
            let last  = b.op(.Eq, type, 1, b.integer(type, -1))
            b.branch(b.op(.And, .I8, first, last), stop, next)
            b.begin(stop)
            b.trap(.Overflow)
            b.begin(next)
            let value = b.op(op, type, 0, 1)
            b.function().code.backPtr().detail = PositiveDivisor
            b.ret(value)
            Swag.require(verifyModule(ref module).isValid())
            let body = bodyOf(ref module)
            var found = false
            for ref inst in body.insts where inst.op == op
            {
                found = true
                Swag.require(inst.form == .BoundedDiv)
            }

            Swag.require(found)
            let variant = compileVariant(ref module, 0)
            let result  = variant.call(0, minimum, 1, 0, 0)
            Swag.require(variant.program.trap().reason == .None and (result & mask) == (op == .DivS ? minimum : 0))
            discard variant.call(0, minimum, mask, 0, 0)
            Swag.require(variant.program.trap().code == .Overflow)
        }
    }
}

// Both terms survive the sum. Even when the result needs its own
// register, a branch on its sign can read the flag left by the add.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "sign", .I32, [.I32, .I32])
    let below = b.addBlock()
    let above = b.addBlock()
    let zero  = b.integer(.I32, 0)
    let sum   = b.op(.Add, .I32, 0, 1)
    b.branch(b.op(.LtS, .I32, sum, zero), below, above)
    b.begin(below)
    b.ret(b.op(.Xor, .I32, 0, 1))
    b.begin(above)
    b.ret(sum)
    Swag.require(verifyModule(ref module).isValid())
    let program = expect JitProgram.compile(ref module)
    var run: func(u32, u32)->u32
    #[Swag.Trusted("The JIT program holds a function emitted with two u32 arguments and a u32 result")]
    {
        run = cast(func(u32, u32)->u32, program.address(0))
    }
    Swag.require(run(3, 5) == 8)
    Swag.require(run(0x7FFF_FFFF, 1) == 0x7FFF_FFFE)
    Swag.require(run(0x8000_0000, 0x8000_0000) == 0)

    let code    = machineCodeOf(ref program)
    var hasSign = false
    for i in code.count - 2 where code[i] == 0x03 and code[i + 1] >= 0xC0
    {
        hasSign = hasSign or code[i + 2] == 0x78 or code[i + 2] == 0x79
    }

    Swag.require(hasSign)
}

// A checked byte sum keeps its carry, including high registers and nonzero upper bits.
#test
{
    for mode in 3
    {
        var module: IrModule
        var b        = IrWriter.start(ref module, "byteSum", .I64, [.I64, .I64])
        let overflow = b.addBlock()
        let done     = b.addBlock()
        let left     = b.op(.Truncate, .I8, 0)
        let right    = mode == 0 ? b.integer(.I8, 255) : mode == 1 ? b.op(.Truncate, .I8, 1) : left
        let sum      = b.op(.Add, .I8, left, right)
        b.branch(b.op(.LtU, .I8, sum, left), overflow, done)
        b.begin(overflow)
        b.trap(.Overflow)
        b.begin(done)
        b.ret(b.op(.ExtendU, .I64, sum))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == 1)
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            for leftValue in [0_u64, 1, 127, 128, 254, 255]
            {
                for rightValue in [0_u64, 1, 127, 128, 254, 255]
                {
                    let addend = mode == 0 ? 255_u64 : mode == 1 ? rightValue : leftValue
                    let total  = leftValue + addend
                    let value  = compiled.call(0, leftValue | 0xABCD_0000, rightValue | 0x1234_0000, 0, 0)
                    if total > 255
                    {
                        Swag.require(compiled.program.trap().code == .Overflow)
                    }
                    else
                    {
                        Swag.require(compiled.program.trap().reason == .None and value == total)
                    }
                }
            }
        }
    }
}

// A byte subtraction retains the borrow, and a reversed comparison cannot use it.
#test
{
    for reversed in [false, true]
    {
        var module: IrModule
        var b        = IrWriter.start(ref module, "byteDifference", .I64, [.I64, .I64])
        let overflow = b.addBlock()
        let done     = b.addBlock()
        let left     = b.op(.Truncate, .I8, 0)
        let right    = b.op(.Truncate, .I8, 1)
        let result   = b.op(.Sub, .I8, left, right)
        let less     = reversed ? b.op(.LtU, .I8, right, left) : b.op(.LtU, .I8, left, right)
        b.branch(less, overflow, done)
        b.begin(overflow)
        b.trap(.Overflow)
        b.begin(done)
        b.ret(b.op(.ExtendU, .I64, result))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == (reversed ? 0 : 1))
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            for a in [0_u64, 1, 127, 128, 254, 255]
            {
                for c in [0_u64, 1, 127, 128, 254, 255]
                {
                    let value = compiled.call(0, a | 0xABCD_0000, c | 0x1234_0000, 0, 0)
                    if reversed ? c < a : a < c
                    {
                        Swag.require(compiled.program.trap().code == .Overflow)
                    }
                    else
                    {
                        Swag.require(compiled.program.trap().reason == .None and value == ((a + 256 - c) & 255))
                    }
                }
            }
        }
    }
}

// A byte overflow is reported before the store protected by its check.
#test
{
    const Position = 314_u32
    var module: IrModule
    var b    = IrWriter.start(ref module, "byteTrap", .I64, [.I64, .I64])
    let stop = b.addBlock()
    let done = b.addBlock()
    let left = b.op(.Truncate, .I8, 1)
    let sum  = b.op(.Add, .I8, left, b.integer(.I8, 1))
    b.branch(b.op(.LtU, .I8, sum, left), stop, done)
    b.begin(stop)
    b.emit({op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Overflow), position: Position})
    b.begin(done)
    b.store(.I8, 0, sum)
    b.ret(b.op(.ExtendU, .I64, sum))
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(countChecked(ref module) == 1)
    for variant in VariantCount
    {
        let compiled = compileVariant(ref module, variant)
        var stored   = 17_u8
        let address  = cast(u64, ref stored)
        Swag.require(compiled.call(0, address, 254, 0, 0) == 255)
        Swag.require(compiled.program.trap().reason == .None and stored == 255)
        stored = 17
        discard compiled.call(0, address, 255, 0, 0)
        let trapped = compiled.program.trap()
        Swag.require(trapped.reason == .Trap and trapped.code == .Overflow and trapped.position == Position)
        Swag.require(stored == 17)
    }
}

// A signed byte comparison uses overflow, not the carry of an unsigned sum.
#test
{
    var module: IrModule
    var b    = IrWriter.start(ref module, "signedByteSum", .I64, [.I64])
    let less = b.addBlock()
    let more = b.addBlock()
    let left = b.op(.Truncate, .I8, 0)
    let sum  = b.op(.Add, .I8, left, b.integer(.I8, 1))
    b.branch(b.op(.LtS, .I8, sum, left), less, more)
    b.begin(less)
    b.ret(b.integer(.I64, 1))
    b.begin(more)
    b.ret(b.integer(.I64, 0))
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(countChecked(ref module) == 1)
    for variant in VariantCount
    {
        let compiled = compileVariant(ref module, variant)
        Swag.require(compiled.call(0, 127, 0, 0, 0) == 1)
        Swag.require(compiled.call(0, 255, 0, 0, 0) == 0)
    }
}

// A difference can read its second byte from memory only while that load is unchanged.
#test
{
    for overwrites in [false, true]
    {
        var module: IrModule
        var b        = IrWriter.start(ref module, "loadedByteDifference", .I64, [.I64, .I64, .I64])
        let overflow = b.addBlock()
        let done     = b.addBlock()
        let loaded   = b.op(.Load, .I8, 0)
        if overwrites
        {
            b.store(.I8, 0, b.integer(.I8, 99))
        }

        let x      = b.op(.Truncate, .I8, 1)
        let mask   = b.op(.Truncate, .I8, 2)
        let left   = b.op(.And, .I8, b.op(.Mul, .I8, x, x), mask)
        let result = b.op(.Sub, .I8, left, loaded)
        b.branch(b.op(.LtU, .I8, left, loaded), overflow, done)
        b.begin(overflow)
        b.ret(b.integer(.I64, 256))
        b.begin(done)
        b.ret(b.op(.ExtendU, .I64, result))
        Swag.require(verifyModule(ref module).isValid())
        let body = bodyOf(ref module)
        var found, memory: bool
        for ref inst in body.insts where inst.op == .Sub and inst.form == .Checked
        {
            found  = true
            memory = inst.flags & .MemB != .Zero
        }

        Swag.require(found and memory == (not overwrites))
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            var sample   = 2_u8
            let address  = cast(u64, ref sample)
            Swag.require(compiled.call(0, address, 2, 0xFF, 0) == 2)
            Swag.require(sample == (overwrites ? 99 : 2))
            sample = 5
            Swag.require(compiled.call(0, address, 2, 0xFF, 0) == 256)
            Swag.require(sample == (overwrites ? 99 : 5))
        }
    }
}

// A delayed byte load can feed the addition unless a store changes that load.
#test
{
    for overwrites in [false, true]
    {
        var module: IrModule
        var b        = IrWriter.start(ref module, "loadedByteSum", .I64, [.I64, .I64, .I64])
        let overflow = b.addBlock()
        let done     = b.addBlock()
        let loaded   = b.op(.Load, .I8, 0)
        if overwrites
        {
            b.store(.I8, 0, b.integer(.I8, 99))
        }

        let x      = b.op(.Truncate, .I8, 1)
        let mask   = b.op(.Truncate, .I8, 2)
        let amount = b.op(.And, .I8, b.op(.Mul, .I8, x, x), mask)
        let sum    = b.op(.Add, .I8, loaded, amount)
        b.branch(b.op(.LtU, .I8, sum, loaded), overflow, done)
        b.begin(overflow)
        b.ret(b.integer(.I64, 256))
        b.begin(done)
        b.ret(b.op(.ExtendU, .I64, sum))
        Swag.require(verifyModule(ref module).isValid())
        let body = bodyOf(ref module)
        var found, memory: bool
        for ref inst in body.insts where inst.op == .Add and inst.form == .Checked
        {
            found  = true
            memory = inst.flags & .MemB != .Zero
        }

        Swag.require(found and memory == (not overwrites))
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            var sample   = 254_u8
            let address  = cast(u64, ref sample)
            Swag.require(compiled.call(0, address, 1, 0xFF, 0) == 255)
            Swag.require(sample == (overwrites ? 99 : 254))
            sample = 254
            Swag.require(compiled.call(0, address, 2, 0xFF, 0) == 256)
            Swag.require(sample == (overwrites ? 99 : 254))
        }
    }
}

// A signed narrow constant sum uses overflow for either sign of the constant.
#test
{
    for type in [IrType.I8, .I16]
    {
        let least = type == .I8 ? -128_s64 : -32768_s64
        let most  = type == .I8 ? 127_s64 : 32767_s64
        let increments: [4] s64 = type == .I8 ? [-128_s64, -1, 1, 127] : [-32768_s64, -1, 1, 32767]
        for increment in increments
        {
            var module: IrModule
            var b        = IrWriter.start(ref module, "signedNarrowConstant", .I64, [.I64])
            let overflow = b.addBlock()
            let done     = b.addBlock()
            let left     = b.op(.Truncate, type, 0)
            let sum      = b.op(.Add, type, left, b.integer(type, increment))
            let failed   = increment < 0 ? b.op(.LtS, type, left, sum) : b.op(.LtS, type, sum, left)
            b.branch(failed, overflow, done)
            b.begin(overflow)
            b.trap(.Overflow)
            b.begin(done)
            b.ret(b.op(.ExtendS, .I64, sum))
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(countChecked(ref module) == 1)
            for variant in VariantCount
            {
                let compiled = compileVariant(ref module, variant)
                for value in [least, least + 1, -128_s64, -1, 0, 1, 126, most - 1, most] where value >= least and value <= most
                {
                    let total = value + increment
                    let got   = compiled.call(0, cast #bit(u64, value), 0, 0, 0)
                    if total < least or total > most
                    {
                        Swag.require(compiled.program.trap().code == .Overflow)
                    }
                    else
                    {
                        Swag.require(compiled.program.trap().reason == .None and got == cast #bit(u64, total))
                    }
                }
            }
        }
    }
}

// A variable signed sum compared with one operand does not generally test overflow.
#test
{
    for type in [IrType.I8, .I16]
    {
        var module: IrModule
        var b    = IrWriter.start(ref module, "signedNarrowVariable", .I64, [.I64, .I64])
        let less = b.addBlock()
        let more = b.addBlock()
        let left = b.op(.Truncate, type, 0)
        let right = b.op(.Truncate, type, 1)
        let sum  = b.op(.Add, type, left, right)
        b.branch(b.op(.LtS, type, sum, left), less, more)
        b.begin(less)
        b.ret(b.integer(.I64, 1))
        b.begin(more)
        b.ret(b.integer(.I64, 0))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == 0)
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            Swag.require(compiled.call(0, 1, Swag.U64.Max, 0, 0) == 1)
            Swag.require(compiled.call(0, 1, 1, 0, 0) == 0)
        }
    }
}

// A different operand or the wrong direction is not a signed overflow test.
#test
{
    for wrongDirection in [false, true]
    {
        var module: IrModule
        var b        = IrWriter.start(ref module, "signedNarrowOther", .I64, [.I64, .I64])
        let less     = b.addBlock()
        let more     = b.addBlock()
        let left     = b.op(.Truncate, .I16, 0)
        let other    = wrongDirection ? left : b.op(.Truncate, .I16, 1)
        let constant = b.integer(.I16, wrongDirection ? -1 : 1)
        let sum      = b.op(.Add, .I16, left, constant)
        b.branch(b.op(.LtS, .I16, sum, other), less, more)
        b.begin(less)
        b.ret(b.integer(.I64, 1))
        b.begin(more)
        b.ret(b.integer(.I64, 0))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == 0)
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            Swag.require(compiled.call(0, 3, 10, 0, 0) == 1)
            Swag.require(compiled.call(0, 3, 0, 0, 0) == (wrongDirection ? 1 : 0))
        }
    }
}

// Both sign expressions must describe the same narrow sum or difference.
#test
{
    for type in [IrType.I8, .I16]
    {
        let least = type == .I8 ? -128_s64 : -32768_s64
        let most  = type == .I8 ? 127_s64 : 32767_s64
        for subtract in [false, true]
        {
            for swap in [false, true]
            {
                var module: IrModule
                var b        = IrWriter.start(ref module, "signedNarrowSigns", .I64, [.I64, .I64])
                let overflow = b.addBlock()
                let done     = b.addBlock()
                let left     = b.op(.Truncate, type, 0)
                let right    = b.op(.Truncate, type, 1)
                let result   = b.op(subtract ? .Sub : .Add, type, left, right)
                let first    = b.op(.Xor, type, left, subtract ? right : result)
                let second   = b.op(.Xor, type, subtract ? left : right, result)
                let both     = b.op(.And, type, swap ? second : first, swap ? first : second)
                b.branch(b.op(.LtS, type, both, b.integer(type, 0)), overflow, done)
                b.begin(overflow)
                b.trap(.Overflow)
                b.begin(done)
                b.ret(b.op(.ExtendS, .I64, result))
                Swag.require(verifyModule(ref module).isValid())
                Swag.require(countChecked(ref module) == 1)
                for variant in VariantCount
                {
                    let compiled = compileVariant(ref module, variant)
                    for leftValue in [least, least + 1, -1_s64, 0, 1, most - 1, most]
                    {
                        for rightValue in [least, least + 1, -1_s64, 0, 1, most - 1, most]
                        {
                            let expected = subtract ? leftValue - rightValue : leftValue + rightValue
                            let got = compiled.call(0, cast #bit(u64, leftValue), cast #bit(u64, rightValue), 0, 0)
                            if expected < least or expected > most
                            {
                                Swag.require(compiled.program.trap().code == .Overflow)
                            }
                            else
                            {
                                Swag.require(compiled.program.trap().reason == .None and got == cast #bit(u64, expected))
                            }
                        }
                    }
                }
            }
        }
    }
}

// A similar expression with a different factor is not an overflow check.
#test
{
    for type in [IrType.I8, .I16]
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "otherNarrowSigns", .I64, [.I64, .I64, .I64])
        let less   = b.addBlock()
        let done   = b.addBlock()
        let left   = b.op(.Truncate, type, 0)
        let right  = b.op(.Truncate, type, 1)
        let other  = b.op(.Truncate, type, 2)
        let result = b.op(.Add, type, left, right)
        let first  = b.op(.Xor, type, left, result)
        let second = b.op(.Xor, type, other, result)
        let both   = b.op(.And, type, first, second)
        b.branch(b.op(.LtS, type, both, b.integer(type, 0)), less, done)
        b.begin(less)
        b.ret(b.integer(.I64, 1))
        b.begin(done)
        b.ret(b.integer(.I64, 0))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countChecked(ref module) == 0)
        for variant in VariantCount
        {
            let compiled = compileVariant(ref module, variant)
            Swag.require(compiled.call(0, 1, 1, 0, 0) == 0)
            Swag.require(compiled.call(0, 1, 1, Swag.U64.Max, 0) == 0)
            Swag.require(compiled.call(0, Swag.U64.Max, 1, Swag.U64.Max, 0) == 1)
        }
    }
}
