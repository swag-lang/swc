#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const Items   = 64_u32     // Integers of the array
const Counter = 16_u64     // Where the variables are in the data
const Fields  = 32_u64
const Array0  = 80_u64
const AllData = Array0 + Items * 8

// Writes functions whose loops count in memory, next to an array that they also write.
struct PlaceWriter
{
    b:       IrBuilder
    dice:    IrDice
    counter: u32     // Addresses of the variables
    fields:  u32
    items:   u32
    slot:    u32
    unknown: u32
    total:   u32
    walker:  u32     // An address in the array, that the code changes
    index:   u32     // The same, from its start
    mark:    u32     // Another index, which is often the same
}

impl PlaceWriter
{
    mtd dataAt(offset: u64)->u32 => .b.emit(.GlobalAddress, .I64, .I64, NoValue, NoValue, offset)

    // Returns the address of one of a few integers that the code often accesses.
    mtd place()->struct {at: u32, from: u64}
    {
        switch .dice.below(6)
        {
        case 0:  return {.fields, 8}
        case 1:  return {.fields, .dice.below(2) ? 16_u64 : 20}
        case 2:  return {.slot, .dice.below(2) * 8}
        case 3:  return {.items, .dice.below(4) * 8}
        default: return {.counter, 0}
        }
    }

    // Returns the address of an integer of the array that depends on `index`.
    mtd itemOf(index: u32)->u32
    {
        if .dice.below(4) == 0
        {
            // A number of 32 bits, which never leads before the first integer that is added to it.
            let after  = .dice.below(5) * 8
            let small  = .b.unary(.ExtendU, .I64, .b.unary(.Truncate, .I32, .b.binary(.And, .I64, index, .b.constant(.I64, Items / 2 - 1))))
            let scaled = .b.binary(.Shl, .I64, small, .b.constant(.I64, 3))
            return .dice.below(2) ? .b.binary(.Add, .I64, .items, .b.binary(.Add, .I64, scaled, .b.constant(.I64, after))) :
                   .b.binary(.Add, .I64, .b.binary(.Add, .I64, scaled, .items), .b.constant(.I64, after))
        }

        let offset = .b.binary(.Shl, .I64, .b.binary(.And, .I64, index, .b.constant(.I64, Items - 1)), .b.constant(.I64, 3))
        if .dice.below(3) == 0
        {
            // An integer before the one of an index that is not zero.
            let after = .b.binary(.Add, .I64, .items, .b.binary(.Or, .I64, offset, .b.constant(.I64, 8)))
            return .b.binary(.Add, .I64, after, .b.constant(.I64, 0 - #wrap 8_u64))
        }

        return .dice.below(2) ? .b.binary(.Add, .I64, .items, offset) : .b.binary(.Add, .I64, offset, .items)
    }

    mtd read()->u32
    {
        const Types: [6] IrType = [.I64, .I64, .I64, .I64, .I32, .I8]
        let type       = Types[.dice.below(6)]
        let {at, from} = .place()
        let value      = .dice.below(4) ? .b.load(type, at, from) : .b.load(type, .itemOf(.b.load(.I64, .counter, 0)), 0)
        return type == .I64 ? value : .b.unary(.ExtendU, .I64, value)
    }

    // Moves the address or the index by a few integers, back to the start past the middle.
    mtd writeStep()
    {
        let step = .b.constant(.I64, (1 + .dice.below(2)) * 8)
        let mask = .b.constant(.I64, Items * 4 - 1)
        switch .dice.below(6)
        {
        case 0:
            .b.copy(.walker, .b.binary(.Add, .I64, .items, .index))
            return

        case 1:
            .b.copy(.mark, .index)
            return

        case 2:
            .b.copy(.index, .mark)
            return
        }

        if .dice.below(2)
        {
            let index = .dice.below(3) ? .index : .mark
            .b.raw(.And, .I64, index, .b.binary(.Add, .I64, index, step), mask, 0)
            return
        }

        let from = .b.binary(.Sub, .I64, .b.binary(.Add, .I64, .walker, step), .items)
        .b.copy(.walker, .b.binary(.Add, .I64, .items, .b.binary(.And, .I64, from, mask)))
    }

    // Returns the place that the address or the index gives, or one next to it.
    mtd movingPlace()->struct {at: u32, from: u64}
    {
        let from = .dice.below(3) * 8
        if .dice.below(3) == 0
        {
            // The address is the one of before the step, or what gives it is.
            let old     = .b.unary(.Copy, .I64, .index)
            let address = .b.binary(.Add, .I64, .items, .index)
            .writeStep()
            if .dice.below(2)
            {
                .b.copy(.total, .b.binary(.Add, .I64, .total, .b.load(.I64, .b.binary(.Add, .I64, .items, .index), from)))
            }

            return {.dice.below(2) ? address : .b.binary(.Add, .I64, .items, old), from}
        }

        return {.dice.below(3) == 0 ? .walker : .b.binary(.Add, .I64, .items, .dice.below(2) ? .index : .mark), from}
    }

    // Copies some bytes between two variables, or between two parts of the array.
    mtd writeCopy()
    {
        if .dice.below(2)
        {
            .b.raw(.MemCopy, .Void, NoValue, .itemOf(.index), .dice.below(2) ? .slot : .counter, 8)
            return
        }

        let from = .b.binary(.Add, .I64, .items, .b.constant(.I64, (8 + .dice.below(16)) * 8))
        let into = .b.binary(.Add, .I64, .dice.below(2) ? .fields : .slot, .b.constant(.I64, 8))
        .b.raw(.MemCopy, .Void, NoValue, into, from, .dice.below(2) ? 16 : 24)
    }

    mtd writeWork(depth: u32)
    {
        for _ in 1 + .dice.below(5)
        {
            let value = .read()
            .b.copy(.total, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, .total, .b.constant(.I64, 31)), value))
            switch .dice.below(depth < 2 ? 15 : 13)
            {
            case 0, 1:
                .b.store(.I64, .counter, .b.binary(.Add, .I64, .b.load(.I64, .counter, 0), .b.constant(.I64, 1)), 0)

            case 2:
                let {at, from} = .place()
                .b.store(.I64, at, .b.binary(.Xor, .I64, value, .total), from)

            case 3:
                .b.store(.I64, .itemOf(value), .total, 0)

            case 4:
                let {at, from} = .place()
                .b.store(.I32, at, .b.constant(.I32, .dice.below(1000)), from)

            case 5:
                if .dice.below(4) == 0
                {
                    .b.store(.I64, .unknown, value, 0)
                }

            case 6, 7:
                let {at, from} = .movingPlace()
                .b.copy(.total, .b.binary(.Xor, .I64, .total, .b.load(.I64, at, from)))

            case 8:
                let {at, from} = .movingPlace()
                .b.store(.I64, at, .total, from)

            case 9:
                .writeStep()

            case 10:
                if .dice.below(3) == 0
                {
                    discard .b.call(.Call, .Void, 1, [.counter])
                }

            case 11:
                .writeCopy()

            case 12:
                .b.raw(.MemZero, .Void, NoValue, .dice.below(2) ? .counter : .itemOf(value), NoValue, 8)

            case 13:
                let yes = .b.newBlock()
                let end = .b.newBlock()
                .b.branch(.b.compare(.Ne, .I64, .b.binary(.And, .I64, value, .b.constant(.I64, 1)), .b.constant(.I64, 0)), yes, end)
                .b.enter(yes)
                .writeWork(depth + 1)
                .b.jump(end)
                .b.enter(end)

            default:
                .writeLoop(depth + 1)
            }
        }
    }

