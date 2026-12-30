#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

const LoadTypes: [6] IrType = [.I8, .I16, .I32, .I64, .F32, .F64]

// Reads and writes each type through every form of address: `base`, `base + offset`,
// `base + index * scale + offset`, module data and stack slots.
#test
{
    for type in LoadTypes
    {
        var b: IrBuilder
        b.module.data.resize(256)
        for scale in 5_u32
        {
            // copy(from, into, index): moves the element `index` and returns it.
            discard b.begin("copy", type == .F64 ? .I64 : type == .F32 ? .I32 : type, [IrType.I64, IrType.I64, IrType.I64])
            let index  = scale == 4 ? b.constant(.I64, 0) : b.binary(.Mul, .I64, 2, b.constant(.I64, 1_u64 << scale))
            let from   = b.binary(.Add, .I64, 0, index)
            let into   = b.binary(.Add, .I64, index, 1)
            let value  = b.load(type, from, 16)
            let slot   = b.slot(32, 16)
            let inside = b.binary(.Add, .I64, b.emit(.SlotAddress, .I64, .I64, slot), b.binary(.And, .I64, 2, b.constant(.I64, 7)))
            b.store(type, inside, value, 8)
            let again  = b.load(type, inside, 8)
            let shared = b.binary(.Add, .I64, b.emit(.GlobalAddress, .I64, .I64, imm: 32), index)
            b.store(type, shared, again)
            let last = b.load(type, shared)
            b.store(type, into, last, 0xFFFF_FFFF_FFFF_FFF0)
            if IrType.isFloat(type)
            {
                let bits: IrType = type == .F64 ? .I64 : .I32
                b.ret(bits, b.emit(.BitCast, bits, bits, last))
            }
            else
            {
                b.ret(type, last)
            }
        }

        for v in VariantCount
        {
            let variant = compileVariant(ref b.module, v)
            for scale in 5_u32
            {
                for index in 4_u64
                {
                    var source, target: [128] u8
                    for i in 128
                    {
                        source[i] = cast(u8, i + 100)
                    }

                    let offset = scale == 4 ? 0 : index << scale
                    var wanted: u64
                    Memory.copy(ref wanted, ref source[offset + 16], widthOf(type))
                    let result = variant.call(scale, cast(u64, ref source[0]), cast(u64, ref target[16]), index, 0)
                    Swag.require(clip(type, result) == wanted)
                    var stored: u64
                    Memory.copy(ref stored, ref target[offset], 8)
                    Swag.require(stored == wanted)
                }
            }
        }
    }
}

// Copies and clears blocks of every size, without touching the bytes around them.
#test
{
    const MaxSize = 2200_u64
    var sizes: Array!{u64}
    for i in 530_u64
    {
        sizes.add(i)
    }

    for i in 2040_u64 until 2060
    {
        sizes.add(i)
    }

    sizes.add([1023, 1024, 1025, 1500, 1920, 1921, 1951, 1952, 2176, MaxSize])
    var b: IrBuilder
    for size in sizes
    {
        discard b.begin("copy", .I64, [IrType.I64, IrType.I64])
        b.raw(.MemCopy, .Void, NoValue, 0, 1, size)
        b.ret(.I64, b.binary(.Add, .I64, 0, 1))
        discard b.begin("clear", .I64, [IrType.I64, IrType.I64])
        b.raw(.MemZero, .Void, NoValue, 0, NoValue, size)
        b.ret(.I64, b.binary(.Add, .I64, 0, 1))
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for size, k in sizes
        {
            var source, target: [MaxSize + 16] u8
            for i in source.count
            {
                source[i] = cast(u8, ((i * 0x9E37) >> 8) & 0xFF) | 1
            }

            // The final piece can be narrower than the first, including at an unaligned destination.
            for start in [8_u64, 3]
            {
                Memory.set(ref target[0], 0xEE, target.count)
                let from  = cast(u64, ref source[8])
                let into  = cast(u64, ref target[start])
                let index = cast(u32, k) * 2
                Swag.require(variant.call(index, into, from, 0, 0) == into + from)
                for i in cast(u32, target.count)
                {
                    let isInside = i >= start and i < start + size
                    Swag.require(target[i] == (isInside ? source[i - start + 8] : 0xEE))
                }

                Swag.require(variant.call(index + 1, into, from, 0, 0) == into + from)
                for i in cast(u32, target.count)
                {
                    let isInside = i >= start and i < start + size
                    Swag.require(target[i] == (isInside ? 0 : 0xEE))
                }
            }
        }
    }
}

