#global private

using Core

// Describes a branch that needs a number to be under a limit and to have its bit set in a constant.
struct SetBranch
{
    word:      IrType     // Type of the constant
    mask:      u64
    limit:     u64
    isStrict:  bool     // `<` instead of `<=`
    isSwapped: bool     // The limit comes first
    changes:   bool     // The number changes before the branch
    isKept:    bool     // The sum also reads the truth value
}

// Writes `for i in n: v = (x + i) & 0xFF; if v in set: sum = sum * 3 + v else: sum += 1`.
func buildSet(b: *IrBuilder, set: SetBranch)
{
    discard b.begin("sets", .I64, [.I64, .I64, .I64, .I64])
    let sum    = b.value(.I64)
    let turn   = b.value(.I64)
    let number = b.value(set.word)
    let loop   = b.newBlock()
    let yes    = b.newBlock()
    let no     = b.newBlock()
    let next   = b.newBlock()
    let done   = b.newBlock()
    b.copy(sum, b.constant(.I64, 0))
    b.copy(turn, b.constant(.I64, 0))
    b.jump(loop)
    b.enter(loop)
    let whole = b.binary(.And, .I64, b.binary(.Add, .I64, 0, turn), b.constant(.I64, 0xFF))
    b.copy(number, set.word == .I64 ? whole : b.emit(.Truncate, .I32, .I32, whole))
    let count = b.binary(.And, set.word, number, b.constant(set.word, set.word == .I64 ? 63 : 31))
    let low   = b.emit(.Truncate, .I8, .I8, b.binary(.ShrU, set.word, b.constant(set.word, set.mask), count))
    let isIn  = b.compare(set.isStrict ? .LtU : .LeU, set.word, number, b.constant(set.word, set.limit))
    let both  = b.binary(.And, .I8, set.isSwapped ? isIn : low, set.isSwapped ? low : isIn)
    if set.isKept
    {
        b.copy(sum, b.binary(.Add, .I64, sum, b.unary(.ExtendU, .I64, both)))
    }

    if set.changes
    {
        b.copy(number, b.binary(.Add, set.word, number, b.constant(set.word, 1)))
    }

    b.branch(both, yes, no)
    b.enter(yes)
    let read = set.word == .I64 ? number : b.unary(.ExtendU, .I64, number)
    b.copy(sum, b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 3)), read))
    b.jump(next)
    b.enter(no)
    b.copy(sum, b.binary(.Xor, .I64, sum, b.constant(.I64, 0x55)))
    b.jump(next)
    b.enter(next)
    b.copy(turn, b.binary(.Add, .I64, turn, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, turn, 1), loop, done)
    b.enter(done)
    b.ret(.I64, sum)
}

#[Swag.Safety(.Overflow | .Math, false)]
func expected(set: SetBranch, x, n: u64)->u64
{
    var sum = 0_u64
    for i in n
    {
        let number = (x + i) & 0xFF
        let bit    = (set.mask >> cast(u32, number & (set.word == .I64 ? 63 : 31))) & 1
        let isIn   = bit != 0 and (number < set.limit or (number == set.limit and not set.isStrict))
        sum += set.isKept and isIn ? 1 : 0
        sum = isIn ? sum * 3 + number + (set.changes ? 1_u64 : 0) : sum ^ 0x55
    }

    return sum
}

// Tells whether the machine code of `module` tests a bit after the limit, with a branch of its own.
func hasBitTest(module: *const IrModule)->bool
{
    var body: X64.Body
    body.build(module, 0)
    for ref inst in body.insts where inst.form == .Bit
    {
        return true
    }

    return false
}

#test
{
    for seed in seedCount(400)
    {
        var dice         = IrDice{seed}
        let word: IrType = dice.chance(50) ? .I64 : .I32
        let set          = SetBranch{
            word,
            word == .I64 ? dice.next() : dice.next() & 0xFFFF_FFFF,
            dice.below(word == .I64 ? 66 : 34),
            dice.chance(50),
            dice.chance(50),
            dice.chance(20),
            dice.chance(20)}
        var b: IrBuilder
        buildSet(ref b, set)
        Swag.require(verifyModule(ref b.module).isValid())
        if not set.changes and not set.isKept
        {
            Swag.require(hasBitTest(ref b.module), Format.toString("seed %", seed).toString())
        }

        for isOptimized in [false, true]
        {
            var module = b.module
            if isOptimized
            {
                optimizeModule(ref module, .Full)
            }

            for v in VariantCount
            {
                let variant = compileVariant(ref module, v)
                for x in [0_u64, 1, 30, 200]
                {
                    let result = variant.call(0, x, 90, 0, 0)
                    Swag.require(result == expected(set, x, 90), Format.toString("seed % variant % optimized % x %", seed, v, isOptimized, x).toString())
                }
            }
        }
    }
}
