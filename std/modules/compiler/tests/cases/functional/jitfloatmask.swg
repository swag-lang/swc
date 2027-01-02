#global #[Swag.StrictSafety]
#global private

// Builds a floating-point sign mask from integer bits, as the intrinsic does.
func addFloatMask(module: *IrModule, isDouble: bool, mask: u64, keepRaw = false, changeSource = false, separate = false)
{
    var b       = IrWriter.start(module, "mask", .I64, [.I64, .I64])
    let integer = isDouble ? IrType.I64 : .I32
    let float   = isDouble ? IrType.F64 : .F32
    let input   = isDouble ? 0_u32 : b.op(.Truncate, .I32, 0)
    let first   = b.op(.BitCast, float, input)
    var source  = first
    if changeSource
    {
        source = b.value(float)
        b.copy(source, first)
    }

    let raw = b.op(.BitCast, integer, source)
    if changeSource
    {
        let next = isDouble ? 1_u32 : b.op(.Truncate, .I32, 1)
        b.copy(source, b.op(.BitCast, float, next))
    }

    if separate
    {
        let next = b.addBlock()
        b.jump(next)
        b.begin(next)
    }

    let masked = b.op(.And, integer, raw, b.integer(integer, mask))
    let result = b.op(.BitCast, float, masked)
    let bits   = b.op(.BitCast, integer, result)
    let wide   = isDouble ? bits : b.op(.ExtendU, .I64, bits)
    if keepRaw
    {
        let extra = isDouble ? raw : b.op(.ExtendU, .I64, raw)
        b.ret(b.op(.Xor, .I64, wide, extra))
    }
    else
    {
        b.ret(wide)
    }
}

func floatAbsForms(module: *const IrModule)->u64
{
    let body  = bodyOf(module)
    var count = 0_u64
    for ref inst in body.insts where inst.op == .BitCast and inst.form == .FloatAbs
    {
        count += 1
    }

    return count
}

#test
{
    for isDouble in [false, true]
    {
        let mask = isDouble ? 0x7FFF_FFFF_FFFF_FFFF_u64 : 0x7FFF_FFFF_u64
        var module: IrModule
        addFloatMask(ref module, isDouble, mask)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(floatAbsForms(ref module) == 1)
        for v in VariantCount
        {
            let variant = compileVariant(ref module, cast(u32, v))
            for bits in [0_u64, 1, 0x7F80_0000, 0x7F80_0001, 0x7FC1_2345, 0x8000_0000, 0xFF80_0001,
                         0x7FF0_0000_0000_0000, 0x7FF0_0000_0000_0001, 0x7FF8_0000_0000_1234,
                         0x8000_0000_0000_0000, 0xFFF0_0000_0000_0001, Swag.U64.Max]
            {
                Swag.require(variant.call(0, bits, 0, 0, 0) == bits & mask)
            }

            var bits = 0xD1B5_4A32_D192_ED03_u64
            for _ in 1000
            {
                bits = bits * #wrap 0x5851_F42D_4C95_7F2D_u64 + #wrap 0x1405_7B7E_F767_814F_u64
                Swag.require(variant.call(0, bits, 0, 0, 0) == bits & mask)
            }
        }
    }
}

// A different mask, another user, a changed source, or a block boundary must not be folded.
#test
{
    for isDouble in [false, true]
    {
        let mask = isDouble ? 0x7FFF_FFFF_FFFF_FFFF_u64 : 0x7FFF_FFFF_u64
        for which in 4
        {
            var module: IrModule
            addFloatMask(ref module, isDouble, which == 0 ? mask - 1 : mask, keepRaw: which == 1, changeSource: which == 2, separate: which == 3)
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(floatAbsForms(ref module) == 0)
            for v in VariantCount
            {
                let variant   = compileVariant(ref module, cast(u32, v))
                let input     = isDouble ? 0xFFF0_0000_0000_0001_u64 : 0xFF80_0001_u64
                let effective = which == 0 ? mask - 1 : mask
                let expected  = input & effective
                Swag.require(variant.call(0, input, 7, 0, 0) == (which == 1 ? expected ^ input : expected))
            }
        }
    }
}

// A later write to the load's address must not change the earlier float value.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "load", .I64, [.I64, .I64])
    let place = b.op(.SlotAddress, .I64, b.slot(8))
    b.store(.I64, place, 0)
    let value = b.op(.Load, .F64, place)
    let raw   = b.op(.BitCast, .I64, value)
    b.store(.I64, place, 1)
    let masked = b.op(.And, .I64, raw, b.integer(.I64, 0x7FFF_FFFF_FFFF_FFFF))
    let result = b.op(.BitCast, .F64, masked)
    b.ret(b.op(.BitCast, .I64, result))
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(floatAbsForms(ref module) == 1)
    for v in VariantCount
    {
        let variant = compileVariant(ref module, cast(u32, v))
        Swag.require(variant.call(0, 0xFFF0_0000_0000_0001, 0x3FF0_0000_0000_0000, 0, 0) == 0x7FF0_0000_0000_0001)
    }
}

// A module can ask for the same mask again after many unrelated constants, or reuse its emitter.
#test
{
    var module: IrModule
    var emitter = X64.Emitter{module: ref module, abi: X64.abiOf(.SystemV), isNative: true}
    for _ in 2
    {
        emitter.begin()
        let mask32: [4] u64 = [0x7FFF_FFFF, 0, 0, 0]
        let mask64: [4] u64 = [0x7FFF_FFFF_FFFF_FFFF, 0, 0, 0]
        discard emitter.poolOffset(0x1234_u64)
        let first32 = emitter.poolOffset(mask32)
        let first64 = emitter.poolOffset(mask64)
        Swag.require(first32 % 16 == 0 and first64 % 16 == 0)
        for i in 100_u64
        {
            discard emitter.poolOffset(0xDEAD_0000_0000_0000_u64 + i)
        }

        Swag.require(emitter.poolOffset(mask32) == first32)
        Swag.require(emitter.poolOffset(mask64) == first64)
        Swag.require(first32 != first64)
        for i in 4_u64
        {
            Swag.require(emitter.pool[cast(u64, first32) / 8 + i] == mask32[i])
            Swag.require(emitter.pool[cast(u64, first64) / 8 + i] == mask64[i])
        }
    }
}

// Parallel code parts must join their shared mask requests like sequential emission.
#test
{
    var module: IrModule
    for i in 8
    {
        let isDouble = i & 1 != 0
        addFloatMask(ref module, isDouble, isDouble ? 0x7FFF_FFFF_FFFF_FFFF_u64 : 0x7FFF_FFFF_u64)
    }

    var sequential = X64.Emitter{module: ref module, abi: X64.abiOf(.SystemV), isNative: true}
    sequential.begin()
    X64.emitFunctions(ref sequential, 1)
    sequential.asm.finish()

    var parted = X64.Emitter{module: ref module, abi: X64.abiOf(.SystemV), isNative: true}
    parted.begin()
    X64.emitFunctions(ref parted, 3)
    parted.asm.finish()
    Swag.require(parted.asm.code.toSlice() == sequential.asm.code.toSlice())
    Swag.require(parted.pool.toSlice() == sequential.pool.toSlice())
}
