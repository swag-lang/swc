#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core, Core.Math

const Values: [28] f64 = [
    0.0, -0.0, 1.0, -1.0, 0.5, -0.5, 1.5, 2.5, -2.5, 3.0, 0.1, 100.25, -100.75, 127.0, 255.0, 65535.0,
    1e-300, 1e-40, 1e30, -1e30, 2147483647.0, 2147483648.0, -2147483648.0, 4294967295.0,
    9223372036854775807.0, 13835058055282163712.0, Swag.F64.Inf, -Swag.F64.Inf]

const Integers: [18] u64 = [
    0, 1, 2, 127, 128, 255, 32768, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 0x20_0000_0000_0001,
    0x40_0000_0000_0001, 0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000, 0x8000_0000_0000_0401,
    0x8000_0000_0000_0400, 0xFFFF_FFFF_FFFF_FBFF, 0xFFFF_FFFF_FFFF_FFFF]

const ArithmeticOps: [4] IrOp = [.AddF, .SubF, .MulF, .DivF]
const CompareOps:    [4] IrOp = [.EqF, .NeF, .LtF, .LeF]

func valuesOf(type: IrType)->Array!{u64}
{
    var result: Array!{u64}
    for value in Values
    {
        result.add(type == .F64 ? cast #bit(u64, value) : cast #bit(u32, cast(f32, value)))
    }

    result.add(type == .F64 ? 0x7FF8_0000_0000_0000 : 0x7FC0_0000)
    return result
}

func isNaN(type: IrType, bits: u64)->bool
{
    return type == .F64 ? (bits << 1) > 0xFFE0_0000_0000_0000 : (bits & 0x7FFF_FFFF) > 0x7F80_0000
}

func isSame(type: IrType, a, b: u64)->bool
{
    return clip(type, a) == clip(type, b) or (isNaN(type, clip(type, a)) and isNaN(type, clip(type, b)))
}

func bitsOf(b: *IrBuilder, type: IrType, value: IrValue)
{
    let into: IrType = type == .F64 ? .I64 : .I32
    b.ret(into, b.emit(.BitCast, into, into, value))
}

#test
{
    for type in [IrType.F32, IrType.F64]
    {
        let operands = valuesOf(type)
        for op in ArithmeticOps
        {
            var b:      IrBuilder
            let result: IrType = type == .F64 ? .I64 : .I32
            discard b.begin("binary", result, [type, type])
            bitsOf(ref b, type, b.binary(op, type, 0, 1))
            for bits in operands
            {
                discard b.begin("right", result, [type, type])
                bitsOf(ref b, type, b.binary(op, type, 0, b.constant(type, bits)))
                discard b.begin("left", result, [type, type])
                bitsOf(ref b, type, b.binary(op, type, b.constant(type, bits), 1))
            }

            for v in VariantCount
            {
                let variant = compileVariant(ref b.module, v)
                for x, i in operands
                {
                    for y, k in operands
                    {
                        let wanted = compute(op, type, type, x, y)
                        Swag.require(isSame(type, variant.callFloat(0, x, y, 0, 0), wanted))
                        Swag.require(isSame(type, variant.callFloat(1 + cast(u32, k) * 2, x, 0, 0, 0), wanted))
                        Swag.require(isSame(type, variant.callFloat(2 + cast(u32, i) * 2, 0, y, 0, 0), wanted))
                    }
                }
            }
        }
    }
}

// Compares as a value, through a branch and through a selection of integers or of floats, and the opposites.
#test
{
    const FormCount = 8_u32

    func build(b: *IrBuilder, op: IrOp, type: IrType, form: u32)
    {
        discard b.begin("compare", .I64, [type, type])
        var test     = b.compare(op, type, 0, 1)
        let isInvert = form >= 4
        if isInvert
        {
            test = b.compare(.Eq, .I8, test, b.constant(.I8, 0))
        }

        let one  = b.constant(.I64, isInvert ? 0 : 1)
        let zero = b.constant(.I64, isInvert ? 1 : 0)
        switch form % 4
        {
        case 0:
            b.ret(.I64, b.binary(.Xor, .I64, b.emit(.ExtendU, .I64, .I64, test), b.constant(.I64, isInvert ? 1 : 0)))

        case 1:
            let yes = b.newBlock()
            let no  = b.newBlock()
            b.branch(test, yes, no)
            b.enter(no)
            b.ret(.I64, zero)
            b.enter(yes)
            b.ret(.I64, one)

        case 2:
            b.ret(.I64, b.emit(.Select, .I64, .I64, one, zero, test))

        case 3:
            let x = b.float64(isInvert ? 0 : 1)
            let y = b.float64(isInvert ? 1 : 0)
            b.ret(.I64, b.emit(.FloatToIntS, .I64, .I64, b.emit(.Select, .F64, .F64, x, y, test)))
        }
    }

    for type in [IrType.F32, IrType.F64]
    {
        let operands = valuesOf(type)
        var b: IrBuilder
        for op in CompareOps
        {
            for form in FormCount
            {
                build(ref b, op, type, form)
            }
        }

        for v in VariantCount
        {
            let variant = compileVariant(ref b.module, v)
            for op, i in CompareOps
            {
                for x in operands
                {
                    for y in operands
                    {
                        let wanted = compute(op, type, type, x, y)
                        for form in FormCount
                        {
                            Swag.require(variant.callFloat(cast(u32, i) * FormCount + form, x, y, 0, 0) == wanted)
                        }
                    }
                }
            }
        }
    }
}

// Selects each float operand, whichever register the result shares.
#test
{
    var b: IrBuilder
    for first in 2_u32
    {
        discard b.begin("select", .I64, [IrType.F64, IrType.F64])
        let sum = b.binary(.AddF, .F64, first, first)
        let x   = b.emit(.Select, .F64, .F64, 0, 1, b.compare(.LtF, .F64, 0, 1))
        bitsOf(ref b, .F64, b.binary(.AddF, .F64, x, sum))
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        let two     = cast #bit(u64, 2.0_f64)
        let three   = cast #bit(u64, 3.0_f64)
        Swag.require(variant.callFloat(0, two, three, 0, 0) == cast #bit(u64, 6.0_f64))
        Swag.require(variant.callFloat(1, two, three, 0, 0) == cast #bit(u64, 8.0_f64))
        Swag.require(variant.callFloat(0, three, two, 0, 0) == cast #bit(u64, 8.0_f64))
        Swag.require(variant.callFloat(1, three, two, 0, 0) == cast #bit(u64, 6.0_f64))
    }
}

// A strict comparison choosing one of its two operands is one min or max.
// Combining the enclosing choice still has to preserve both zeros and NaNs.
#test
{
    for type in [IrType.F32, .F64]
    {
        let operands = valuesOf(type)
        for op in [IrOp.LtF, .LeF]
        {
            for reversed in [false, true]
            {
                var b: IrBuilder
                discard b.begin("limit", type == .F64 ? .I64 : .I32, [type, type, type])
                let result = b.value(type)
                let yes    = b.newBlock()
                let no     = b.newBlock()
                let done   = b.newBlock()
                b.branch(b.compare(.LtF, type, 0, 1), yes, no)
                b.enter(yes)
                b.copy(result, 1)
                b.jump(done)
                b.enter(no)
                let test = b.compare(op, type, reversed ? 0_u32 : 2, reversed ? 2_u32 : 0)
                b.copy(result, b.emit(.Select, type, type, 2, 0, test))
                b.jump(done)
                b.enter(done)
                bitsOf(ref b, type, result)
                Swag.require(verifyModule(ref b.module).isValid())

                var module = b.module
                var graph:     FlowGraph
                var converter: IfConverter
                let function = ref module.functions[0]
                graph.build(function)
                Swag.require(converter.run(function, ref graph) == (op == .LtF))
                Swag.require(verifyModule(ref module).isValid())
                let plain = compileVariant(ref b.module, 0)
                let fast  = compileVariant(ref module, 0)
                for x in operands
                {
                    for low in operands
                    {
                        let high = operands[2]
                        Swag.require(plain.callFloat(0, x, low, high, 0) == fast.callFloat(0, x, low, high, 0))
                    }
                }
            }
        }
    }
}

// Checks the operations of one operand and every conversion.
#test
{
    const IntTypes: [4] IrType = [.I8, .I16, .I32, .I64]

    var b: IrBuilder
    for type in [IrType.F32, IrType.F64]
    {
        for op in [IrOp.NegF, .SqrtF, .FloorF, .CeilF, .TruncF, .RoundF]
        {
            discard b.begin("unary", type == .F64 ? .I64 : .I32, [type])
            bitsOf(ref b, type, b.unary(op, type, 0))
        }

        for into in [IrType.F32, IrType.F64]
        {
            discard b.begin("resize", into == .F64 ? .I64 : .I32, [type])
            bitsOf(ref b, into, b.emit(.FloatToFloat, into, into, 0))
        }

        for into in IntTypes
        {
            for op in [IrOp.FloatToIntS, IrOp.FloatToIntU]
            {
                discard b.begin("toInt", into, [type])
                b.ret(into, b.emit(op, into, into, 0))
            }
        }
    }

    let firstFromInt = b.module.functions.count
    for type in [IrType.F32, IrType.F64]
    {
        for from in IntTypes
        {
            for op in [IrOp.IntToFloatS, IrOp.IntToFloatU]
            {
                discard b.begin("toFloat", type == .F64 ? .I64 : .I32, [from])
                bitsOf(ref b, type, b.emit(op, type, type, 0))
            }
        }
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for ref function, i in b.module.functions
        {
            let from    = function.values[0]
            let into    = function.returnType
            let isFloat = i < firstFromInt
            var operands: Array!{u64}
            if isFloat
            {
                operands = valuesOf(from)
            }
            else
            {
                operands.add(Integers)
            }

            for x in operands
            {
                var interpreter     = IrInterpreter{module: ref b.module}
                let index           = cast(u32, i)
                let wanted          = interpreter.run(index, [x])
                let result          = isFloat ? variant.callFloat(index, x, 0, 0, 0) : variant.call(index, x, 0, 0, 0)
                let isBits          = IrType.isFloat(function.values[1])
                let asFloat: IrType = into == .I64 ? .F64 : .F32
                Swag.require(isBits ? isSame(asFloat, result, wanted) : clip(into, result) == clip(into, wanted))
            }
        }
    }
}

// Checks the fused operation with its operands in registers, constants, in memory, and in the place of its result.
#test
{
    const Some: [9] f64 = [0.0, -0.0, 1.0, -1.5, 0.1, 100.25, 1e-30, 1e30, Swag.F64.Inf]

    for type in [IrType.F32, IrType.F64]
    {
        var operands: Array!{u64}
        for value in Some
        {
            operands.add(type == .F64 ? cast #bit(u64, value) : cast #bit(u32, cast(f32, value)))
        }

        var b:      IrBuilder
        let result: IrType     = type == .F64 ? .I64 : .I32
        let float:  [3] IrType = [type, type, type]
        for order in [[0_u32, 1, 2], [1, 0, 2], [2, 1, 0], [0, 2, 1], [0, 0, 1], [0, 1, 0], [0, 1, 1], [0, 0, 0]]
        {
            discard b.begin("fused", result, float)
            bitsOf(ref b, type, b.emit(.MulAddF, type, type, order[0], order[1], order[2]))

            // The factors come from memory.
            discard b.begin("loaded", result, float)
            let slot = b.emit(.SlotAddress, .I64, .I64, b.slot(8, 8))
            b.store(type, slot, order[1])
            let loaded = b.load(type, slot)
            bitsOf(ref b, type, b.emit(.MulAddF, type, type, order[0], loaded, order[2]))
        }

        discard b.begin("constant", result, float)
        bitsOf(ref b, type, b.emit(.MulAddF, type, type, b.constant(type, operands[4]), 1, b.constant(type, operands[5])))

        for v in VariantCount
        {
            let variant = compileVariant(ref b.module, v)
            for x in operands
            {
                for y in operands
                {
                    for z in operands
                    {
                        let args = [x, y, z]
                        for order, i in [[0_u32, 1, 2], [1, 0, 2], [2, 1, 0], [0, 2, 1], [0, 0, 1], [0, 1, 0], [0, 1, 1], [0, 0, 0]]
                        {
                            let wanted = fused(type, args[order[0]], args[order[1]], args[order[2]])
                            Swag.require(isSame(type, variant.callFloat(cast(u32, i) * 2, x, y, z, 0), wanted))
                            Swag.require(isSame(type, variant.callFloat(cast(u32, i) * 2 + 1, x, y, z, 0), wanted))
                        }

                        let last = cast(u32, b.module.functions.count - 1)
                        Swag.require(isSame(type, variant.callFloat(last, x, y, z, 0), fused(type, operands[4], y, operands[5])))
                    }
                }
            }
        }
    }
}

func fused(type: IrType, a, b, c: u64)->u64
{
    if type == .F64
    {
        return cast #bit(u64, Swag.fusedMulAdd(cast #bit(f64, a), cast #bit(f64, b), cast #bit(f64, c)))
    }

    let result = Swag.fusedMulAdd(cast #bit(f32, cast(u32, a)), cast #bit(f32, cast(u32, b)), cast #bit(f32, cast(u32, c)))
    return cast #bit(u32, result)
}

// Adds a product that no sum can leave exact.
private func roundedProduct(b: *IrBuilder)->u32
{
    return b.emit(.MulF, .F64, .F64, 0, 1, RoundedFloat)
}

// A product and a sum keep their two roundings until `contractFloats` joins them, which leaves the marked operations and the
// strict functions.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Ternary = func(f64, f64, f64)->f64

    var b: IrBuilder
    let params = [IrType.F64, IrType.F64, IrType.F64]
    discard b.begin("sum", .F64, params)
    b.ret(.F64, b.binary(.AddF, .F64, b.binary(.MulF, .F64, 0, 1), 2))
    discard b.begin("right", .F64, params)
    b.ret(.F64, b.binary(.AddF, .F64, 2, b.binary(.MulF, .F64, 0, 1)))
    discard b.begin("difference", .F64, params)
    b.ret(.F64, b.binary(.SubF, .F64, b.binary(.MulF, .F64, 0, 1), b.unary(.NegF, .F64, 2)))
    discard b.begin("opposite", .F64, params)
    b.ret(.F64, b.unary(.NegF, .F64, b.binary(.SubF, .F64, b.unary(.NegF, .F64, 2), b.binary(.MulF, .F64, 0, 1))))
    discard b.begin("fused", .F64, params)
    b.ret(.F64, b.emit(.MulAddF, .F64, .F64, 0, 1, 2))

    // A mark on the product, on the sum, and the same product with and without it.
    discard b.begin("rounded product", .F64, params)
    b.ret(.F64, b.binary(.AddF, .F64, roundedProduct(ref b), 2))
    discard b.begin("rounded sum", .F64, params)
    b.ret(.F64, b.emit(.AddF, .F64, .F64, b.binary(.MulF, .F64, 0, 1), 2, RoundedFloat))
    for isFirst in [false, true]
    {
        discard b.begin("both", .F64, params)
        var sums: [2] u32
        for i in 2_u32
        {
            sums[i] = b.binary(.AddF, .F64, isFirst == (i == 0) ? roundedProduct(ref b) : b.binary(.MulF, .F64, 0, 1), 2)
        }

        // Only the free one can have something left.
        b.ret(.F64, b.binary(.SubF, .F64, sums[isFirst ? 1 : 0], b.binary(.MulF, .F64, sums[isFirst ? 0 : 1], b.float64(3.0))))
    }

    let x      = 1.0_f64 + 1.0 / 134217728.0
    let y      = -1.0_f64 - 1.0 / 67108864.0
    let rest   = 1.0_f64 / 18014398509481984.0
    var joined = b.module
    var strict = b.module
    for i in joined.functions.count
    {
        contractFloats(ref joined.functions[i])
        strict.functions[i].isStrictFloat = true
        contractFloats(ref strict.functions[i])
    }

    for level in [OptimizationLevel.None, .Fast, .Full]
    {
        optimizeModule(ref b.module, level)
        optimizeModule(ref joined, level)
        optimizeModule(ref strict, level)
        let exact    = expect JitProgram.compile(ref b.module)
        let contract = expect JitProgram.compile(ref joined)
        for i in 9_u32
        {
            var exactValue, contractedValue: f64
            #[Swag.Trusted("These JIT programs each hold nine functions emitted with the Ternary signature")]
            {
                exactValue = cast(Ternary, exact.address(i))(x, x, y)
                contractedValue = cast(Ternary, contract.address(i))(x, x, y)
            }
            Swag.require(exactValue == (i == 4 ? rest : 0.0))
            Swag.require(contractedValue == (i == 5 or i == 6 ? 0.0 : rest))
        }

        var noProduct: f64
        #[Swag.Trusted("The JIT program holds function 5, emitted with the Ternary signature")]
        {
            noProduct = cast(Ternary, contract.address(5))(x, x, y)
        }
        Swag.require(noProduct == 0.0)

        // The function that asks for one rounding is the only one with something left.
        let program = expect JitProgram.compile(ref strict)
        for i in 9_u32
        {
            var value: f64
            #[Swag.Trusted("This JIT program holds nine functions emitted with the Ternary signature")]
            {
                value = cast(Ternary, program.address(i))(x, x, y)
            }
            Swag.require(value == (i == 4 ? rest : 0.0))
        }
    }
}

// The opposite of a factor goes in the fused operation, which gives the same bits as with the opposite apart.
#test
{
    const Some: [8] f64 = [0.0, -0.0, 1.0, -1.5, 0.1, 100.25, 1e-30, 1e30]

    for type in [IrType.F32, IrType.F64]
    {
        var b:      IrBuilder
        let result: IrType     = type == .F64 ? .I64 : .I32
        let params: [3] IrType = [type, type, type]
        const Orders: [4] [3] u32 = [[0, 1, 2], [2, 1, 0], [0, 0, 1], [0, 1, 0]]
        for order in Orders
        {
            for signs in 4
            {
                for isLoaded in [false, true]
                {
                    discard b.begin("fused", result, params)
                    var second = order[1]
                    if isLoaded
                    {
                        let slot = b.emit(.SlotAddress, .I64, .I64, b.slot(8, 8))
                        b.store(type, slot, second)
                        second = b.load(type, slot)
                    }

                    let first = signs & 1 ? b.unary(.NegF, type, order[0]) : order[0]
                    second = signs & 2 ? b.unary(.NegF, type, second) : second
                    bitsOf(ref b, type, b.emit(.MulAddF, type, type, first, second, order[2]))
                }
            }
        }

        for v in VariantCount
        {
            let variant = compileVariant(ref b.module, v)
            for i in Some.count * Some.count * Some.count
            {
                let picked = [Some[i % 8], Some[i / 8 % 8], Some[i / 64]]
                var args: [3] u64
                for k in 3
                {
                    args[k] = type == .F64 ? cast #bit(u64, picked[k]) : cast #bit(u32, cast(f32, picked[k]))
                }

                let sign = type == .F64 ? 1_u64 << 63 : 1_u64 << 31
                for at in cast(u32, Orders.count * 8)
                {
                    let order  = Orders[at / 8]
                    let signs  = at / 2 % 4
                    let first  = args[order[0]] ^ (signs & 1 ? sign : 0)
                    let second = args[order[1]] ^ (signs & 2 ? sign : 0)
                    Swag.require(isSame(type, variant.callFloat(at, args[0], args[1], args[2], 0), fused(type, first, second, args[order[2]])))
                }
            }
        }
    }
}

// What describes the code by the index of its instructions can follow them when the opposite of a float joins them.
#test
{
    var b: IrBuilder
    let params = [IrType.F64, IrType.F64, IrType.F64]
    discard b.begin("sum", .F64, params)
    b.ret(.F64, b.binary(.AddF, .F64, b.binary(.MulF, .F64, 0, 1), 2))
    discard b.begin("difference", .F64, params)
    b.ret(.F64, b.binary(.SubF, .F64, b.binary(.MulF, .F64, 0, 1), 2))

    var places: Array!{u32}
    contractFloats(ref b.module.functions[0], ref places)
    Swag.require(places.isEmpty())
    contractFloats(ref b.module.functions[1], ref places)
    Swag.require(Slice.equals(places.toSlice(), [0_u32, 1, 3, 4]))
    Swag.require(b.module.functions[1].code[1].op == .NegF)
}

// Where the total of the products of a loop starts.
private enum TotalStart
{
    Inside     // Just before the loop
    Before     // Before another loop around it
    Twice      // In two places
}

// Writes `for z in 3 { total = 0; for k in 0 until turns { total += x[k] * y[k] } }`, as the front end does.
private func addProducts(module: *IrModule, turns, step: s64, start: TotalStart)
{
    var b     = IrWriter.start(module, "products", .F64, [.I64, .I64, .I64, .I64])
    let sum   = b.value(.F64)
    let total = b.value(.F64)
    let outer = b.value(.I32)
    let inner = b.value(.I32)
    let zero  = b.op(.Const, .F64, 0, 0)
    b.copy(sum, zero)
    if start != .Inside
    {
        b.copy(total, zero)
    }

    b.copy(outer, b.integer(.I32, 0))
    var blocks: [8] u32
    for ref block in blocks
    {
        deref block = b.addBlock()
    }

    b.jump(blocks[0])
    b.begin(blocks[0])
    b.branch(b.op(.LtS, .I32, outer, b.integer(.I32, 3)), blocks[1], blocks[7])
    b.begin(blocks[1])
    if start != .Before
    {
        b.copy(total, zero)
    }

    let limit = b.integer(.I32, turns)
    b.copy(inner, b.integer(.I32, 0))
    b.jump(blocks[2])
    b.begin(blocks[2])
    b.branch(b.op(.LtS, .I32, inner, limit), blocks[3], blocks[5])
    b.begin(blocks[3])
    let number  = b.op(.IntToFloatS, .I32, inner)
    let product = b.op(.MulF, .F64, number, b.op(.AddF, .F64, number, sum))
    b.copy(total, b.op(.AddF, .F64, total, product))
    b.jump(blocks[4])
    b.begin(blocks[4])
    b.copy(inner, b.op(.Add, .I32, inner, b.integer(.I32, step)))
    b.jump(blocks[2])
    b.begin(blocks[5])
    b.copy(sum, b.op(.AddF, .F64, sum, total))
    b.jump(blocks[6])
    b.begin(blocks[6])
    b.copy(outer, b.op(.Add, .I32, outer, b.integer(.I32, 1)))
    b.jump(blocks[0])
    b.begin(blocks[7])
    b.ret(sum)
}

// The total of a loop only rounds each product when the loop is short and always starts a new total.
#test
{
    for start in TotalStart
    {
        for it in [{turns: 1_s64, step: 1_s64, isShort: false}, {2, 1, true}, {2, 2, false}, {3, 1, true}, {8, 1, true}, {9, 1, false}, {16, 2, true}, {17, 2, false}, {1000, 1, false}, {0, 1, false}, {4, 0, false}, {4, -1, false}]
        {
            var module: IrModule
            addProducts(ref module, it.turns, it.step, start)
            contractFloats(ref module.functions[0])
            let isJoined = it.isShort and start == .Inside
            Swag.require(countOf(ref module, 0, .MulAddF) == (isJoined ? 1 : 0), Format.toString("% turns by %", it.turns, it.step).toString())
        }
    }
}

// A checked cast accepts fractions that truncate into range. A tighter
// comparison must still reject the last representable integer.
#test
{
    var b: IrBuilder
    for from in [IrType.F32, .F64]
    {
        for into in [IrType.I8, .I16, .I32]
        {
            for signed in [false, true]
            {
                for tighter in [false, true]
                {
                    discard b.begin("checkedCast", .I64, [from])
                    let bits   = cast(u32, sizeOf(into)) * 8
                    let power  = cast(f64, 1_u64 << (signed ? bits - 1 : bits))
                    let lower  = signed ? -power - 1 : -1_f64
                    let upper  = tighter ? power - 1 : power
                    let least  = b.constant(.F64, cast #bit (u64, lower))
                    let most   = b.constant(.F64, cast #bit (u64, upper))
                    let zero   = b.constant(.I8, 0)
                    let wide   = from == .F32 ? b.emit(.FloatToFloat, .F64, .F64, 0) : 0_u32
                    let above  = b.compare(.LtF, .F64, least, wide)
                    let below  = b.compare(.LtF, .F64, wide, most)
                    let inside = b.binary(.And, .I8, above, below)
                    let stop   = b.newBlock()
                    let pass   = b.newBlock()
                    b.branch(b.compare(.Eq, .I8, inside, zero), stop, pass)
                    b.enter(pass)
                    let word = b.emit(signed ? .FloatToIntS : .FloatToIntU, into, into, 0)
                    b.ret(.I64, b.emit(.ExtendU, .I64, .I64, word))
                    b.enter(stop)
                    b.ret(.I64, b.constant(.I64, Swag.U64.Max))
                }
            }
        }
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for ref function, i in b.module.functions
        {
            let from     = function.values[0]
            var operands = valuesOf(from)
            for limit in [-32769.0_f64, -129.0, -1.0, 128.0, 256.0, 32768.0, 65536.0, -2147483649.0, 2147483648.0, 4294967296.0]
            {
                for offset in [-0.5_f64, 0.0, 0.5]
                {
                    let x = limit + offset
                    operands.add(from == .F64 ? cast #bit(u64, x) : cast #bit(u32, cast(f32, x)))
                }
            }

            for x in operands
            {
                var interpreter = IrInterpreter{module: ref b.module}
                let index       = cast(u32, i)
                let wanted      = interpreter.run(index, [x])
                let result      = variant.callFloat(index, x, 0, 0, 0)
                Swag.require(result == wanted)
            }
        }
    }
}

// Two incoming edges can share the narrowed value only when both test
// the same limits. The second edge uses a different input.
#test
{
    var b: IrBuilder
    for tighter in [false, true]
    {
        discard b.begin("sharedCast", .I32, [.F32, .F32])
        let first = b.newBlock()
        let other = b.newBlock()
        let pass  = b.newBlock()
        let stop  = b.newBlock()
        let value = b.value(.F32)
        let least = b.constant(.F64, cast #bit(u64, -32769.0_f64))
        let most  = b.constant(.F64, cast #bit(u64, 32768.0_f64))
        let less  = b.constant(.F64, cast #bit(u64, 32767.0_f64))
        let zero  = b.constant(.I8, 0)
        b.branch(b.compare(.LtF, .F32, 0, 1), first, other)
        for block, i in [first, other]
        {
            b.enter(block)
            b.copy(value, cast(u32, i))
            let wide   = b.emit(.FloatToFloat, .F64, .F64, value)
            let above  = b.compare(.LtF, .F64, least, wide)
            let below  = b.compare(.LtF, .F64, wide, tighter and block == other ? less : most)
            let inside = b.binary(.And, .I8, above, below)
            b.branch(b.compare(.Eq, .I8, inside, zero), stop, pass)
        }

        b.enter(pass)
        let word = b.emit(.FloatToIntS, .I16, .I16, value)
        b.ret(.I32, b.emit(.ExtendU, .I32, .I32, word))
        b.enter(stop)
        b.ret(.I32, b.constant(.I32, 0xFFFF_FFFF))
    }

    var inputs = valuesOf(.F32)
    for x in [-32769.0_f32, -32768.5, 32767.5, 32768.0]
    {
        inputs.add(cast #bit(u32, x))
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for index in 2_u32
        {
            for x in inputs
            {
                for y in inputs
                {
                    var interpreter = IrInterpreter{module: ref b.module}
                    let wanted      = interpreter.run(index, [x, y])
                    let result      = variant.callFloat(index, x, y, 0, 0)
                    Swag.require(clip(.I32, result) == clip(.I32, wanted))
                }
            }
        }
    }
}
