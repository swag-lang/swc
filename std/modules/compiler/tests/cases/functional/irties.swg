#global private
#global #[Swag.StrictSafety]

using Core

// Tells what the answer of a comparison of two keys changes.
enum TieShape
{
    Chosen       // A variable has another value when the first record comes first
    Kept         // The same, when it does not
    Both         // Each answer gives a value
    Returned     // Each answer leaves the function
}

struct TieCase
{
    shape:   TieShape
    isReal:  bool
    isLoose: bool     // `not b <= a` asks for the order, instead of `a < b`
    isOther: bool     // `a != b` asks for the equality, instead of `a == b`
    isApart: bool     // The equality comes first in the source
    isVain:  bool     // The equality is asked where the order already tells that the keys differ
}

// Writes a choice between two records of two keys, which stay in memory.
//
// The parameters are the keys: both of the first record, then both of the second one.
func addChoice(module: *IrModule, test: TieCase)
{
    let type   = test.isReal ? IrType.F64 : .I64
    let less   = test.isReal ? IrOp.LtF : .LtS
    let most   = test.isReal ? IrOp.LeF : .LeS
    let same   = test.isReal ? (test.isOther ? IrOp.NeF : .EqF) : test.isOther ? .Ne : .Eq
    var b      = IrWriter.start(module, "choice", .I64, [type, type, type, type])
    let place  = b.op(.SlotAddress, .I64, b.slot(32))
    let result = b.value(.I64)
    for i in 4_u32
    {
        b.store(type, place, i, i * 8)
    }

    let order = b.addBlock()
    let tie   = b.addBlock()
    let last  = b.addBlock()
    let yes   = b.addBlock()
    let no    = b.addBlock()
    let end   = b.addBlock()
    b.copy(result, b.integer(.I64, 5))
    let x = b.op(.Load, type, place)
    let y = b.op(.Load, type, place, imm: 16)
    b.jump(test.isApart ? tie : order)

    // Ask for the order, unless the keys are equal.
    b.begin(order)
    let isLast = test.isApart ? no : tie
    if test.isVain
    {
        b.branch(b.op(test.isLoose ? most : less, type, x, y), test.isLoose ? yes : isLast, test.isLoose ? isLast : yes)
    }
    else if test.isLoose
    {
        b.branch(b.op(most, type, y, x), isLast, yes)
    }
    else
    {
        b.branch(b.op(less, type, x, y), yes, isLast)
    }

    b.begin(tie)
    let other = test.isApart ? order : no
    b.branch(b.op(same, type, x, y), test.isOther ? other : last, test.isOther ? last : other)
    b.begin(last)
    b.branch(b.op(less, type, b.op(.Load, type, place, imm: 8), b.op(.Load, type, place, imm: 24)), yes, no)
    for isYes in [true, false]
    {
        b.begin(isYes ? yes : no)
        let value = b.integer(.I64, isYes ? 11 : 13)
        if test.shape == .Returned
        {
            b.ret(value)
            continue
        }

        if test.shape == .Both or (test.shape == .Chosen) == isYes
        {
            b.copy(result, value)
        }

        b.jump(end)
    }

    b.begin(end)
    b.ret(b.op(.Mul, .I64, result, b.integer(.I64, 3)))
}

// Returns how many branches of `function` ask for the order of two numbers.
func ordersIn(function: *const IrFunction)->u32
{
    var count = 0_u32
    for ref last in function.code where last.op == .Branch
    {
        for ref inst in function.code where inst.op == .LtS or inst.op == .LeS or inst.op == .LtF or inst.op == .LeF
        {
            count += inst.dst == last.dst ? 1 : 0
        }
    }

    return count
}

// Calls the function of `program` with the keys that the digits of `index` give, in base four.
func callAt(program: *const JitProgram, isReal: bool, index: u64)->u64
{
    #[Swag.CallingConvention(.C)]
    alias Integers = func(s64, s64, s64, s64)->u64
    #[Swag.CallingConvention(.C)]
    alias Reals    = func(f64, f64, f64, f64)->u64

    let digits: [4] u64 = [index % 4, index / 4 % 4, index / 16 % 4, index / 64]
    if isReal
    {
        const Values: [4] u64 = [0x8000_0000_0000_0000, 0, 0x3FF0_0000_0000_0000, 0x7FF8_0000_0000_0000]     // -0, 0, 1, NaN
        var keys: [4] f64
        for i in 4
        {
            keys[i] = cast #bit(f64, Values[digits[i]])
        }

        var compare: Reals
        #[Swag.Trusted("IrWriter emits choice with the Reals signature and C calling convention")]
        {
            compare = cast(Reals, program.address(0))
        }
        return compare(keys[0], keys[1], keys[2], keys[3])
    }

    var keys: [4] s64
    for i in 4
    {
        keys[i] = cast(s64, digits[i]) - 2
    }

    var compare: Integers
    #[Swag.Trusted("IrWriter emits choice with the Integers signature and C calling convention")]
    {
        compare = cast(Integers, program.address(0))
    }
    return compare(keys[0], keys[1], keys[2], keys[3])
}

// Two keys choose between two records without a jump on their order, and the answer stays the same.
#test
{
    for shape in [TieShape.Chosen, .Kept, .Both, .Returned]
    {
        for bits in 32_u32
        {
            var module: IrModule
            let test = TieCase{shape, bits & 1 != 0, bits & 2 != 0, bits & 4 != 0, bits & 8 != 0, bits & 16 != 0}
            addChoice(ref module, test)
            requireValid(ref module)
            let source = module
            optimizeModule(ref module)
            requireValid(ref module)
            Swag.require(test.isVain or ordersIn(ref module.functions[0]) == 0, Format.toString("% %", shape, bits).toString())
            let expected = expect JitProgram.compile(ref source)
            let found    = expect JitProgram.compile(ref module)
            for i in 256_u64
            {
                let x = callAt(ref expected, test.isReal, i)
                let y = callAt(ref found, test.isReal, i)
                Swag.require(x == y, Format.toString("% % %: % and not %", shape, bits, i, y, x).toString())
            }
        }
    }
}