    mtd writeLoop(depth: u32)
    {
        let turn = .b.value(.I64)
        let loop = .b.newBlock()
        let done = .b.newBlock()
        .b.copy(turn, .b.constant(.I64, 0))
        .b.jump(loop)
        .b.enter(loop)
        .writeWork(depth)
        if .dice.below(3) == 0
        {
            // The loop can end in the middle.
            let rest = .b.newBlock()
            .b.branch(.b.compare(.Eq, .I64, .b.binary(.And, .I64, .total, .b.constant(.I64, 15)), .b.constant(.I64, 3)), done, rest)
            .b.enter(rest)
        }

        .b.copy(turn, .b.binary(.Add, .I64, turn, .b.constant(.I64, 1)))
        .b.branch(.b.compare(.LtU, .I64, turn, .b.constant(.I64, 2 + .dice.below(5))), loop, done)
        .b.enter(done)
    }

    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        .b.module.data.resize(AllData + 16)
        .b.module.variables.add(IrVariable{Counter, 9, 8, false})
        .b.module.variables.add(IrVariable{Fields, 33, 8, false})
        .b.module.variables.add(IrVariable{Array0, Items * 8 + 1, 8, false})

        discard .b.begin("places", .I64, [.I64, .I64, .I64, .I64])
        .counter = .dataAt(Counter)
        .fields  = .dataAt(Fields)
        .items   = .dataAt(Array0)
        .slot    = .b.emit(.SlotAddress, .I64, .I64, .b.slot(32), NoValue, 0)
        for i in 4_u64
        {
            .b.store(.I64, .slot, cast(u32, i), i * 8)
        }

