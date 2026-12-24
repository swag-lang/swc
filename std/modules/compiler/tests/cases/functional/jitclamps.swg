#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const Room = 1024_u32     // Bytes that the loop reads, then those that it writes

// Writes functions whose loop gives a value to a new variable on each side of a condition.
//
// `x = v < low ? low : v > high ? high : v`, written with jumps, is such a loop.
func writeClamp(b: *IrBuilder, seed: u64)
{
    const Types: [4] IrType = [.I8, .I16, .I32, .F32]
    var dice = IrDice{seed}
    let type = Types[dice.below(4)]
    let size = X64.sizeLog2(type)
    let less = type == .F32 ? IrOp.LtF : dice.below(2) == 0 ? .LtU : .LtS
    discard b.begin("clamps", .I64, [.I64, .I64, .I64, .I64])
    let slot = b.slot(2 * Room)
    let base = b.emit(.SlotAddress, .I64, .I64, slot, NoValue, 0)
    let fill = b.value(.I64)
    b.copy(fill, b.constant(.I64, 0))
    let filling = b.newBlock()
    let filled  = b.newBlock()
    b.jump(filling)
    b.enter(filling)
    let mix = b.binary(.Mul, .I64, b.binary(.Add, .I64, fill, 0), b.constant(.I64, 0x9E37_79B9_7F4A_7C15))
    b.store(.I64, b.binary(.Add, .I64, base, fill), b.binary(.Xor, .I64, mix, b.binary(.ShrU, .I64, mix, b.constant(.I64, 29))))
    b.copy(fill, b.binary(.Add, .I64, fill, b.constant(.I64, 8)))
    b.branch(b.compare(.LtU, .I64, fill, b.constant(.I64, 2 * Room)), filling, filled)
    b.enter(filled)

    let low   = b.load(type, base, 16)
    let high  = b.load(type, base, 40)
    let index = b.value(.I64)
    b.copy(index, b.constant(.I64, 0))
    let loop = b.newBlock()
    let yes  = b.newBlock()
    let no   = b.newBlock()
    let end  = b.newBlock()
    let done = b.newBlock()
    b.jump(loop)
    b.enter(loop)
    let place  = b.binary(.Add, .I64, base, b.binary(.Shl, .I64, index, b.constant(.I64, size)))
    let source = b.load(type, place)
    let chosen = b.value(type)
    b.branch(b.compare(less, type, source, low), yes, no)
    for side in [yes, no]
    {
        b.enter(side)
        switch dice.below(3)
        {
        case 0: b.copy(chosen, side == yes ? low : source)
        case 1: b.copy(chosen, b.emit(.Select, type, type, source, high, b.compare(less, type, high, source)))
        case 2: b.copy(chosen, b.binary(type == .F32 ? .MulF : .Xor, type, source, high))
        }

        b.jump(end)
    }

    // The value is read once, or twice.
    b.enter(end)
    let result = dice.below(2) == 0 ? chosen : b.binary(type == .F32 ? .AddF : .Add, type, chosen, chosen)
    b.store(type, place, result, Room)
    b.copy(index, b.binary(.Add, .I64, index, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, index, b.constant(.I64, cast(u64, Room >> size) - dice.below(20))), loop, done)
    b.enter(done)
    let at  = b.value(.I64)
    let sum = b.value(.I64)
    b.copy(at, b.constant(.I64, 0))
    b.copy(sum, at)
    let adding = b.newBlock()
    let added  = b.newBlock()
    b.jump(adding)
    b.enter(adding)
    let word = b.load(.I64, b.binary(.Add, .I64, base, at), Room)
    b.copy(sum, b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 31)), word))
    b.copy(at, b.binary(.Add, .I64, at, b.constant(.I64, 8)))
    b.branch(b.compare(.LtU, .I64, at, b.constant(.I64, Room)), adding, added)
    b.enter(added)
    b.ret(.I64, sum)
}

// What the variable held before plays no part, so vectors choose between the two sides.
#test
{
    var vectors = 0_u64
    var count   = 0_u64
    for seed in seedCount(200)
    {
        var b: IrBuilder
        writeClamp(ref b, seed)
        let source = ref b.module
        let check  = verifyModule(source)
        if not check.isValid()
        {
            Console.println(check.message)
            Swag.require(false)
        }

        var body: X64.Body
        body.build(source, 0)
        vectors += body.vectorLoops.count
        count   += 1
        if not checkModule(source)
        {
            Console.println("seed ", seed)
            Swag.require(false)
        }
    }

    Swag.require(vectors == count)
}
