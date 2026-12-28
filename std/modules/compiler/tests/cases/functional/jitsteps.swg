#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes loops that move cursors in a buffer, and read it at the places before and after each move.
struct CursorWriter
{
    dice:    IrDice
    b:       IrWriter
    params:  [4] u32
    base:    u32
    hash:    u32
    cursors: [3] u32
    kept:    [4] u32     // Variables that hold an index before or after a move, at times
}

impl CursorWriter
{
    mtd write()
    {
        let b     = ref .b
        let slot  = b.op(.SlotAddress, .I64, b.slot(1024, 16))
        let fill  = b.value(.I64)
        let first = b.addBlock()
        let ready = b.addBlock()
        b.copy(fill, b.integer(.I64, 0))
        b.jump(first)
        b.begin(first)
        let item = b.op(.Mul, .I64, b.op(.Add, .I64, fill, .params[1]), b.integer(.I64, 0x1E37_79B9_7F4A_7C15))
        b.store(.I64, b.op(.Add, .I64, slot, fill), item)
        b.copy(fill, b.op(.Add, .I64, fill, b.integer(.I64, 8)))
        b.branch(b.op(.LtU, .I64, fill, b.integer(.I64, 1024)), first, ready)

        // The buffer is not at a place that the compiler knows.
        b.begin(ready)
        let isOdd = b.op(.Truncate, .I8, b.op(.And, .I64, .params[0], b.integer(.I64, 1)))
        let near  = b.op(.Add, .I64, slot, b.integer(.I64, 256))
        let far   = b.op(.Add, .I64, slot, b.integer(.I64, 512))
        .base = b.value(.I64)
        let one  = b.addBlock()
        let two  = b.addBlock()
        let head = b.addBlock()
        let done = b.addBlock()
        let turn = b.value(.I64)
        .hash = b.value(.I64)
        b.copy(turn, b.integer(.I64, 0))
        b.copy(.hash, .params[2])
        for i in .cursors.count
        {
            .cursors[i] = b.value(.I64)
            b.copy(.cursors[i], b.op(.And, .I64, .params[i], b.integer(.I64, 31)))
        }

        for i in .kept.count
        {
            .kept[i] = b.value(.I64)
            b.copy(.kept[i], b.op(.And, .I64, .params[i], b.integer(.I64, 15)))
        }

        b.branch(isOdd, one, two)
        b.begin(one)
        b.copy(.base, near)
        b.jump(head)
        b.begin(two)
        b.copy(.base, far)
        b.jump(head)

        b.begin(head)
        for _ in 1 + .dice.below(5)
        {
            .move()
        }

        for cursor in .cursors
        {
            b.copy(cursor, b.op(.And, .I64, cursor, b.integer(.I64, 31)))
        }

        b.copy(turn, b.op(.Add, .I64, turn, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, turn, b.integer(.I64, 9)), head, done)
        b.begin(done)
        for cursor in .cursors
        {
            .mix(cursor)
        }

        b.ret(.hash)
    }

    mtd mix(value: u32)
    {
        let b = ref .b
        b.copy(.hash, b.op(.Xor, .I64, b.op(.Mul, .I64, .hash, b.integer(.I64, 31)), value))
    }

    // Reads or writes at an index.
    mtd touch(index: u32)
    {
        let b     = ref .b
        let place = b.op(.Add, .I64, .base, .dice.chance(25) ? b.op(.Shl, .I64, index, b.integer(.I64, 2)) : index)
        if .dice.chance(20)
        {
            b.store(.I32, place, b.op(.Truncate, .I32, .hash))
        }
        else if .dice.chance(50)
        {
            .mix(b.op(.Load, .I64, place))
        }
        else
        {
            .mix(b.op(.ExtendU, .I64, b.op(.Load, .I8, place)))
        }
    }

    // Uses the index before a move, and perhaps the one after.
    mtd spend(old, next: u32)
    {
        for _ in .dice.below(4)
        {
            if .dice.chance(12)
            {
                .mix(.dice.chance(50) ? old : next)
            }
            else if .dice.chance(15)
            {
                .mix(.b.op(.Add, .I64, old, .b.integer(.I64, 1 + .dice.below(9))))
            }
            else
            {
                .touch(.dice.chance(70) ? old : next)
            }
        }
    }