// Compares ranges of every size, with a size known or not, and a difference at each place in turn.
#test
{
    const MaxSize = 300_u64

    // What stands for the first range, the second one and the size: the registers of the parameters are
    // the ones that the comparison uses.
    const Orders: [3] [3] u32 = [[0, 1, 2], [1, 2, 0], [2, 0, 1]]

    var b: IrBuilder
    for order in Orders
    {
        discard b.begin("equal", .I64, [IrType.I64, IrType.I64, IrType.I64])
        let same = b.emit(.MemEqual, .I8, .I8, order[0], order[1], order[2])
        let sum  = b.binary(.Add, .I64, b.binary(.Add, .I64, 0, 1), 2)
        b.ret(.I64, b.binary(.Add, .I64, sum, b.emit(.ExtendU, .I64, .I64, same)))
    }

    for size in MaxSize + 1
    {
        discard b.begin("equal", .I64, [IrType.I64, IrType.I64])
        let same = b.emit(.MemEqual, .I8, .I8, 0, 1, b.constant(.I64, size))
        b.ret(.I64, b.binary(.Add, .I64, b.binary(.Add, .I64, 0, 1), b.emit(.ExtendU, .I64, .I64, same)))
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for size in MaxSize + 1
        {
            var left, right: [MaxSize + 16] u8
            for i in cast(u32, left.count)
            {
                left[i]  = cast(u8, ((i * 0x9E37) >> 8) & 0xFF)
                right[i] = i >= 7 and i < 7 + size ? left[i] : ~left[i]
            }

            // The first and the last one are out of the range.
            let first  = cast(u64, ref left[7])
            let second = cast(u64, ref right[7])
            for at in size + 2
            {
                let isInside = at != 0 and at <= size
                right[6 + at] ^= 0x10
                for order, k in Orders
                {
                    var given: [3] u64
                    given[order[0]] = first
                    given[order[1]] = second
                    given[order[2]] = size
                    let result = variant.call(cast(u32, k), given[0], given[1], given[2], 0)
                    Swag.require(result == first + second + size + (isInside ? 0_u64 : 1))
                }

                Swag.require(variant.call(3 + cast(u32, size), first, second, 0, 0) == first + second + (isInside ? 0_u64 : 1))
                right[6 + at] ^= 0x10
            }
        }
    }
}

// A dynamic comparison can take one address in the count register and the size in a string register.
// The fourth parameter occupies RCX on System V, and the first one does on Windows.
#test
{
    const Orders: [6] [3] u32 = [[0, 1, 2], [1, 0, 2], [3, 1, 0], [1, 3, 0], [0, 3, 1], [3, 0, 1]]
    var b: IrBuilder
    for order in Orders
    {
        discard b.begin("equal", .I64, [IrType.I64, IrType.I64, IrType.I64, IrType.I64])
        let same = b.emit(.MemEqual, .I8, .I8, order[0], order[1], order[2])
        b.ret(.I64, b.emit(.ExtendU, .I64, .I64, same))
    }

    var first, second: [65] u8
    second[64] = 1
    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for order, k in Orders
        {
            var given: [4] u64
            given[order[0]] = cast(u64, ref first[0])
            given[order[1]] = cast(u64, ref second[0])
            for size in [0_u64, 64, 65]
            {
                given[order[2]] = size
                let result = variant.call(cast(u32, k), given[0], given[1], given[2], given[3])
                Swag.require(result == (size == 65 ? 0_u64 : 1))
            }
        }
    }
}

// Aligns the stack slots, in a function that calls nothing and in one that calls.
#test
{
    var b: IrBuilder
    discard b.begin("leaf", .I64, [IrType.I64])
    b.ret(.I64, 0)
    for hasCall in 2
    {
        for align in [1_u32, 2, 4, 8, 16]
        {
            discard b.begin("slots", .I64, [IrType.I64])
            discard b.slot(1, 1)
            let first = b.emit(.SlotAddress, .I64, .I64, b.slot(100, align))
            discard b.slot(3, 1)
            let second = b.emit(.SlotAddress, .I64, .I64, b.slot(8, align))
            let either = b.binary(.Or, .I64, first, second)
            let extra  = hasCall ? b.call(.Call, .I64, 0, [b.constant(.I64, 0)]) : b.constant(.I64, 0)
            b.ret(.I64, b.binary(.Or, .I64, b.binary(.And, .I64, either, b.constant(.I64, align - 1)), extra))
        }
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for i in b.module.functions.count
        {
            Swag.require(variant.call(cast(u32, i), 0, 0, 0, 0) == 0)
        }
    }
}

