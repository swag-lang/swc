#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

#[Swag.CallingConvention(.C)]
private alias Loop = func(*const void, *void, u64, u64)

private enum WeaveShape
{
    Whole      // Each element of the group, once
    Gap        // The last one is missing
    Twice      // The last one replaces the first
    Reread     // Reads the first element again after its store
    Late       // Reads the second byte again after the first store
}

private const Constant = 0xA5_u64

// Writes `loop(from, into, value, count)`. Each iteration reads two bytes, `step` bytes further each
// time, and writes `stride` neighbor elements, from element `first` on, each in its own way.
private func buildWeave(module: *IrModule, shape: WeaveShape, type: IrType, stride, step, first, seed: u32)
{
    let size  = type == .I8 ? 1_u32 : 2
    var b     = IrWriter.start(module, "loop", .Void, [.I64, .I64, .I64, .I64])
    let index = b.value(.I64)
    let value = b.op(.Truncate, type, 2)
    b.copy(index, b.integer(.I64, 0))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let from = b.op(.Add, .I64, 0, b.op(.Mul, .I64, index, b.integer(.I64, step)))
    let into = b.op(.Add, .I64, 1, b.op(.Mul, .I64, index, b.integer(.I64, stride * size)))
    let x    = b.op(.Load, .I8, from)
    var y    = b.op(.Load, .I8, b.op(.Add, .I64, from, b.integer(.I64, 1)))
    let left = b.op(.ExtendU, .I32, x)
    for i in stride
    {
        if shape == .Gap and i == stride - 1
        {
            continue
        }

        var element = shape == .Twice and i == stride - 1 ? 0_u32 : i
        element = (element + first) % stride
        var result: u32
        switch (i + seed) % 5
        {
        case 0:
            let right = b.op(.ExtendU, .I32, y)
            let sum   = b.op(.Add, .I32, b.op(.Mul, .I32, left, b.integer(.I32, 300)), right)
            result = b.op(.Truncate, type, b.op(.ShrU, .I32, sum, b.integer(.I32, 1)))

        case 1:
            result = type == .I8 ? y : b.op(.ExtendU, type, y)

        case 2:
            result = b.integer(type, Constant)

        case 3:
            result = value

        case 4:

            // Lanes of one byte would need too many registers for four elements.
            let test = stride < 4 ? b.op(.LtU, .I8, x, y) : b.op(.LtU, .I32, left, b.op(.ExtendU, .I32, y))
            result = type == .I8 ? test : b.op(.ExtendU, type, test)
        }

        let place = b.op(.Add, .I64, into, b.integer(.I64, element * size))
        b.store(type, place, result)
        if shape == .Late and not i
        {
            y = b.op(.Load, .I8, b.op(.Add, .I64, from, b.integer(.I64, 1)))
        }

        if shape == .Reread and not i
        {
            let again = b.op(.ExtendU, .I32, b.op(.Load, .I8, from))
            b.store(type, b.op(.Add, .I64, into, b.integer(.I64, ((first + 1) % stride) * size)), b.op(.Truncate, type, again))
        }
    }

    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, 3), loop, done)
    b.begin(done)
    b.ret(NoValue)
}

private func put(bytes: [*] u8, element: u64, size: u32, bits: u32)
{
    bytes[element * size] = cast #wrap(u8, bits)
    if size == 2
    {
        bytes[element * size + 1] = cast #wrap(u8, bits >> 8)
    }
}

// Does the same one element at a time.
private func weave(from: [*] const u8, into: [*] u8, value: u32, count: u64, size, stride, step, first, seed: u32, isLate: bool)
{
    for i in count
    {
        let x = cast(u32, from[i * step])
        var y = cast(u32, from[i * step + 1])
        for k in stride
        {
            var bits: u32
            switch (k + seed) % 5
            {
            case 0: bits = (x * 300 + y) >> 1
            case 1: bits = y
            case 2: bits = Constant
            case 3: bits = value
            case 4: bits = x < y ? 1_u32 : 0
            }

            put(into, i * stride + (k + first) % stride, size, bits)
            if isLate and not k
            {
                y = cast(u32, from[i * step + 1])
            }
        }
    }
}

// Writes `loop(from, into, value, count)`. Each iteration mixes `stride` neighbor elements with others of `from`, one
// by one from element `first` on. It reads the element `ahead` further just before it writes one.
private func buildMix(module: *IrModule, type: IrType, stride, first, ahead: u32)
{
    let size  = type == .I8 ? 1_u32 : 2
    var b     = IrWriter.start(module, "loop", .Void, [.I64, .I64, .I64, .I64])
    let index = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let distance = b.op(.Mul, .I64, index, b.integer(.I64, stride * size))
    let from     = b.op(.Add, .I64, 0, distance)
    let into     = b.op(.Add, .I64, 1, distance)
    let factor   = b.op(.ExtendU, .I32, b.op(.Load, .I8, from))
    for i in stride
    {
        let place = b.op(.Add, .I64, into, b.integer(.I64, (i + first) % stride * size))
        let next  = b.op(.Add, .I64, into, b.integer(.I64, (i + first + ahead) % stride * size))
        let other = b.op(.Add, .I64, from, b.integer(.I64, i * size))
        let left  = b.op(.ExtendU, .I32, b.op(.Load, type, next))
        let right = b.op(.ExtendU, .I32, b.op(.Load, type, other))
        let sum   = b.op(.Add, .I32, b.op(.Mul, .I32, left, factor), right)
        b.store(type, place, b.op(.Truncate, type, b.op(.ShrU, .I32, sum, b.integer(.I32, 3))))
    }

    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, 3), loop, done)
    b.begin(done)
    b.ret(NoValue)
}

