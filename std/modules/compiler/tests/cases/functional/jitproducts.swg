#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Factors of the products: what an address can scale, what is near a power of two, and others.
const Factors: [32] s64 = [3, 5, 6, 7, 9, 10, 12, 15, 17, 18, 20, 24, 31, 33, 36, 40, 63, 65, 72, 80, 96, 127, 129, 144, 1023, 1025, 0x3FFF_FFFF, 0x4000_0001, 0x7FFF_FFFF, -1, -3, 11]

const PlaceCount = 512_u64

// Returns the index of a function that computes with many products, and reads memory at places that they give.
func addProducts(module: *IrModule, dice: *IrDice)->u32
{
    var b     = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
    let slot  = b.op(.SlotAddress, .I64, b.slot(cast(u32, PlaceCount * 8 + 1024), 16))
    let fill  = b.value(.I64)
    let hash  = b.value(.I64)
    let first = b.addBlock()
    let head  = b.addBlock()
    let done  = b.addBlock()
    let turn  = b.value(.I64)
    b.copy(fill, b.integer(.I64, 0))
    b.jump(first)
    b.begin(first)
    b.store(.I64, b.op(.Add, .I64, slot, fill), b.op(.Mul, .I64, b.op(.Add, .I64, fill, 1), b.integer(.I64, 0x1E37_79B9_7F4A_7C15)))
    b.copy(fill, b.op(.Add, .I64, fill, b.integer(.I64, 8)))
    let ready = b.addBlock()
    b.branch(b.op(.LtU, .I64, fill, b.integer(.I64, PlaceCount * 8 + 1024)), first, ready)
    b.begin(ready)

    // The memory is not at a place that the compiler knows.
    let base = b.value(.I64)
    let far  = b.addBlock()
    b.copy(base, slot)
    b.copy(hash, 2)
    b.copy(turn, b.integer(.I64, 0))
    b.branch(b.op(.Truncate, .I8, b.op(.And, .I64, 3, b.integer(.I64, 1))), far, head)
    b.begin(far)
    b.copy(base, b.op(.Add, .I64, slot, b.integer(.I64, 16)))
    b.jump(head)
    b.begin(head)
    for _ in 2 + dice.below(5)
    {
        let factor = dice.pick(Factors)
        switch dice.below(5)
        {
        case 0:
            b.copy(hash, b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, factor)), turn))

        case 1:
            let short   = b.op(.Truncate, .I32, hash)
            let product = b.op(.Mul, .I32, short, b.integer(.I32, factor))
            b.copy(hash, b.op(.Xor, .I64, hash, b.op(.ExtendU, .I64, product)))

        case 2:

            // A sum of a product and of another value.
            let index   = b.op(.And, .I64, hash, b.integer(.I64, 1023))
            let product = b.op(.Mul, .I64, index, b.integer(.I64, factor))
            let sum     = b.op(.Add, .I64, b.op(.Add, .I64, dice.chance(50) ? product : turn, dice.chance(50) ? turn : product), b.integer(.I64, -48))
            b.copy(hash, b.op(.Xor, .I64, b.op(.Add, .I64, hash, sum), dice.chance(20) ? product : 0))

        case 3:

            // Two terms that depend on small products.
            const Sizes: [3] s64 = [12, 20, 36]
            let product = b.op(.Mul, .I64, b.op(.And, .I64, hash, b.integer(.I64, 15)), b.integer(.I64, dice.pick(Sizes)))
            let other   = dice.chance(30) ? product : dice.chance(50) ? turn : b.op(.Mul, .I64, turn, b.integer(.I64, dice.pick(Sizes)))
            let scaled  = b.op(.Shl, .I64, dice.chance(50) ? product : other, b.integer(.I64, dice.below(4)))
            let sum     = b.op(.Add, .I64, dice.chance(50) ? product : other, dice.chance(70) ? scaled : other)
            b.copy(hash, b.op(.Xor, .I64, hash, b.op(.Load, .I64, b.op(.Add, .I64, sum, dice.chance(50) ? slot : base))))
            b.copy(hash, b.op(.Add, .I64, hash, b.op(.Add, .I64, sum, b.integer(.I64, 5))))

        default:

            // An element of an array of structures.
            let size    = factor < 3 or factor > 144 ? 36_s64 : factor
            let limit   = 1_u64 << (63 - Math.leadingZeros(PlaceCount * 8 / cast(u64, size)))
            let index   = b.op(.And, .I64, hash, b.integer(.I64, limit - 1))
            let product = b.op(.Mul, .I64, index, b.integer(.I64, size))
            var item    = b.op(.Add, .I64, base, product)
            if dice.chance(40)
            {
                item = b.op(.Add, .I64, item, b.integer(.I64, 8 * dice.below(16)))
            }

            b.copy(hash, b.op(.Xor, .I64, hash, b.op(.Load, .I64, item)))
            if dice.chance(20)
            {
                b.copy(hash, b.op(.Add, .I64, hash, product))
            }

            if dice.chance(20)
            {
                b.store(.I32, item, b.op(.Truncate, .I32, hash))
            }
        }
    }

    b.copy(turn, b.op(.Add, .I64, turn, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, turn, b.integer(.I64, 9)), head, done)
    b.begin(done)
    b.ret(b.op(.Xor, .I64, hash, b.op(.Mul, .I64, 0, b.integer(.I64, dice.pick(Factors)))))
    return b.index
}

// The products by constants are right, whatever they are used for.
#test
{
    for seed in seedCount(400)
    {
        var module: IrModule
        var dice = IrDice{seed}
        discard addProducts(ref module, ref dice)
        let source = module
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        Swag.require(checkModule(ref module), Format.toString("seed %", seed).toString())
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), Format.toString("optimized seed %", seed).toString())
    }
}

// Returns the largest scale of the addresses of a function that reads an element of an array, and the factor that is left of its product.
func scaleOf(size: u64, isShared: bool)->struct {scale: u8, rest: u64}
{
    var module: IrModule
    var b       = IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64])
    let product = b.op(.Mul, .I64, 1, b.integer(.I64, size))
    let left    = b.op(.Load, .I64, b.op(.Add, .I64, 0, product))
    b.ret(isShared ? b.op(.Xor, .I64, left, product) : left)
    var body: X64.Body
    body.build(ref module, 0)
    var scale = 0_u8
    for address in body.addresses
    {
        scale = Math.max(scale, address.scale)
    }

    return {scale, body.definition(product).imm}
}

// An address does a part of the product that only it reads.
#test
{
    for scale, i in [cast(u8, 1), 2, 3]
    {
        for small in [3_u64, 5, 9]
        {
            let size  = small << scale
            let found = scaleOf(size, false)
            Swag.require(found.scale == scale and found.rest == small, Format.toString("% %", size, i).toString())
            Swag.require(scaleOf(size, true).rest == size)
        }
    }

    // Powers of two leave a shift count instead of a factor.
    let doubled = scaleOf(16, false)
    Swag.require(doubled.scale == 3 and doubled.rest == 1)
    Swag.require(scaleOf(16, true).rest == 4)
    Swag.require(scaleOf(48 * 3, false).rest == 144 and scaleOf(28, false).rest == 28)
}
