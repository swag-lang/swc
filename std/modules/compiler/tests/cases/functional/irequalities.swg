#global private
#global #[Swag.StrictSafety]

#[Swag.CallingConvention(.C)]
alias Comparer = func(*const void, u64)->u64

const TextBytes = 40_u64

func countOf(function: *const IrFunction, op: IrOp)->u64
{
    var count = 0_u64
    for ref inst in function.code where inst.op == op
    {
        count += 1
    }

    return count
}

// Returns the constant number of bytes that the comparison of `function` has, or zero.
func comparedSize(function: *const IrFunction)->u64
{
    var size = 0_u32
    for ref inst in function.code where inst.op == .MemEqual
    {
        size = cast(u32, inst.imm)
    }

    for ref inst in function.code where inst.dst == size and inst.op == .Const
    {
        return inst.imm
    }

    return 0
}

// Writes a function that compares `n` bytes at its first parameter with a constant text, where `n` is its
// second one: only when `n` is `size`, or whatever it is.
func buildComparison(size: u64, isInside: bool)->IrModule
{
    var module: IrModule
    for i in TextBytes
    {
        module.data.add(cast(u8, i * 5 + 1))
    }

    var b     = IrWriter.start(ref module, "f", .I64, [.I64, .I64])
    let same  = b.addBlock()
    let other = b.addBlock()
    let text  = b.value(.I64)
    b.emit({op: .GlobalAddress, type: .I64, dst: text, imm: 3, detail: 1})
    b.branch(b.op(.Eq, .I64, 1, b.integer(.I64, cast(s64, size))), same, other)
    b.begin(same)
    if isInside
    {
        b.ret(b.op(.ExtendU, .I64, b.op(.MemEqual, .I8, 0, text, 1)))
        b.begin(other)
        b.ret(b.integer(.I64, 2))
    }
    else
    {
        b.store(.I8, 0, b.integer(.I8, 16))
        b.jump(other)
        b.begin(other)
        b.ret(b.op(.ExtendU, .I64, b.op(.MemEqual, .I8, 0, text, 1)))
    }

    return module
}

// The number of bytes is known where the branch implies it.
#test
{
    for size in 0_u64 to 33
    {
        for isInside in [true, false]
        {
            let source = buildComparison(size, isInside)
            var module = source
            Swag.require(verifyModule(ref source).isValid())
            optimizeSafely(ref module)
            Swag.require(countOf(ref module.functions[0], .MemEqual) == (not isInside or size > 16 ? 1_u64 : 0))
            if isInside and size > 16
            {
                Swag.require(comparedSize(ref module.functions[0]) == size)
            }

            let program = expect JitProgram.compile(ref module)
            for changed in 0_u64 to 34
            {
                var bytes: [64] u8
                for i in 36_u64
                {
                    bytes[i] = cast(u8, (i + 3) * 5 + 1)
                }

                bytes[changed] ^= 0x10
                for count in [size, size + 1]
                {
                    // The store puts back the first byte.
                    let isSame = changed >= count or not isInside and count == size and changed == 0
                    let wanted = isInside and count != size ? 2_u64 : isSame ? 1 : 0
                    var interpreter: Interpreter
                    requireLoaded(ref interpreter, ref module)
                    var place = bytes
                    interpreter.allowMemory(ref place, #sizeof(#type [64] u8))
                    Swag.require(interpreter.call(0, [cast(u64, ref place), count]).value == wanted)
                    place = bytes
                    var found: u64
                    #[Swag.Trusted("IrWriter emits f with the Comparer signature and C calling convention, and count is at most 34 in a 64-byte buffer")]
                    {
                        found = cast(Comparer, program.address(0))(ref place, count)
                    }
                    Swag.require(found == wanted)
                }
            }
        }
    }
}

// Writes a function that computes `a * 10 + b` on both sides of a condition on `a` and `b`.
func buildSides(joined, left, right: IrOp, isInverted: bool)->IrModule
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "f", .I64, [.I64, .I64])
    let yes   = b.addBlock()
    let no    = b.addBlock()
    let first = b.op(left, .I64, 0, b.integer(.I64, 3))
    var test  = b.op(joined, .I8, first, b.op(right, .I64, 1, b.integer(.I64, 5)))
    if isInverted
    {
        test = b.op(.Eq, .I8, test, b.integer(.I8, 0))
    }

    b.branch(test, yes, no)
    for side in [yes, no]
    {
        b.begin(side)
        let total = b.op(.Add, .I64, b.op(.Mul, .I64, 0, b.integer(.I64, 10)), 1)
        b.ret(b.op(.Add, .I64, total, b.integer(.I64, side == yes ? 1000 : 2000)))
    }

    return module
}

#test
{
    for joined in [IrOp.And, .Or]
    {
        for left in [IrOp.Eq, .Ne]
        {
            for right in [IrOp.Eq, .Ne, .LtU]
            {
                for isInverted in [false, true]
                {
                    let source = buildSides(joined, left, right, isInverted)
                    var module = source
                    optimizeSafely(ref module)
                    var before, after: Interpreter
                    requireLoaded(ref before, ref source)
                    requireLoaded(ref after, ref module)
                    for a in 2_u64 to 4
                    {
                        for b in 4_u64 to 6
                        {
                            Swag.require(before.call(0, [a, b]).value == after.call(0, [a, b]).value)
                        }
                    }
                }
            }
        }
    }

    // Both values are known on one side.
    var module = buildSides(.And, .Eq, .Eq, false)
    optimizeModule(ref module, .Full)
    var found = false
    for ref inst in module.functions[0].code
    {
        found = found or inst.op == .Const and inst.imm == 1035
    }

    Swag.require(found)
}