        let start   = .dataAt(0)
        let at      = .b.value(.I64)
        let filling = .b.newBlock()
        let filled  = .b.newBlock()
        .b.copy(at, .b.constant(.I64, 0))
        .b.jump(filling)
        .b.enter(filling)
        .b.store(.I64, .b.binary(.Add, .I64, start, at), .b.binary(.Mul, .I64, .b.binary(.Add, .I64, at, 0), .b.constant(.I64, 0x9E37_79B9)), 0)
        .b.copy(at, .b.binary(.Add, .I64, at, .b.constant(.I64, 8)))
        .b.branch(.b.compare(.LtU, .I64, at, .b.constant(.I64, AllData)), filling, filled)
        .b.enter(filled)

        // One of two addresses, and the code does not tell which one.
        let {at: one, from: first}    = .place()
        let {at: other, from: second} = .place()
        let condition = .b.compare(.Ne, .I64, .b.binary(.And, .I64, 1, .b.constant(.I64, 1)), .b.constant(.I64, 0))
        .unknown = .b.emit(.Select, .I64, .I64, .b.binary(.Add, .I64, one, .b.constant(.I64, first)), .b.binary(.Add, .I64, other, .b.constant(.I64, second)), condition)
        .total   = .b.value(.I64)
        .walker  = .b.value(.I64)
        .index   = .b.value(.I64)
        .mark    = .b.value(.I64)
        .b.copy(.total, 2)
        .b.copy(.walker, .items)
        .b.copy(.index, .b.constant(.I64, 8))
        .b.copy(.mark, .b.constant(.I64, 16))
        .writeLoop(0)
        .writeLoop(1)

        // Every byte counts in the result.
        let sum    = .b.value(.I64)
        let adding = .b.newBlock()
        let end    = .b.newBlock()
        .b.copy(sum, .b.binary(.Add, .I64, .total, .b.binary(.Add, .I64, .b.load(.I64, .slot, 0), .b.load(.I64, .slot, 8))))
        .b.copy(at, .b.constant(.I64, 0))
        .b.jump(adding)
        .b.enter(adding)
        let word = .b.load(.I64, .b.binary(.Add, .I64, start, at), 0)
        .b.copy(sum, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, sum, .b.constant(.I64, 31)), word))
        .b.copy(at, .b.binary(.Add, .I64, at, .b.constant(.I64, 8)))
        .b.branch(.b.compare(.LtU, .I64, at, .b.constant(.I64, AllData)), adding, end)
        .b.enter(end)
        .b.ret(.I64, sum)

        // Adds one to an integer.
        discard .b.begin("touch", .Void, [.I64])
        .b.current().isKept = true
        .b.store(.I64, 0, .b.binary(.Add, .I64, .b.load(.I64, 0, 0), .b.constant(.I64, 1)), 0)
        .b.retVoid()
    }
}

// Only lets the loads read what the memory is known to have.
func reusePlaces(module: *IrModule)->bool
{
    var places: Array!{KeptPlace}
    for it in module.variables
    {
        places.add(KeptPlace{it.offset, it.size})
    }

    var graph:  FlowGraph
    var reuser: PlaceReuser
    let function = ref module.functions[0]
    graph.build(function)
    graph.findLoops()
    return reuser.run(function, places.toSlice(), ref graph)
}

// Keeps the places that the loops read in values, then only writes them after the loops. Returns whether a store moved.
func sinkStores(module: *IrModule)->bool
{
    var places: Array!{KeptPlace}
    for it in module.variables
    {
        places.add(KeptPlace{it.offset, it.size})
    }

    var graph:  FlowGraph
    var keeper: PlaceKeeper
    var sinker: StoreSinker
    let function = ref module.functions[0]
    graph.build(function)
    graph.findLoops()
    if keeper.run(function, places.toSlice(), ref graph)
    {
        graph.forgetValues()
        graph.build(function)
        graph.findLoops()
    }

    return sinker.run(function, places.toSlice(), ref graph)
}