private func readElement(bytes: [*] const u8, element: u64, size: u32)->u32
{
    let low = cast(u32, bytes[element * size])
    return size == 1 ? low : low | cast(u32, bytes[element * size + 1]) << 8
}

// Does the same one element at a time.
private func mix(from: [*] const u8, into: [*] u8, count: u64, size, stride, first, ahead: u32)
{
    for i in count
    {
        let factor = cast(u32, from[i * stride * size])
        for k in stride
        {
            let left  = readElement(into, i * stride + (k + first + ahead) % stride, size)
            let right = readElement(from, i * stride + k, size)
            put(into, i * stride + (k + first) % stride, size, (left * #wrap factor + #wrap right) >> 3)
        }
    }
}

private func countLoops(module: *IrModule)->u64
{
    var body: X64.Body
    body.build(module, 0)
    return body.vectorLoops.count
}

private const Bytes = 1024

// The neighbor elements that a loop writes one by one, in any order, and nothing past the last one.
#test
{
    for kind in 4
    {
        let type   = kind == 3 ? IrType.I16 : .I8
        let size   = kind == 3 ? 2_u32 : 1
        let stride = kind == 3 ? 2_u32 : cast(u32, kind) + 2
        for step in [1_u32, 3]
        {
            for first in stride
            {
                for seed in 10_u32
                {
                    // The second half reads a byte after a store.
                    let isLate = seed >= 5
                    let name   = Format.toString("size % stride % step % first % seed %", size, stride, step, first, seed)
                    var module: IrModule
                    buildWeave(ref module, isLate ? WeaveShape.Late : .Whole, type, stride, step, first, seed)
                    Swag.require(countLoops(ref module) == 1, name.toString())
                    let program = expect JitProgram.compile(ref module)
                    for count in [1_u64, 2, 7, 8, 9, 16, 17, 31, 33, 50, 64, 100]
                    {
                        // The two arrays apart, then the same one at several distances.
                        for distance in [512_u64, 0, 1, 2, 3, 4, 5, 9, 24, 40]
                        {
                            var bytes, wanted: [Bytes] u8
                            for i in Bytes
                            {
                                bytes[i] = cast #wrap(u8, i * 167 + (i >> 5))
                            }

                            wanted = bytes
                            for isAfter in [false, true]
                            {
                                let from = isAfter ? distance : 0_u64
                                let into = isAfter ? 0_u64 : distance
                                discard cast(Loop, program.address(0))(ref bytes[from], ref bytes[into], 0x1C7, count)
                                weave(ref wanted[from], ref wanted[into], 0x1C7, count, size, stride, step, first, seed, isLate)
                                Swag.require(bytes == wanted, name.toString())
                            }
                        }
                    }
                }
            }
        }
    }
}

// The neighbor elements that a loop changes one by one. They can only be together when it reads each before it writes it.
#test
{
    for kind in 4
    {
        let type   = kind == 3 ? IrType.I16 : .I8
        let size   = kind == 3 ? 2_u32 : 1
        let stride = kind == 3 ? 2_u32 : cast(u32, kind) + 2
        for first in stride
        {
            for ahead in stride
            {
                let name = Format.toString("size % stride % first % ahead %", size, stride, first, ahead)
                var module: IrModule
                buildMix(ref module, type, stride, first, ahead)
                Swag.require(countLoops(ref module) == (ahead == 0 ? 1_u64 : 0), name.toString())
                let program = expect JitProgram.compile(ref module)
                for count in [1_u64, 2, 7, 8, 9, 16, 17, 33, 64, 100]
                {
                    for distance in [512_u64, 0, 1, 2, 3, 4, 5, 9, 24, 40]
                    {
                        var bytes, wanted: [Bytes] u8
                        for i in Bytes
                        {
                            bytes[i] = cast #wrap(u8, i * 167 + (i >> 5))
                        }

                        wanted = bytes
                        for isAfter in [false, true]
                        {
                            let from = isAfter ? distance : 0_u64
                            let into = isAfter ? 0_u64 : distance
                            discard cast(Loop, program.address(0))(ref bytes[from], ref bytes[into], 0, count)
                            mix(ref wanted[from], ref wanted[into], count, size, stride, first, ahead)
                            Swag.require(bytes == wanted, name.toString())
                        }
                    }
                }
            }
        }
    }
}

// Nothing joins elements that are not all there, or that something writes or reads twice.
#test
{
    for shape in [WeaveShape.Gap, .Twice]
    {
        for stride in 3_u32 until 5
        {
            var module: IrModule
            buildWeave(ref module, shape, .I8, stride, 1, 0, 0)
            Swag.require(countLoops(ref module) == 0)
        }
    }

    var module: IrModule
    buildWeave(ref module, .Reread, .I8, 3, 3, 0, 0)
    Swag.require(countLoops(ref module) == 0)
}

private enum TransferKind
{
    WriteBytes
    ReadBytes
    Swap
}

// Transfer each integer by taking it apart, assembling the bytes or swapping a whole load.
private func buildTransfer(module: *IrModule, type: IrType, size: u32, kind: TransferKind, isSwap: bool)
{
    var b     = IrWriter.start(module, "transfer", .Void, [.I64, .I64, .I64, .I64])
    let index = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let offset = b.op(.Mul, .I64, index, b.integer(.I64, size))
    let from   = b.op(.Add, .I64, 0, offset)
    let into   = b.op(.Add, .I64, 1, offset)
    switch kind
    {
    case .WriteBytes:
        let value = b.op(.Load, type, from)
        for i in size
        {
            let shift = (isSwap ? size - 1 - i : i) * 8
            let part  = shift ? b.op(.ShrU, type, value, b.integer(type, shift)) : value
            b.store(.I8, b.op(.Add, .I64, into, b.integer(.I64, i)), b.op(.Truncate, .I8, part))
        }

    case .ReadBytes:
        var value = NoValue
        for i in size
        {
            let at    = b.op(.Add, .I64, from, b.integer(.I64, isSwap ? size - 1 - i : i))
            let part  = b.op(.ExtendU, type, b.op(.Load, .I8, at))
            let moved = i ? b.op(.Shl, type, part, b.integer(type, i * 8)) : part
            value = i ? b.op(.Or, type, value, moved) : moved
        }

        b.store(type, into, value)

    case .Swap:
        b.store(type, into, b.op(.SwapBytes, type, b.op(.Load, type, from)))
    }

    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, 3), loop, done)
    b.begin(done)
    b.ret(NoValue)
}