// Uses an offset too large for the machine.
#test
{
    var b: IrBuilder
    discard b.begin("far", .I64, [IrType.I64])
    b.ret(.I64, b.load(.I64, 0, 0x1234_5678_9ABC))
    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        let value   = 0x55AA_u64
        Swag.require(variant.call(0, cast(u64, ref value) - #wrap 0x1234_5678_9ABC, 0, 0, 0) == value)
    }
}

// Copies constants of every size, one or two at once, with vector registers in use around them.
#test
{
    const MaxSize = 200_u64
    var b: IrBuilder
    b.module.data.resize(2 * MaxSize)
    for i in b.module.data.count
    {
        b.module.data[i] = cast(u8, ((i * 0x9E37) >> 8) & 0xFF) | 1
    }

    for size in 1 to MaxSize
    {
        discard b.begin("copy", .I64, [IrType.I64, IrType.I64, IrType.I64])
        let kept = b.emit(.BitCast, .F64, .F64, 2)
        b.raw(.MemCopy, .Void, NoValue, 0, b.emit(.GlobalAddress, .I64, .I64, imm: 3), size)
        b.raw(.MemCopy, .Void, NoValue, 1, b.emit(.GlobalAddress, .I64, .I64, imm: MaxSize), size)
        b.raw(.MemZero, .Void, NoValue, b.binary(.Add, .I64, 1, b.constant(.I64, size)), NoValue, size)
        b.ret(.I64, b.emit(.BitCast, .I64, .I64, b.binary(.AddF, .F64, kept, kept)))
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for size in 1 to MaxSize
        {
            var first, second: [2 * MaxSize + 16] u8
            for i in first.count
            {
                first[i]  = 0xEE
                second[i] = 0xEE
            }

            let index = cast(u32, size - 1)
            let value = cast #bit(u64, 1.25_f64 + cast(f64, size))
            let twice = cast #bit(u64, 2.5_f64 + 2 * cast(f64, size))
            Swag.require(variant.call(index, cast(u64, ref first[8]), cast(u64, ref second[8]), value, 0) == twice)
            for i in cast(u32, first.count)
            {
                let at = i - #wrap 8
                Swag.require(first[i] == (at < size ? b.module.data[at + 3] : 0xEE))
                Swag.require(second[i] == (at < size ? b.module.data[at + MaxSize] : at < 2 * size ? 0 : 0xEE))
            }
        }
    }
}

// Branches on a comparison of ranges, whose result can also be read afterward.
#test
{
    const Sizes: [15] u64 = [0, 1, 3, 8, 13, 16, 24, 31, 32, 33, 64, 70, 128, 129, 200]

    var module: IrModule
    for isRead in [false, true]
    {
        for i in Sizes.count + 1
        {
            var b     = IrWriter.start(ref module, "branch", .I64, [.I64, .I64, .I64])
            let equal = b.addBlock()
            let other = b.addBlock()
            let size  = i < Sizes.count ? b.op(.Const, .I64, imm: Sizes[i]) : 2
            let same  = b.op(.MemEqual, .I8, 0, 1, size)
            b.branch(same, equal, other)
            b.begin(equal)
            b.ret(isRead ? b.op(.ExtendU, .I64, same) : 2)
            b.begin(other)
            b.ret(isRead ? b.op(.Add, .I64, b.op(.ExtendU, .I64, same), b.integer(.I64, 9)) : b.integer(.I64, 9))
        }
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref module, v)
        for size, i in Sizes
        {
            var left, right: [201] u8
            for at in left.count
            {
                left[at]  = cast(u8, (at * 7) & 0xFF)
                right[at] = left[at]
            }

            // The last turn changes the byte that follows the range.
            for change in size + 1
            {
                right[change] ^= 0x10
                for f in [i, Sizes.count]
                {
                    let isSame = change == size
                    let first  = variant.call(cast(u32, f), cast(u64, ref left[0]), cast(u64, ref right[0]), size, 0)
                    let second = variant.call(cast(u32, Sizes.count + 1 + f), cast(u64, ref left[0]), cast(u64, ref right[0]), size, 0)
                    Swag.require(first == (isSame ? size : 9) and second == (isSame ? 1_u64 : 9), Format.toString("% % %", size, change, f).toString())
                }

                right[change] ^= 0x10
            }
        }
    }
}