// Runs the code as it is written, with the places alone, and once optimized. It first writes all its data.
#test
{
    var reused, sunk: u32
    for seed in seedCount(600)
    {
        var writer: PlaceWriter
        writer.write(seed)
        let source = ref writer.b.module
        let check  = verifyModule(source)
        if not check.isValid()
        {
            Console.println(check.message)
            Swag.require(false)
        }

        let plain = compileVariant(source, 0)
        var first = deref source
        reused += reusePlaces(ref first) ? 1 : 0

        Swag.require(verifyModule(ref first).isValid())
        let alone = compileVariant(ref first, 0)
        for i in 4_u64
        {
            if alone.call(0, i, i * 7 + 1, seed, i) != plain.call(0, i, i * 7 + 1, seed, i)
            {
                Console.println("seed ", seed, " alone")
                Swag.require(false)
            }
        }

        var second = deref source
        if sinkStores(ref second)
        {
            sunk += 1
            Swag.require(verifyModule(ref second).isValid())
            let after = compileVariant(ref second, 0)
            for i in 4_u64
            {
                if after.call(0, i, i * 7 + 1, seed, i) != plain.call(0, i, i * 7 + 1, seed, i)
                {
                    Console.println("seed ", seed, " sunk")
                    Swag.require(false)
                }
            }
        }

        var module = deref source
        optimizeModule(ref module, .Full)
        for v in VariantCount
        {
            let variant = compileVariant(ref module, v)
            for i in 4_u64
            {
                let wanted = plain.call(0, i, i * 7 + 1, seed, i)
                let result = variant.call(0, i, i * 7 + 1, seed, i)
                if result != wanted
                {
                    Console.println("seed ", seed, " variant ", v)
                    Swag.require(false)
                }
            }
        }
    }

    Swag.require(reused > seedCount(600) * 3 / 4, Format.toString("% reused", reused).toString())
    Swag.require(sunk > seedCount(600) / 20, Format.toString("% sunk", sunk).toString())
}

// Writes `while items[counter] != 0 { items[counter + 32] = 1; counter += 1 }`. The store of `isUnknown` can write anything.
func buildScan(b: *IrBuilder, isUnknown: bool)
{
    b.module.data.resize(AllData + 16)
    b.module.variables.add(IrVariable{Counter, 9, 8, false})
    b.module.variables.add(IrVariable{Array0, Items * 8 + 1, 8, false})
    discard b.begin("scan", .I64, [.I64, .I64, .I64, .I64])
    let counter = b.emit(.GlobalAddress, .I64, .I64, NoValue, NoValue, Counter)
    let items   = b.emit(.GlobalAddress, .I64, .I64, NoValue, NoValue, Array0)
    let target  = isUnknown ? b.emit(.Select, .I64, .I64, counter, items, b.compare(.Eq, .I64, 1, b.constant(.I64, 77))) : items
    let step    = b.constant(.I64, 1)
    b.store(.I64, counter, b.binary(.And, .I64, 0, b.constant(.I64, 7)), 0)
    let loop = b.newBlock()
    let more = b.newBlock()
    let done = b.newBlock()
    b.jump(loop)
    b.enter(loop)
    let at    = b.load(.I64, counter, 0)
    let place = b.binary(.Shl, .I64, b.binary(.And, .I64, at, b.constant(.I64, Items - 1)), b.constant(.I64, 3))
    b.branch(b.compare(.LtU, .I64, b.binary(.Add, .I64, b.load(.I64, b.binary(.Add, .I64, items, place), 0), at), b.constant(.I64, 20)), more, done)
    b.enter(more)
    b.store(.I64, b.binary(.Add, .I64, target, isUnknown ? b.constant(.I64, 0) : place), step, 0)
    b.store(.I64, counter, b.binary(.Add, .I64, b.load(.I64, counter, 0), step), 0)
    b.jump(loop)
    b.enter(done)
    b.ret(.I64, b.load(.I64, counter, 0))
}

// The loop does not load the counter, unless a store can change it.
#test
{
    for isUnknown in [false, true]
    {
        var b: IrBuilder
        buildScan(ref b, isUnknown)
        var module = b.module
        optimizeModule(ref module, .Full)
        var loads = 0_u32
        for ref inst in module.functions[0].code
        {
            loads += inst.op == .Load ? 1 : 0
        }

        Swag.require(loads == (isUnknown ? 2 : 1))
    }
}

