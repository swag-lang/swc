#global private
#global #[Swag.Safety(.Math | .NaN, false)]
#global #[Swag.StrictSafety]

using Core

// Which NaN a float operation gives, which must not depend on the build of this compiler.
// The checks of the compiler are off, since they stop on a NaN.

// A NaN for each place, negative or not, the last two of which stop an operation that reads them.
const Wide: [5] u64 = [0x7FF8_0000_0000_0001, 0xFFF8_0000_0000_0002, 0x7FF8_0000_0000_0003,
                       0x7FF0_0000_0000_0004, 0xFFF0_0000_0000_0005]
const Short: [5] u64 = [0x7FC0_0001, 0xFFC0_0002, 0x7FC0_0003, 0x7F80_0004, 0xFF80_0005]

func sampleOf(type: IrType, index: u64)->u64
{
    if index < Wide.count
    {
        return type == .F64 ? Wide[index] : Short[index]
    }

    let number = index == Wide.count ? 1.5_f64 : Swag.F64.Inf
    return type == .F64 ? cast #bit(u64, number) : cast #bit(u32, cast(f32, number))
}

const SampleCount = 7_u64

// Returns what an operation gives when one of the samples it reads is a NaN: the first one, that stops nothing.
func firstOf(type: IrType, indices: [..] const u64)->u64
{
    for index in indices where index < Wide.count
    {
        return sampleOf(type, index) | (type == .F64 ? 0x0008_0000_0000_0000_u64 : 0x0040_0000)
    }

    unreachable
}

func hasNaN(indices: [..] const u64)->bool
{
    for index in indices where index < Wide.count
    {
        return true
    }

    return false
}

#test
{
    // The operations of the program, on numbers.
    for type in [IrType.F32, IrType.F64]
    {
        var module: IrModule
        var fused = IrWriter.start(ref module, "fused", type, [type, type, type])
        fused.ret(fused.op(.MulAddF, type, 0, 1, 2))

        var interpreter: Interpreter
        requireLoaded(ref interpreter, ref module)
        for a in SampleCount
        {
            for b in SampleCount
            {
                let x = sampleOf(type, a)
                let y = sampleOf(type, b)
                if hasNaN([a, b])
                {
                    for op in [IrOp.AddF, IrOp.SubF, IrOp.MulF, IrOp.DivF]
                    {
                        Swag.require(evaluateBinary(op, type, x, y).value == firstOf(type, [a, b]))
                        Swag.require(evaluateBinary(op, type, x, y, .Constant).value == firstOf(type, [a, b]))
                    }
                }

                for c in SampleCount where hasNaN([a, b, c])
                {
                    Swag.require(interpreter.call(0, [x, y, sampleOf(type, c)]).value == firstOf(type, [a, b, c]))
                }
            }
        }
    }
}

#test
{
    // The same in the lanes of a vector. A fused one reads the vector it changes first.
    for type in [IrType.F32, IrType.F64]
    {
        for op in [IrVector.Add, IrVector.Sub, IrVector.Mul, IrVector.Div, IrVector.MulAdd]
        {
            var module: IrModule
            var b = IrWriter.start(ref module, "vector", .Void, [IrType.I64, IrType.I64, IrType.I64])
            b.emit(IrInst{.Vector, type, NoValue, 0, 1, 0, imm: 2, detail: vectorDetail(op, true)})
            b.retVoid()

            var interpreter: Interpreter
            requireLoaded(ref interpreter, ref module)
            let size  = sizeOf(type)
            let lanes = 32 / size
            for start in SampleCount * SampleCount * SampleCount
            {
                var memory: [96] u8

                func indexAt(start, lane, place: u64)->u64
                {
                    var number = start + lane
                    for _ in place
                    {
                        number /= SampleCount
                    }

                    return number % SampleCount
                }

                for lane in lanes
                {
                    for place in 3_u64
                    {
                        let bits = sampleOf(type, indexAt(start, lane, place))
                        #[Swag.Trusted("place selects one of three 32-byte regions, and lane and size keep this copy inside the 96-byte buffer")]
                        {
                            Memory.copy(ref memory[place * 32 + lane * size], cast(*const u8, ref bits), size)
                        }
                    }
                }

                interpreter.allowMemory(ref memory[0], memory.count)
                let base = cast(u64, ref memory[0])
                Swag.require(interpreter.call(0, [base, base + 32, base + 64]).isFinished())
                for lane in lanes
                {
                    let indices: [3] u64 = [indexAt(start, lane, 0), indexAt(start, lane, 1), indexAt(start, lane, 2)]
                    let read = op == .MulAdd ? indices[0 until 3] : indices[1 until 3]
                    if hasNaN(read)
                    {
                        var bits = 0_u64
                        #[Swag.Trusted("lane and size keep the read inside the 96-byte buffer, and the destination is one u64")]
                        {
                            Memory.copy(cast(*u8, ref bits), ref memory[lane * size], size)
                        }
                        Swag.require(bits == firstOf(type, read))
                    }
                }
            }
        }
    }
}

func wideOperand(value: f64)->Semantic.Operand => Semantic.Operand.float(Semantic.Native.F64, value)

#test
{
    // The constants of the sources.
    for a in SampleCount
    {
        for b in SampleCount
        {
            let x = cast #bit(f64, sampleOf(.F64, a))
            let y = cast #bit(f64, sampleOf(.F64, b))
            if hasNaN([a, b])
            {
                for operator in [TokenKind.SymPlus, TokenKind.SymMinus, TokenKind.SymAsterisk, TokenKind.SymSlash]
                {
                    Swag.require(cast #bit(u64, Semantic.foldFloat(.F64, operator, x, y)) == firstOf(.F64, [a, b]))
                }

                // Which adds its second argument to the first one.
                let angle = Semantic.foldMath(.ATan2, [wideOperand(x), wideOperand(y)], false)
                Swag.require(cast #bit(u64, angle) == firstOf(.F64, [b, a]))
            }

            for c in SampleCount where hasNaN([a, b, c])
            {
                let z      = cast #bit(f64, sampleOf(.F64, c))
                let values = [wideOperand(x), wideOperand(y), wideOperand(z)]
                for kind in [IntrinsicKind.MulAdd, IntrinsicKind.FusedMulAdd]
                {
                    Swag.require(cast #bit(u64, Semantic.foldMath(kind, values, false)) == firstOf(.F64, [a, b, c]))
                }
            }
        }
    }
}