// Counts equal or unequal ranges through a comparison with zero.
#test
{
    const Sizes = [16_u64, 24, 32, 48, 128]
    var module: IrModule
    for size in Sizes
    {
        for op in [IrOp.Ne, IrOp.Eq]
        {
            var b     = IrWriter.start(ref module, "count", .I64, [.I64, .I64, .I64])
            let same  = b.op(.MemEqual, .I8, 0, 1, b.integer(.I64, size))
            let truth = b.op(op, .I8, same, b.integer(.I8, 0))
            let next  = b.op(.Add, .I64, 2, b.integer(.I64, 1))
            b.ret(b.op(.Select, .I64, next, 2, truth))
        }
    }

    for i in module.functions.count
    {
        let body = bodyOf(ref module, cast(u32, i))
        var found: bool
        for ref inst in body.insts where inst.op == .Select
        {
            found = inst.form == .Count and not body.values[inst.c].dirty
        }

        Swag.require(found)
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref module, v)
        var left, right: [128] u8
        for size, index in Sizes
        {
            for i in 2_u32
            {
                let function = cast(u32, index) * 2 + i
                for j in 2_u32
                {
                    right[size - 1] = cast(u8, j)
                    let result = variant.call(function, cast(u64, ref left[0]), cast(u64, ref right[0]), 0x1_0000_0000, 0)
                    Swag.require(result == (i == j ? 0x1_0000_0001_u64 : 0x1_0000_0000))
                }

                right[size - 1] = 0
            }
        }
    }
}

// The second vector can reach beyond the largest encodable displacement.
#test
{
    const Sizes = [16_u64, 24, 32, 48, 128]
    const Offset = 0x7FFF_FFFF_u64
    var b: IrBuilder
    for size in Sizes
    {
        discard b.begin("equalAt", .I64, [IrType.I64, IrType.I64, IrType.I64])
        let first = b.binary(.Add, .I64, 0, b.binary(.Mul, .I64, 2, b.constant(.I64, 8)))
        let other = b.binary(.Add, .I64, 1, b.constant(.I64, Offset))
        let same  = b.emit(.MemEqual, .I8, .I8, first, other, b.constant(.I64, size))
        b.ret(.I64, b.emit(.ExtendU, .I64, .I64, same))
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        var left: [152] u8
        var right: [128] u8
        let first = cast(u64, ref left[0])
        let other = cast(u64, ref right[0]) - Offset
        for size, index in Sizes
        {
            for i in 4_u64
            {
                let function = cast(u32, index)
                Swag.require(variant.call(function, first, other, i, 0) == 1)
                left[i * 8 + size - 1] = 0x80
                Swag.require(variant.call(function, first, other, i, 0) == 0)
                left[i * 8 + size - 1] = 0
            }
        }
    }
}

// Two copies can pass through the same range a cache line at a time.
// The second source may instead overlap the first target, and a third copy
// must see both updates, even when it could pair with the second one.
#test
{
    const Stride = 4163_u64
    const Bytes  = Stride * 4
    for size in [2049_u64, 2112, 4096]
    {
        for offset in [17_u64, 2 * Stride]
        {
            var b: IrBuilder
            b.module.data.resize(Bytes)
            var wanted: [Bytes] u8
            for i in Bytes
            {
                wanted[i]        = cast #wrap(u8, (i * 193) >> 3)
                b.module.data[i] = wanted[i]
            }

            discard b.begin("shift", .I64, [IrType.I64])
            let x = b.emit(.GlobalAddress, .I64, .I64, imm: 0)
            let y = b.emit(.GlobalAddress, .I64, .I64, imm: Stride)
            let z = b.emit(.GlobalAddress, .I64, .I64, imm: offset)
            let w = b.emit(.GlobalAddress, .I64, .I64, imm: 3 * Stride)
            b.raw(.MemCopy, .Void, NoValue, x, y, size)
            b.raw(.MemCopy, .Void, NoValue, y, z, size)
            b.raw(.MemCopy, .Void, NoValue, z, w, size)
            b.raw(.MemCopy, .Void, NoValue, 0, x, Bytes)
            b.ret(.I64, 0)
            Memory.copy(ref wanted[0], ref wanted[Stride], size)
            Memory.copy(ref wanted[Stride], ref wanted[offset], size)
            Memory.copy(ref wanted[offset], ref wanted[3 * Stride], size)
            for v in VariantCount
            {
                let variant = compileVariant(ref b.module, v)

                // ADD R10, 64 advances the shared byte index.
                let joined = offset == 2 * Stride and size != 2049
                let name   = Format.toString("offset % size % variant %", offset, size, v)
                Swag.require(holdsMark(ref variant.program, 0x40C2_8349) == joined, name.toString())
                var output: [Bytes] u8
                let base = cast(u64, ref output[0])
                Swag.require(variant.call(0, base, 0, 0, 0) == base)
                Swag.require(not Memory.compare(ref output, ref wanted, Bytes), name.toString())
            }
        }
    }
}