// Writes a loop that changes the counter at each turn, around another one that reads `count` items.
func buildDraws(b: *IrBuilder, count: u32)
{
    b.module.data.resize(AllData + 16)
    b.module.variables.add(IrVariable{Counter, 9, 8, false})
    b.module.variables.add(IrVariable{Array0, Items * 8 + 1, 8, false})
    discard b.begin("draws", .I64, [.I64, .I64, .I64, .I64])
    let counter = b.emit(.GlobalAddress, .I64, .I64, NoValue, NoValue, Counter)
    let items   = b.emit(.GlobalAddress, .I64, .I64, NoValue, NoValue, Array0)
    let turn    = b.value(.I64)
    let sum     = b.value(.I64)
    let at      = b.value(.I64)
    let loop    = b.newBlock()
    let search  = b.newBlock()
    let found   = b.newBlock()
    let done    = b.newBlock()
    b.copy(turn, b.constant(.I64, 0))
    b.copy(sum, 1)
    b.jump(loop)
    b.enter(loop)
    let old = b.load(.I64, counter, 0)
    let new = b.binary(.Add, .I64, b.binary(.Mul, .I64, old, b.constant(.I64, 0x5851_F42D)), 0)
    b.store(.I64, counter, new, 0)
    b.copy(at, b.binary(.ShrU, .I64, new, b.constant(.I64, 7)))
    b.jump(search)
    b.enter(search)
    for i in count
    {
        let place = b.binary(.Shl, .I64, b.binary(.And, .I64, b.binary(.Mul, .I64, at, b.constant(.I64, i * 2 + 3)), b.constant(.I64, Items - 1)), b.constant(.I64, 3))
        b.copy(sum, b.binary(.Xor, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 31)), b.load(.I64, b.binary(.Add, .I64, items, place), 0)))
    }

    b.copy(at, b.binary(.Add, .I64, at, b.constant(.I64, 1)))
    b.branch(b.compare(.Eq, .I64, b.binary(.And, .I64, b.binary(.Add, .I64, sum, at), b.constant(.I64, 3)), b.constant(.I64, 0)), found, search)
    b.enter(found)
    b.copy(turn, b.binary(.Add, .I64, turn, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, turn, b.constant(.I64, 20)), loop, done)
    b.enter(done)
    b.ret(.I64, sum)
}

// The first turn finds the counter that a load before the loop gives, unless the inner loop needs the registers.
#test
{
    for count in [1_u32, 8]
    {
        var b: IrBuilder
        buildDraws(ref b, count)
        var module = b.module
        discard reusePlaces(ref module)
        Swag.require(verifyModule(ref module).isValid())
        var loads, early: u32
        for ref block, i in module.functions[0].blocks
        {
            for ref inst in module.functions[0].code[block.first until block.first + block.count] where inst.op == .Load
            {
                loads += 1
                early += i == 0 ? 1 : 0
            }
        }

        Swag.require(loads == count + 1 and early == (count == 1 ? 1 : 0))
        let plain = compileVariant(ref b.module, 0)
        let fast  = compileVariant(ref module, 0)
        Swag.require(plain.call(0, 5, 9, 0, 0) == fast.call(0, 5, 9, 0, 0))
    }
}

// Tells what a loop that counts in memory does besides.
enum CountShape
{
    Plain        // It counts before it can end
    Twice        // It counts in two places of the turn
    Several      // Four early returns and the usual exit
    Late         // It can end before it counts
    Read         // Another address can be that of the counter
    Part         // It also writes one byte of the counter
    Neighbor     // It also writes what follows the counter
    Calling      // It calls a function
}

// Builds a loop that advances the counter, stops at a small item, and adds the counter to the sum.
func buildCount(b: *IrBuilder, shape: CountShape)
{
    b.module.data.resize(AllData + 16)
    b.module.variables.add(IrVariable{Counter, 9, 8, false})
    b.module.variables.add(IrVariable{Fields, 33, 8, false})
    b.module.variables.add(IrVariable{Array0, Items * 8 + 1, 8, false})
    discard b.begin("count", .I64, [.I64, .I64, .I64, .I64])
    let isPart  = shape == .Part or shape == .Neighbor
    let counter = b.emit(.GlobalAddress, .I64, .I64, NoValue, NoValue, isPart ? Fields : Counter)
    let items   = b.emit(.GlobalAddress, .I64, .I64, NoValue, NoValue, Array0)
    let unknown = b.emit(.Select, .I64, .I64, counter, items, b.compare(.Eq, .I64, b.binary(.And, .I64, 1, b.constant(.I64, 1)), b.constant(.I64, 1)))
    let one     = b.constant(.I64, 1)
    let sum     = b.value(.I64)
    let loop    = b.newBlock()
    let more    = b.newBlock()
    let done    = b.newBlock()

    func count(b: *IrBuilder, counter, one: u32)
    {
        b.store(.I64, counter, b.binary(.Add, .I64, b.load(.I64, counter, 0), one), 0)
    }

    b.store(.I64, counter, b.binary(.And, .I64, 0, b.constant(.I64, 7)), 0)
    b.copy(sum, one)
    b.jump(loop)
    b.enter(loop)
    if shape != .Late
    {
        count(b, counter, one)
    }

    let at    = b.load(.I64, counter, 0)
    let place = b.binary(.Shl, .I64, b.binary(.And, .I64, at, b.constant(.I64, Items - 1)), b.constant(.I64, 3))
    b.copy(sum, b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 31)), b.load(.I64, b.binary(.Add, .I64, items, place), 0)))
    b.branch(b.compare(.LtU, .I64, at, b.constant(.I64, 40)), more, done)
    b.enter(more)
    if shape == .Twice or shape == .Late
    {
        count(b, counter, one)
    }

    switch shape
    {
    case .Several:
        for i in 4_u64
        {
            let stop = b.newBlock()
            let next = b.newBlock()
            b.branch(b.compare(.Eq, .I64, at, b.constant(.I64, 1 + i)), stop, next)
            b.enter(stop)
            b.ret(.I64, b.load(.I64, counter, 0))
            b.enter(next)
        }

    case .Read:
        b.copy(sum, b.binary(.Xor, .I64, sum, b.load(.I64, unknown, 0)))

    case .Part:
        b.store(.I8, counter, b.constant(.I8, 3), 5)

    case .Neighbor:
        b.store(.I8, counter, b.constant(.I8, 3), 8)

    case .Calling:
        discard b.call(.Call, .Void, 1, [items])

    default:
        break
    }

    b.jump(loop)
    b.enter(done)
    b.ret(.I64, b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 31)), b.load(.I64, counter, 0)))
    discard b.begin("touch", .Void, [.I64])
    b.current().isKept = true
    b.store(.I64, 0, b.constant(.I64, 1), 0)
    b.retVoid()
}

