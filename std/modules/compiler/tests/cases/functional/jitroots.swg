#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results
#global #[Swag.StrictSafety]

using Core

// Writes square roots and divisions in one block, between loads, stores and operations that read some of them.
struct RootWriter
{
    dice:   IrDice
    b:      IrWriter
    floats: Array!{u32}
    places: [2] u32     // The same bytes in the two of them, or not
}

impl RootWriter
{
    mtd number()->u32
    {
        let recent = Math.min(.floats.count, 6)
        return .dice.chance(70) ? .floats[.floats.count - 1 - .dice.below(recent)] : .floats[.dice.below(.floats.count)]
    }

    mtd write(module: *IrModule)
    {
        .b = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
        let b    = ref .b
        let slot = b.op(.SlotAddress, .I64, b.slot(64))
        .places = [slot, b.op(.Add, .I64, slot, b.op(.And, .I64, 0, b.integer(.I64, 24)))]
        for i in 8
        {
            let bits   = b.op(.And, .I64, b.op(.Mul, .I64, i & 3, b.integer(.I64, i * 77 + 5)), b.integer(.I64, 1023))
            let number = b.op(.AddF, .F64, b.op(.IntToFloatU, .F64, bits), b.float(1.5))
            b.store(.F64, slot, number, i * 8)
            .floats.add(number)
        }

        for _ in 14 + .dice.below(20)
        {
            const Ops: [3] IrOp = [.AddF, .SubF, .MulF]
            let kind   = .dice.below(12)
            let place  = .places[.dice.below(2)]
            let offset = cast(u64, .dice.below(4)) * 8
            switch kind
            {
            case 0, 1:    .floats.add(b.op(.SqrtF, .F64, .number()))
            case 2, 3, 4: .floats.add(b.op(.DivF, .F64, .number(), .number()))
            case 5, 6, 7: .floats.add(b.op(.dice.pick(Ops), .F64, .number(), .number()))
            case 8, 9:    b.store(.F64, place, .number(), offset)
            default:      .floats.add(b.op(.Load, .F64, place, 0, offset))
            }
        }

        // The bits of each one count, whatever number it is.
        let sum = b.value(.I64)
        b.copy(sum, b.integer(.I64, 7))
        for value in .floats
        {
            .mix(sum, value)
        }

        for i in 8
        {
            .mix(sum, b.op(.Load, .F64, slot, 0, i * 8))
        }

        b.ret(sum)
    }

    // The sign of what is not a number is not defined.
    mtd mix(sum, value: u32)
    {
        let b    = ref .b
        let bits = b.op(.Select, .I64, b.op(.BitCast, .I64, value), b.integer(.I64, 3), imm: b.op(.EqF, .F64, value, value))
        b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), bits))
    }
}

// Returns how many operations on two roots or two quotients the first function has.
func countPairs(module: *const IrModule)->u32
{
    let body = bodyOf(module)
    var count = 0_u32
    for ref inst in body.insts where inst.op == .Packed
    {
        let op = vectorOpOf(cast(u32, inst.imm))
        count += op == .Sqrt or op == .Div ? 1 : 0
    }

    return count
}

// Two at once give the same bits, whatever is written between them.
#test
{
    let seeds = seedCount(300)
    var pairs = 0_u32
    for seed in seeds
    {
        var module: IrModule
        var writer = RootWriter{dice: IrDice{seed}, b: IrWriter{ref module, 0, 0}, places: [0, 0]}
        writer.write(ref module)
        requireValid(ref module)
        requireRight(ref module, seed)
        pairs += countPairs(ref module)
    }

    Swag.require(pairs > seeds / 2, Format.toString("only % pairs", pairs).toString())
}

// Tells what is between two forces.
enum ForceShape
{
    Apart       // Something else is written
    Over        // The write can be on what the second one reads
    Chained     // The second one needs the first one
}

// Writes `1 / (x * sqrt(x))` for two places, and what is between.
func addForces(module: *IrModule, shape: ForceShape)
{
    var b    = IrWriter.start(module, "forces", .Void, [.I64, .I64])
    let one  = b.float(1)
    let x    = b.op(.Load, .F64, 0)
    let m    = b.op(.DivF, .F64, one, b.op(.MulF, .F64, x, b.op(.SqrtF, .F64, x)))
    let from = shape == .Over ? 1_u32 : 0
    b.store(.F64, 0, m, 16)
    let y = shape == .Chained ? m : b.op(.Load, .F64, from, 0, 8)
    let n = b.op(.DivF, .F64, one, b.op(.MulF, .F64, y, b.op(.SqrtF, .F64, y)))
    b.store(.F64, 0, n, 24)
    b.retVoid()
}

// Two forces are computed together only when the second one does not wait for the first one.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Forces = func(*f64, *f64)

    for shape in ForceShape
    {
        var module: IrModule
        addForces(ref module, shape)
        Swag.require(countPairs(ref module) == (shape == .Apart ? 2 : 0), Format.toString("%", shape).toString())
        let program = expect JitProgram.compile(ref module)
        for shift in 4
        {
            var places: [8] f64 = [3, 7, 5, 11, 13, 17, 19, 23]
            var y = shape == .Over ? places[shift + 1] : 7
            let m = 1 / (3 * Math.sqrt(3.0_f64))
            if shape == .Chained or shape == .Over and shift == 1
            {
                y = m
            }

            var forces: Forces
            #[Swag.Trusted("IrWriter emits forces with the Forces signature and C calling convention")]
            {
                forces = cast(Forces, program.address(0))
            }
            forces(ref places[0], ref places[shift])
            Swag.require(places[2] == m and places[3] == 1 / (y * Math.sqrt(y)))
        }
    }
}
