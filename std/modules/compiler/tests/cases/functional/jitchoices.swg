#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const Size = 1024_u32     // Bytes that the loop reads, then those that it writes

// Writes functions whose loop gives other values to a few variables on each side of a condition.
struct ChoiceWriter
{
    b:         IrBuilder
    dice:      IrDice
    type:      IrType
    loads:     [3] u32
    variables: [3] u32
}

impl ChoiceWriter
{
    // Returns something that the turn has loaded, or a variable.
    mtd source()->u32 => .dice.below(3) ? .loads[.dice.below(3)] : .variables[.dice.below(3)]

    mtd change()
    {
        let variable = .variables[.dice.below(3)]
        let isCopy   = .dice.below(4) != 0
        .b.copy(variable, isCopy ? .source() : .b.binary(.dice.below(2) ? .Add : .Xor, .type, .source(), .source()))
    }

    // Goes one way or the other, and changes variables there. Those of `fresh` have no value yet.
    mtd choose(fresh: u32)
    {
        let test = .b.compare(.dice.below(2) ? .LtU : .LtS, .type, .loads[.dice.below(3)], fresh ? .loads[.dice.below(3)] : .source())
        let yes  = .b.newBlock()
        let no   = .b.newBlock()
        let end  = .b.newBlock()
        .b.branch(test, yes, no)
        for side in [yes, no]
        {
            .b.enter(side)
            for variable, i in .variables where fresh & 1_u32 << i
            {
                .b.copy(variable, .loads[.dice.below(3)])
            }

            for _ in .dice.below(4)
            {
                .change()
            }

            .b.jump(end)
        }

        .b.enter(end)
    }

    mtd start(counter: u32, first: u64)->struct {head: u32, done: u32}
    {
        let head = .b.newBlock()
        let done = .b.newBlock()
        .b.copy(counter, .b.constant(.I64, first))
        .b.jump(head)
        .b.enter(head)
        return {head, done}
    }

    mtd end(counter: u32, step, limit: u64, head, done: u32)
    {
        .b.copy(counter, .b.binary(.Add, .I64, counter, .b.constant(.I64, step)))
        .b.branch(.b.compare(.LtU, .I64, counter, .b.constant(.I64, limit)), head, done)
        .b.enter(done)
    }

    mtd write(seed: u64)
    {
        const Types: [3] IrType = [.I8, .I16, .I32]
        .dice = IrDice{seed}
        .type = Types[.dice.below(3)]
        let size = X64.sizeLog2(.type)
        discard .b.begin("choices", .I64, [.I64, .I64, .I64, .I64])
        let slot = .b.slot(2 * Size + 64)
        let base = .b.emit(.SlotAddress, .I64, .I64, slot, NoValue, 0)
        let fill = .b.value(.I64)
        var loop = .start(fill, 0)
        let mix  = .b.binary(.Mul, .I64, .b.binary(.Add, .I64, fill, 0), .b.constant(.I64, 0x9E37_79B9_7F4A_7C15))
        .b.store(.I64, .b.binary(.Add, .I64, base, fill), .b.binary(.Xor, .I64, mix, .b.binary(.ShrU, .I64, mix, .b.constant(.I64, 29))))
        .end(fill, 8, 2 * Size + 64, loop.head, loop.done)

        let index = .b.value(.I64)
        for ref variable in .variables
        {
            deref variable = .b.value(.type)
        }

        loop = .start(index, 0)
        let place = .b.binary(.Add, .I64, base, .b.binary(.Shl, .I64, index, .b.constant(.I64, size)))
        for ref load, i in .loads
        {
            deref load = .b.load(.type, place, cast(u64, i) << size)
        }

        let fresh = .dice.below(8)
        for variable, i in .variables where not (fresh & 1_u32 << i)
        {
            .b.copy(variable, .loads[.dice.below(3)])
        }

        .choose(fresh)
        if .dice.below(2)
        {
            .choose(0)
        }

        var result = .b.binary(.Add, .type, .variables[0], .b.binary(.Shl, .type, .variables[1], .b.constant(.type, 1)))
        result = .b.binary(.Xor, .type, result, .b.binary(.Shl, .type, .variables[2], .b.constant(.type, 2)))
        .b.store(.type, place, result, Size + 32)
        .end(index, 1, cast(u64, Size >> size) - .dice.below(3), loop.head, loop.done)

        let at  = .b.value(.I64)
        let sum = .b.value(.I64)
        .b.copy(sum, .b.constant(.I64, 0))
        loop = .start(at, 0)
        let word = .b.load(.I64, .b.binary(.Add, .I64, base, at), Size + 32)
        .b.copy(sum, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, sum, .b.constant(.I64, 31)), word))
        .end(at, 8, Size, loop.head, loop.done)
        .b.ret(.I64, sum)
    }
}

// Vectors make each choice like the two sides of the condition, whatever the order of the copies.
#test
{
    var vectors = 0_u64
    for seed in seedCount(300)
    {
        var writer: ChoiceWriter
        writer.write(seed)
        let source = ref writer.b.module
        let check  = verifyModule(source)
        if not check.isValid()
        {
            Console.println(check.message)
            Swag.require(false)
        }

        vectors += countVectorLoops(source)
        if not checkModule(source)
        {
            Console.println("seed ", seed)
            Swag.require(false)
        }
    }

    Swag.require(vectors > 50)
}