// The counter is only written after the loop, when it always is before the end of the loop and nothing else can tell.
#test
{
    for shape in CountShape
    {
        var b: IrBuilder
        buildCount(ref b, shape)
        let source = ref b.module
        Swag.require(verifyModule(source).isValid(), verifyModule(source).message)
        let isSunk = shape == .Several or shape == .Plain or shape == .Twice or shape == .Neighbor
        var module = deref source
        Swag.require(sinkStores(ref module) == isSunk, Format.toString("%", shape).toString())
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        var best = deref source
        optimizeModule(ref best, .Full)
        let plain = compileVariant(source, 0)
        let after = compileVariant(ref module, 0)
        let fast  = compileVariant(ref best, 0)
        for i in 4_u64
        {
            let wanted = plain.call(0, i, i, 0, 0)
            Swag.require(after.call(0, i, i, 0, 0) == wanted, Format.toString("% %", shape, i).toString())
            Swag.require(fast.call(0, i, i, 0, 0) == wanted, Format.toString("% %", shape, i).toString())
        }
    }
}

// Tells where a loop writes next to what it keeps.
enum BesideShape
{
    After      // At an index without a sign, from the next integer
    Same       // The same, from the integer itself
    Signed     // After it when the index is not negative
}

// Writes `for turn in count { sum = sum * 31 + items[2]; items[2] = sum; items[3 + (sum & 15)] = turn }`.
func buildBeside(b: *IrBuilder, shape: BesideShape)
{
    b.module.data.resize(AllData + 16)
    b.module.variables.add(IrVariable{Array0, Items * 8 + 1, 8, false})
    discard b.begin("beside", .I64, [.I64, .I64, .I64, .I64])
    let items = b.emit(.GlobalAddress, .I64, .I64, NoValue, NoValue, Array0)
    let turn  = b.value(.I64)
    let sum   = b.value(.I64)
    let loop  = b.newBlock()
    let done  = b.newBlock()
    b.copy(turn, b.constant(.I64, 0))
    b.copy(sum, 0)
    b.jump(loop)
    b.enter(loop)
    b.copy(sum, b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 31)), b.load(.I64, items, 16)))
    b.store(.I64, items, sum, 16)
    let small = b.unary(.Truncate, .I32, b.binary(.And, .I64, sum, b.constant(.I64, 15)))
    let index = b.unary(shape == .Signed ? .ExtendS : .ExtendU, .I64, small)
    let from  = b.binary(.Add, .I64, b.binary(.Shl, .I64, index, b.constant(.I64, 3)), b.constant(.I64, shape == .Same ? 16 : 24))
    b.store(.I64, b.binary(.Add, .I64, items, from), turn, 0)
    b.copy(turn, b.binary(.Add, .I64, turn, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, turn, b.constant(.I64, 40)), loop, done)
    b.enter(done)
    b.ret(.I64, b.binary(.Xor, .I64, sum, b.load(.I64, items, 16)))
}

// A write past an integer lets the loop keep it, when nothing can lead the index back to it.
#test
{
    for shape in BesideShape
    {
        var b: IrBuilder
        buildBeside(ref b, shape)
        var module = b.module
        discard reusePlaces(ref module)
        Swag.require(verifyModule(ref module).isValid())
        var loads = 0_u32
        let block = module.functions[0].blocks[1]
        for ref inst in module.functions[0].code[block.first until block.first + block.count] where inst.op == .Load
        {
            loads += 1
        }

        Swag.require(loads == (shape == .After ? 0 : 1), Format.toString("%", shape).toString())
        let plain = compileVariant(ref b.module, 0)
        let fast  = compileVariant(ref module, 0)
        Swag.require(plain.call(0, 5, 9, 0, 0) == fast.call(0, 5, 9, 0, 0))
    }
}