    mtd move()
    {
        let b      = ref .b
        let cursor = .cursors[.dice.below(.cursors.count)]
        var old    = cursor
        if .dice.chance(75)
        {
            old = .dice.chance(70) ? b.value(.I64) : .dice.pick(.kept)
            b.copy(old, cursor)
        }

        if .dice.chance(25)
        {
            .touch(old)
        }

        const Counts: [4] s64 = [1, 2, 4, -1]
        let next = .dice.chance(70) ? b.value(.I64) : .dice.pick(.kept)
        b.emit({op: .Add, type: .I64, dst: next, a: old, b: b.integer(.I64, .dice.pick(Counts))})
        let isEarly = .dice.chance(70)
        if isEarly
        {
            b.copy(cursor, next)
        }

        .spend(old, next)
        if .dice.chance(20)
        {
            // Another index can take the place of one of them.
            b.copy(.dice.pick(.kept), .cursors[.dice.below(.cursors.count)])
            .spend(old, next)
        }

        if .dice.chance(40)
        {
            // Some paths read the old index too.
            let side = b.addBlock()
            let rest = b.addBlock()
            b.branch(b.op(.LtU, .I64, b.op(.And, .I64, .hash, b.integer(.I64, 7)), b.integer(.I64, 3)), side, rest)
            b.begin(side)
            .spend(old, next)
            if .dice.chance(50)
            {
                b.copy(cursor, b.op(.Add, .I64, old, b.integer(.I64, 3)))
                .spend(old, next)
            }

            b.jump(rest)
            b.begin(rest)
        }

        if not isEarly
        {
            b.copy(cursor, next)
        }
    }
}

// What a loop reads before the place of a cursor is right, whatever else uses both indices.
#test
{
    let seeds = seedCount(400)
    var moved: u64
    for seed in seeds
    {
        var module: IrModule
        var writer = CursorWriter{dice: IrDice{seed}, b: IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64]), params: [0, 1, 2, 3], base: 0, hash: 0, cursors: [0, 0, 0], kept: [0, 0, 0, 0]}
        writer.write()
        let source = module
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        Swag.require(checkModule(ref module), Format.toString("seed %", seed).toString())
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), Format.toString("optimized seed %", seed).toString())

        // A place before the index can only come from there: the counts above are nearly all positive.
        var body: X64.Body
        body.build(ref source, 0)
        for ref address in body.addresses where address.kind == .Value and address.disp < 0
        {
            moved += 1
        }
    }

    Swag.require(moved > seeds / 2, Format.toString("%", moved).toString())
}

// A cursor, its last place and the variable that gives it back at the next turn have one register, and the old index
// has none.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "cursor", .I64, [.I64, .I64])
    let at    = b.value(.I64)
    let shown = b.value(.I64)
    let sum   = b.value(.I64)
    let head  = b.addBlock()
    let done  = b.addBlock()
    b.copy(at, b.integer(.I64, 0))
    b.copy(shown, at)
    b.copy(sum, b.integer(.I64, 0))
    b.jump(head)
    b.begin(head)
    let old = b.value(.I64)
    b.copy(old, at)
    let next = b.op(.Add, .I64, old, b.integer(.I64, 1))
    b.copy(shown, next)
    b.copy(at, next)
    let item = b.op(.Load, .I8, b.op(.Add, .I64, 0, old))
    b.copy(sum, b.op(.Add, .I64, sum, b.op(.ExtendU, .I64, item)))
    b.branch(b.op(.LtU, .I64, next, 1), head, done)
    b.begin(done)
    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 100)), shown))
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)

    var body:      X64.Body
    var allocator: X64.Allocator
    let abi = X64.abiOf(.SystemV)
    body.build(ref module, 0)
    allocator.run(ref module, 0, ref body, ref abi, ref abi)
    Swag.require(body.values[old].uses == 0)
    Swag.require(allocator.places[at] == allocator.places[next] and allocator.places[at] == allocator.places[shown])

    let text = [cast(u8, 3), 5, 7, 11]
    for v in VariantCount
    {
        let variant = compileVariant(ref module, v)
        Swag.require(variant.call(0, cast(u64, ref text[0]), 4, 0, 0) == 2604)
        Swag.require(variant.call(0, cast(u64, ref text[0]), 1, 0, 0) == 301)
    }
}
