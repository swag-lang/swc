#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const Room = 256_u32     // Elements that the loop reads, then those that it writes

// Writes functions with a loop whose test reads a number that is a constant away from the counter.
//
// `while i + 8 < n` is such a loop.
func writeCounter(b: *IrBuilder, seed: u64)
{
    const Starts: [6] u64  = [0, 5, 0x7FFF_FFF0, 0xFFFF_FFF0, 0x7FFF_FFFF_FFFF_FFF0, 0xFFFF_FFFF_FFFF_FFF0]
    const Shifts: [7] u64  = [1, 8, 20, 0xFFFF_FFFF_FFFF_FFFC, 0x7FFF_FFFF_FFFF_FFF0, 0xFFFF_FFF0, 0x7FFF_FFFF]
    const Tests:  [3] IrOp = [.LtU, .LtS, .Ne]
    var dice  = IrDice{seed}
    let type  = dice.below(3) == 0 ? IrType.I32 : .I64
    let start = Starts[dice.below(6)]
    let shift = Shifts[dice.below(7)]
    let op    = Tests[dice.below(3)]
    let turns = 1 + cast(u64, dice.below(100))
    let limit = start + #wrap shift + #wrap turns - #wrap (op == .Ne ? 0_u64 : cast(u64, dice.below(4)) * 2)
    discard b.begin("counters", .I64, [.I64, .I64, .I64, .I64])
    let slot = b.slot(2 * Room * 4)
    let base = b.emit(.SlotAddress, .I64, .I64, slot, NoValue, 0)
    let fill = b.value(.I64)
    b.copy(fill, b.constant(.I64, 0))
    let filling = b.newBlock()
    let filled  = b.newBlock()
    b.jump(filling)
    b.enter(filling)
    let mix = b.binary(.Mul, .I64, b.binary(.Add, .I64, fill, 0), b.constant(.I64, 0x9E37_79B9_7F4A_7C15))
    b.store(.I64, b.binary(.Add, .I64, base, fill), mix)
    b.copy(fill, b.binary(.Add, .I64, fill, b.constant(.I64, 8)))
    b.branch(b.compare(.LtU, .I64, fill, b.constant(.I64, 2 * Room * 4)), filling, filled)
    b.enter(filled)

    // The counter and the limit are constants, or not known.
    let zero    = b.binary(.And, type, type == .I64 ? 1_u32 : b.unary(.Truncate, .I32, 1), b.constant(type, 0))
    let isKnown = dice.below(2) == 0
    let index   = b.value(type)
    let place   = b.value(.I64)
    let first   = b.constant(type, start)
    let last    = b.constant(type, limit)
    let end     = isKnown ? last : b.binary(.Add, type, last, zero)
    b.copy(index, isKnown ? first : b.binary(.Add, type, first, zero))
    b.copy(place, base)
    let loop = b.newBlock()
    let done = b.newBlock()
    b.jump(loop)
    b.enter(loop)

    // The next value can come before the last read of the counter, and what the test reads too.
    let one     = b.constant(type, 1)
    let form    = dice.below(4)
    let earlier = form == 3 ? b.binary(.Add, type, index, one) : NoValue
    let early   = form == 3 ? b.binary(.Add, type, earlier, b.constant(type, shift)) : NoValue
    let left    = b.load(.I32, place)
    let right   = b.load(.I32, place, 12)
    let other   = form != 3 and dice.below(3) ? right : type == .I32 ? index : b.unary(.Truncate, .I32, index)
    let sum     = b.binary(.Add, .I32, b.binary(.Xor, .I32, left, other), right)
    b.store(.I32, place, sum, Room * 4)
    b.copy(place, b.binary(.Add, .I64, place, b.constant(.I64, 4)))

    // The test reads the counter before or after it grows.
    let before = b.binary(.Add, type, index, b.constant(type, shift + #wrap 1))
    let next   = form == 3 ? earlier : b.binary(.Add, type, index, one)
    let far    = form == 3 ? early : b.binary(.Add, type, next, b.constant(type, shift))
    b.copy(index, next)
    let after = b.binary(.Add, type, index, b.constant(type, shift))
    b.branch(b.compare(op, type, form == 0 ? before : form != 2 ? far : after, end), loop, done)
    b.enter(done)
    let at    = b.value(.I64)
    let total = b.value(.I64)
    b.copy(at, b.constant(.I64, 0))
    b.copy(total, type == .I64 ? index : b.unary(.ExtendU, .I64, index))
    let adding = b.newBlock()
    let added  = b.newBlock()
    b.jump(adding)
    b.enter(adding)
    let word = b.load(.I64, b.binary(.Add, .I64, base, at))
    b.copy(total, b.binary(.Add, .I64, b.binary(.Mul, .I64, total, b.constant(.I64, 31)), word))
    b.copy(at, b.binary(.Add, .I64, at, b.constant(.I64, 8)))
    b.branch(b.compare(.LtU, .I64, at, b.constant(.I64, 2 * Room * 4)), adding, added)
    b.enter(added)
    b.ret(.I64, total)
}

// The loops make the same number of turns with vectors, wherever the numbers start again at zero.
#test
{
    var vectors = 0_u64
    for seed in seedCount(300)
    {
        var b: IrBuilder
        writeCounter(ref b, seed)
        let source = ref b.module
        let check  = verifyModule(source)
        if not check.isValid()
        {
            Console.println(check.message)
            Swag.require(false)
        }

        // The numbers that nothing reads would stop the vectors.
        var module = deref source
        optimizeModule(ref module, .Full)
        var body: X64.Body
        body.build(ref module, 0)
        vectors += body.vectorLoops.count
        if not checkModule(ref module, source)
        {
            Console.println("seed ", seed)
            Swag.require(false)
        }
    }

    Swag.require(vectors > 100)
}
