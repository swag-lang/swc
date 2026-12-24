#global private

using Core

// Writes functions whose loop chooses among many blocks. Some of these only copy a value that keeps its place,
// some lead to another one, and some hold a loop that vectors can run.
struct EmptyBlockWriter
{
    dice:    IrDice
    builder: IrWriter
    params:  [4] u32
}

impl EmptyBlockWriter
{
    // Begins a loop, and returns its counter and its first block.
    mtd startLoop()->{i, head: u32}
    {
        let b = ref .builder
        let i = b.value(.I64)
        b.copy(i, b.integer(.I64, 0))
        let head = b.addBlock()
        b.jump(head)
        b.begin(head)
        return {i, head}
    }

    mtd endLoop(i, head: u32, count: s64)
    {
        let b    = ref .builder
        let next = b.addBlock()
        b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, i, b.integer(.I64, count)), head, next)
        b.begin(next)
    }

    mtd write()
    {
        let b    = ref .builder
        let slot = b.slot(256, 16)
        let base = b.op(.SlotAddress, .I64, slot)
        let fill = .startLoop()
        let item = b.op(.Truncate, .I32, b.op(.Add, .I64, b.op(.Mul, .I64, fill.i, .params[1]), .params[2]))
        b.store(.I32, b.op(.Add, .I64, base, b.op(.Shl, .I64, fill.i, b.integer(.I64, 2))), item)
        .endLoop(fill.i, fill.head, 64)

        let hash   = b.value(.I64)
        let result = b.value(.I64)
        let old    = b.value(.I64)
        b.copy(hash, b.integer(.I64, 1))
        b.copy(result, .params[3])
        let turn = .startLoop()
        b.copy(old, b.op(.Xor, .I64, result, turn.i))
        let sum = b.op(.Add, .I64, .params[0], b.op(.Mul, .I64, turn.i, b.integer(.I64, 7)))
        .choose(result, old, b.op(.And, .I64, sum, b.integer(.I64, 15)), base)
        b.copy(hash, b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), result))
        .endLoop(turn.i, turn.head, 20)

        b.ret(hash)
    }

    mtd choose(result, old, chosen, base: u32)
    {
        let b     = ref .builder
        let count = 3 + .dice.below(10)
        let after = b.addBlock()
        var cases: Array!{u32}
        for count + 1
        {
            cases.add(b.addBlock())
        }

        for i in count
        {
            let other = i + 1 < count ? b.addBlock() : cases[count]
            b.branch(b.op(.Eq, .I64, chosen, b.integer(.I64, i)), cases[i], other)
            if i + 1 < count
            {
                b.begin(other)
            }
        }

        // The last one is that of all the other values.
        for block, i in cases
        {
            b.begin(block)
            let kind = .dice.below(100)
            if kind < 55
            {
                b.copy(result, old)
            }
            else if kind < 75
            {
                b.copy(result, b.op(.Add, .I64, old, b.integer(.I64, i + 1)))
            }
            else if kind < 85 and i + 1 < cases.count
            {
                b.jump(cases[i + 1])
                continue
            }
            else
            {
                let sum = b.value(.I32)
                b.copy(sum, b.integer(.I32, 0))
                let turn  = .startLoop()
                let place = b.op(.Add, .I64, base, b.op(.Shl, .I64, turn.i, b.integer(.I64, 2)))
                b.copy(sum, b.op(.Add, .I32, sum, b.op(.Load, .I32, place)))
                .endLoop(turn.i, turn.head, 64)
                b.copy(result, b.op(.ExtendU, .I64, sum))
            }

            b.jump(after)
        }

        b.begin(after)
    }
}

// Branches go around the blocks that only copy values, from tests, from tables and to the end of loops.
#test
{
    var skipped, tables, loops: u64
    for seed in seedCount(200)
    {
        var module: IrModule
        var writer = EmptyBlockWriter{dice: IrDice{seed}, builder: IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64]), params: [0, 1, 2, 3]}
        writer.write()
        let source = module
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        Swag.require(checkModule(ref module), Format.toString("seed %", seed).toString())
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), Format.toString("optimized seed %", seed).toString())

        var emitter = X64.Emitter{module: ref module, abi: X64.abiOf(.SystemV)}
        emitter.prepare(0)
        skipped += emitter.skippedCount()
        var body: X64.Body
        body.build(ref module, 0)
        tables += body.tables.count
        loops  += body.vectorLoops.count
    }

    Swag.require(skipped > 50 and tables > 50 and loops > 20, Format.toString("% % %", skipped, tables, loops).toString())
}

// Two blocks that lead to each other stay, since the program waits there for ever.
#test
{
    var module: IrModule
    var b    = IrWriter.start(ref module, "wait", .I64, [.I64])
    let one  = b.addBlock()
    let two  = b.addBlock()
    let last = b.addBlock()
    b.branch(b.op(.Eq, .I64, 0, b.integer(.I64, 5)), one, last)
    b.begin(one)
    b.jump(two)
    b.begin(two)
    b.jump(one)
    b.begin(last)
    b.ret(b.integer(.I64, 3))
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(compileVariant(ref module, 0).call(0, 1, 0, 0, 0) == 3)
}