#test
{
    for type in [IrType.I16, .I32, .I64]
    {
        let size = type == .I16 ? 2_u32 : type == .I32 ? 4 : 8
        for isSwap in [false, true]
        {
            for kind in [TransferKind.WriteBytes, .ReadBytes, .Swap] where kind != .Swap or (type != .I16 and isSwap)
            {
                var module: IrModule
                buildTransfer(ref module, type, size, kind, isSwap)
                Swag.require(verifyModule(ref module).isValid())
                Swag.require(countLoops(ref module) == 1)
                let program = expect JitProgram.compile(ref module)
                for count in [1_u64, 7, 8, 15, 16, 17, 61]
                {
                    for distance in [0_u64, 1, 7, 23, 512]
                    {
                        var bytes, wanted: [Bytes] u8
                        for i in Bytes
                        {
                            bytes[i] = cast #wrap(u8, i * 167 + (i >> 5))
                        }

                        wanted = bytes
                        for i in count
                        {
                            var lane: [8] u8
                            for k in size { lane[k] = wanted[i * size + k] }
                            for k in size { wanted[distance + i * size + k] = lane[isSwap ? size - 1 - k : k] }
                        }

                        discard cast(Loop, program.address(0))(ref bytes[0], ref bytes[distance], 0, count)
                        Swag.require(bytes == wanted)
                    }
                }
            }
        }
    }
}

// Read either quadword of a pair, in order, even when the output overlaps the pairs.
#test
{
    for type in [IrType.I64, .F64]
    {
        for field in [0_u64, 1]
        {
            var module: IrModule
            var b     = IrWriter.start(ref module, "take", .Void, [.I64, .I64, .I64, .I64])
            let index = b.value(.I64)
            b.copy(index, b.integer(.I64, 0))
            let loop = b.addBlock()
            let done = b.addBlock()
            b.jump(loop)
            b.begin(loop)
            let from  = b.op(.Add, .I64, 0, b.op(.Mul, .I64, index, b.integer(.I64, 16)))
            let into  = b.op(.Add, .I64, 1, b.op(.Mul, .I64, index, b.integer(.I64, 8)))
            let place = b.op(.Add, .I64, from, b.integer(.I64, field * 8))
            b.store(type, into, b.op(.Load, type, place))
            b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
            b.branch(b.op(.LtU, .I64, index, 3), loop, done)
            b.begin(done)
            b.ret(NoValue)
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(countLoops(ref module) == 1)
            let program = expect JitProgram.compile(ref module)
            for count in 1_u64 to 61
            {
                for distance in [0_u64, 1, 2, 3, 5, 13, 128]
                {
                    var values, wanted: [192] u64
                    for i in values.count
                    {
                        values[i] = cast(u64, i) * #wrap 0x9E37_79B9_7F4A_7C15
                    }

                    wanted = values
                    for i in count
                    {
                        wanted[distance + i] = wanted[i * 2 + field]
                    }

                    discard cast(Loop, program.address(0))(ref values[0], ref values[distance], 0, count)
                    Swag.require(values == wanted)
                }
            }
        }
    }
}