// Writes a loop whose turns change `count` integers of the array.
func buildCrowd(b: *IrBuilder, type: IrType, count: u32)
{
    b.module.data.resize(AllData + 16)
    b.module.variables.add(IrVariable{Array0, Items * 8 + 1, 8, false})
    discard b.begin("crowd", .I64, [.I64, .I64, .I64, .I64])
    let items = b.emit(.GlobalAddress, .I64, .I64, NoValue, NoValue, Array0)
    let turn  = b.value(.I64)
    let loop  = b.newBlock()
    let next  = b.newBlock()
    let done  = b.newBlock()
    b.copy(turn, b.constant(.I64, 0))
    b.jump(loop)
    b.enter(loop)
    let step = type == .I64 ? b.constant(.I64, 3) : b.constant(.F64, 0x3FF8_0000_0000_0000)
    for i in cast(u64, count)
    {
        b.store(type, items, b.binary(type == .I64 ? .Add : .AddF, type, b.load(type, items, i * 8), step), i * 8)
    }

    b.jump(next)
    b.enter(next)
    b.copy(turn, b.binary(.Add, .I64, turn, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, turn, 1), loop, done)
    b.enter(done)
    b.ret(.I64, b.load(.I64, items, cast(u64, count) * 8 - 8))
}

// A turn gives to the next one what the registers can hold.
#test
{
    for type in [IrType.I64, .F64]
    {
        for count in [6_u32, 14, 15, 30]
        {
            var b: IrBuilder
            buildCrowd(ref b, type, count)
            var module = b.module
            discard reusePlaces(ref module)
            Swag.require(verifyModule(ref module).isValid())
            var loads = 0_u32
            let block = module.functions[0].blocks[1]
            for ref inst in module.functions[0].code[block.first until block.first + block.count] where inst.op == .Load
            {
                loads += 1
            }

            Swag.require(loads == (count > 14 ? count : 0), Format.toString("% %", type, count).toString())
        }
    }
}

// A fixed field can stay in a register when a byte counter only advances beyond it.
// Include a single byte of overlap and a counter that walks back into the field.
#test
{
    for start in [16_u64, 15, 8, 24]
    {
        var b: IrBuilder
        discard b.begin("moving", .I64, [.I64, .I64, .I64, .I64])
        let slot = b.emit(.SlotAddress, .I64, .I64, b.slot(64), NoValue)
        b.raw(.MemZero, .Void, NoValue, slot, NoValue, 64)
        b.store(.I64, slot, 0, 8)
        let index  = b.value(.I64)
        let offset = b.value(.I64)
        let total  = b.value(.I64)
        let loop   = b.newBlock()
        let next   = b.newBlock()
        let done   = b.newBlock()
        b.copy(total, 1)
        b.copy(index, b.constant(.I64, 0))
        b.copy(offset, b.constant(.I64, start))
        let step = b.constant(.I64, start == 24 ? 0 - #wrap 8_u64 : 8)
        let one  = b.constant(.I64, 1)
        let end  = b.constant(.I64, 4)
        b.jump(loop)
        b.enter(loop)
        let address = b.binary(.Add, .I64, slot, offset)
        b.copy(total, b.binary(.Add, .I64, total, b.load(.I64, slot, 8)))
        b.jump(next)
        b.enter(next)
        b.store(.I64, address, 2, 0)
        b.raw(.Add, .I64, index, index, one, 0)
        b.raw(.Add, .I64, offset, offset, step, 0)
        b.branch(b.compare(.LtU, .I64, index, end), loop, done)
        b.enter(done)
        b.ret(.I64, total)

        var module   = b.module
        let function = ref module.functions[0]
        var graph: FlowGraph
        graph.build(function)
        graph.findLoops()
        var keeper: PlaceKeeper
        var places: Array!{KeptPlace}
        Swag.require(keeper.run(function, places.toSlice(), ref graph) == (start == 16))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(checkModule(ref module, ref b.module))
    }
}

// The index may change between the two reads. The computed address
// still names the same byte unless an intervening store can change it.
#test
{
    enum Write
    {
        Other
        Same
        Unknown
    }

    for kind in Write
    {
        var module: IrModule
        module.data.resize(128)
        var b     = IrWriter.start(ref module, "read", .I8, [.I64, .I64])
        let first = b.op(.GlobalAddress, .I64, imm: 16)
        let other = b.op(.GlobalAddress, .I64, imm: 96)
        let index = b.value(.I64)
        b.copy(index, 0)
        let address = b.op(.Add, .I64, first, index)
        let byte    = b.op(.Load, .I8, address)
        let side    = b.addBlock()
        let join    = b.addBlock()
        b.branch(b.op(.Eq, .I8, byte, b.integer(.I8, 0)), side, join)
        b.begin(side)
        b.copy(index, b.integer(.I64, 1))
        b.store(.I8, kind == .Other ? other : kind == .Same ? first : 1_u32, b.integer(.I8, 7))
        b.jump(join)
        b.begin(join)
        b.ret(b.op(.Load, .I8, address))
        Swag.require(checkModule(ref module))
        var graph: FlowGraph
        let f = ref module.functions[0]
        graph.build(f)
        graph.findLoops()
        var reuser: PlaceReuser
        let changed = reuser.run(f, [KeptPlace{16, 64}, {96, 8}], ref graph)
        Swag.require(changed == (kind == .Other), Format.toString("%", kind).toString())
        Swag.require(checkModule(ref module))
    }
}

// A load after two paths meet can use the loop index only if neither path changed it.
#test
{
    for changes in [false, true]
    {
        var module: IrModule
        module.data.resize(128)
        for i in 64
        {
            module.data[i + 16] = cast(u8, i + 1)
        }

        var b     = IrWriter.start(ref module, "read", .I64, [.I64, .I64, .I64, .I64])
        let first = b.op(.GlobalAddress, .I64, imm: 16)
        let index = b.value(.I64)
        let total = b.value(.I64)
        let zero  = b.integer(.I64, 0)
        let one   = b.integer(.I64, 1)
        let loop  = b.addBlock()
        let side  = b.addBlock()
        let join  = b.addBlock()
        let done  = b.addBlock()
        b.copy(index, zero)
        b.copy(total, zero)
        b.jump(loop)
        b.begin(loop)
        let address = b.op(.Add, .I64, first, index)
        b.branch(b.op(.Eq, .I64, b.op(.And, .I64, index, one), zero), side, join)
        b.begin(side)
        if changes
        {
            b.copy(index, b.op(.Add, .I64, index, one))
        }
        else
        {
            b.copy(total, b.op(.Add, .I64, total, one))
        }

        b.jump(join)
        b.begin(join)
        let byte = b.op(.Load, .I8, address)
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendU, .I64, byte)))
        b.copy(index, b.op(.Add, .I64, index, one))
        b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 32)), loop, done)
        b.begin(done)
        b.ret(total)
        Swag.require(checkModule(ref module))
        var body: X64.Body
        body.isFixed = true
        body.build(ref module, 0)
        var indexed = false
        for inst in body.insts where inst.op == .Load
        {
            indexed = indexed or body.addresses[inst.c].index != NoValue
        }

        Swag.require(indexed != changes, Format.toString("changed %", changes).toString())
    }
}

// Two paths enter the same lookup. One has already read the element
// before it copied its index. The other reads it through the cursor.
#test
{
    enum Change
    {
        None
        Store
        Index
        Offset
    }

    for change in Change
    {
        var module: IrModule
        module.data.resize(128)
        for i in 64
        {
            module.data[i + 16] = cast(u8, i)
        }

        var b       = IrWriter.start(ref module, "lookup", .I8, [.I64])
        let first   = b.op(.GlobalAddress, .I64, imm: 16)
        let source  = b.op(.And, .I64, 0, b.integer(.I64, 15))
        let cursor  = b.value(.I64)
        let address = b.op(.Add, .I64, first, source)
        let initial = b.op(.Load, .I8, address, imm: change == .Offset ? 1 : 0)
        let copy    = b.addBlock()
        let read    = b.addBlock()
        let join    = b.addBlock()
        b.branch(b.op(.LtU, .I8, initial, b.integer(.I8, 8)), copy, read)
        b.begin(copy)
        if change == .Store
        {
            b.store(.I8, address, b.integer(.I8, 7))
        }

        b.copy(cursor, source)
        if change == .Index
        {
            b.copy(cursor, b.integer(.I64, 3))
        }

        b.jump(join)
        b.begin(read)
        b.copy(cursor, b.integer(.I64, 20))
        discard b.op(.Load, .I8, b.op(.Add, .I64, first, cursor))
        b.jump(join)
        b.begin(join)
        b.ret(b.op(.Load, .I8, b.op(.Add, .I64, first, cursor)))
        var original = module
        var graph: FlowGraph
        let f        = ref module.functions[0]
        graph.build(f)
        graph.findLoops()
        var reuser: PlaceReuser
        let changed = reuser.run(f, [KeptPlace{16, 64}], ref graph)
        Swag.require(changed == (change == .None), Format.toString("%", change).toString())
        Swag.require(checkModule(ref module, ref original))
    }
}
