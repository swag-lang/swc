#global if #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    private func mmap(address: maybe *void, size: u64, protection, flags, descriptor: s32, offset: s64)->maybe *void
    private func munmap(address: *void, size: u64)->s32
    private func mprotect(address: *void, size: u64, protection: s32)->s32
}

#[Swag.CallingConvention(.C)]
private alias Loop = func(*const void, *void, u64, u64)->u64

private const PageBytes = 4096_u64

private enum Access
{
    Fields           // into[i] = (from[i].x * 77 + from[i].y * 150 + from[i].z * 29) >> 8, on bytes
    ReversedPair     // into[i] = from[i].y * 2 + from[i].x, on bytes
    First            // into[i] = from[i].x, on 32 bits, where `from` starts with the field
    Second           // into[i] = from[i].x ^ from[i].y, on 32 bits
    Halved           // into[i] = from[i >> 1], on bytes
    Parts            // into[i] = from[i].z * 3 + from[i].x, on bytes 1 and 5 of elements of eight
    GuardedLoad      // if i < limit { total += from[i] }
    GuardedStore     // if from[i] < 0 { into[i] = from[i] }
}

// Writes `loop(from, into, count, limit)`, which returns a total.
private func buildAccess(module: *IrModule, access: Access)
{
    var b     = IrWriter.start(module, "loop", .I64, [.I64, .I64, .I64, .I64])
    let index = b.value(.I64)
    let total = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    b.copy(total, b.integer(.I64, 0))
    let loop  = b.addBlock()
    let yes   = b.addBlock()
    let latch = b.addBlock()
    let done  = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    switch access
    {
    case .Fields, .ReversedPair:
        const Weights: [2, 3] s32 = [[77, 150, 29], [1, 2, 0]]

        let isPair = access == .ReversedPair
        let size   = isPair ? 2_u32 : 3
        let from   = b.op(.Add, .I64, 0, b.op(.Mul, .I64, index, b.integer(.I64, size)))
        var sum    = b.integer(.I32, 0)
        for i in size
        {
            let field = isPair ? size - 1 - i : i
            let value = b.op(.ExtendU, .I32, b.op(.Load, .I8, from, imm: field))
            sum = b.op(.Add, .I32, sum, b.op(.Mul, .I32, value, b.integer(.I32, Weights[isPair ? 1 : 0, field])))
        }

        let bits = isPair ? sum : b.op(.ShrU, .I32, sum, b.integer(.I32, 8))
        b.store(.I8, b.op(.Add, .I64, 1, index), b.op(.Truncate, .I8, bits))
        b.jump(latch)
        b.begin(yes)

    case .First, .Second:
        let from  = b.op(.Add, .I64, 0, b.op(.Mul, .I64, index, b.integer(.I64, 8)))
        var value = b.op(.Load, .I32, from)
        if access == .Second
        {
            value = b.op(.Xor, .I32, value, b.op(.Load, .I32, from, imm: 4))
        }

        b.store(.I32, b.op(.Add, .I64, 1, b.op(.Mul, .I64, index, b.integer(.I64, 4))), value)
        b.jump(latch)
        b.begin(yes)

    case .Halved:
        let value = b.op(.Load, .I8, b.op(.Add, .I64, 0, b.op(.ShrU, .I64, index, b.integer(.I64, 1))))
        b.store(.I8, b.op(.Add, .I64, 1, index), value)
        b.jump(latch)
        b.begin(yes)

    case .Parts:
        let from  = b.op(.Add, .I64, 0, b.op(.Mul, .I64, index, b.integer(.I64, 8)))
        let right = b.op(.ExtendU, .I32, b.op(.Load, .I8, from, imm: 5))
        let left  = b.op(.ExtendU, .I32, b.op(.Load, .I8, from, imm: 1))
        let sum   = b.op(.Add, .I32, b.op(.Mul, .I32, right, b.integer(.I32, 3)), left)
        b.store(.I8, b.op(.Add, .I64, 1, index), b.op(.Truncate, .I8, sum))
        b.jump(latch)
        b.begin(yes)

    case .GuardedLoad:
        b.branch(b.op(.LtS, .I64, index, 3), yes, latch)
        b.begin(yes)
        let from = b.op(.Add, .I64, 0, b.op(.Mul, .I64, index, b.integer(.I64, 4)))
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendU, .I64, b.op(.Load, .I32, from))))

    case .GuardedStore:
        let offset = b.op(.Mul, .I64, index, b.integer(.I64, 4))
        let value  = b.op(.Load, .I32, b.op(.Add, .I64, 0, offset))
        b.branch(b.op(.LtS, .I32, value, b.integer(.I32, 0)), yes, latch)
        b.begin(yes)
        b.store(.I32, b.op(.Add, .I64, 1, offset), value)
    }

    b.jump(latch)
    b.begin(latch)
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, 2), loop, done)
    b.begin(done)
    b.ret(total)
}

private func compile(access: Access)->JitProgram
{
    var module: IrModule
    buildAccess(ref module, access)
    Swag.require(verifyModule(ref module).isValid())
    var body: X64.Body
    body.build(ref module, 0)
    Swag.require(body.vectorLoops.count == 1, Format.toString("access %", access).toString())
    return expect JitProgram.compile(ref module)
}

// Vectors only read and write the memory that the iterations do.
#test
{
    // A page between two others that nothing can touch.
    let pages = cast([*] u8, unwrap mmap(null, PageBytes * 3, 3, 0x22, -1, 0))
    defer discard munmap(pages, PageBytes * 3)

    let page = pages + PageBytes
    Swag.require(mprotect(pages, PageBytes, 0) == 0)
    Swag.require(mprotect(page + PageBytes, PageBytes, 0) == 0)

    for access in [Access.Fields, .ReversedPair]
    {
        let size    = access == .Fields ? 3_u64 : 2
        let program = compile(access)
        for i in PageBytes
        {
            page[i] = cast #wrap(u8, i * 37 + 250)
        }

        for count in 1_u64 until 200
        {
            // At the end of the page, then at its start.
            for from in [page + PageBytes - count * size, page]
            {
                var into: [200] u8
                discard cast(Loop, program.address(0))(from, ref into, count, 0)
                for i in count
                {
                    let x      = cast(u32, from[i * size])
                    let y      = cast(u32, from[i * size + 1])
                    let wanted = access == .Fields ? (x * 77 + y * 150 + cast(u32, from[i * size + 2]) * 29) >> 8 : x + y * 2
                    Swag.require(into[i] == cast #wrap(u8, wanted), Format.toString("access % count % element %", access, count, i).toString())
                }
            }
        }
    }

    // Half as many bytes as iterations, then elements of eight whose first byte and last two are not there.
    for access in [Access.Halved, .Parts]
    {
        let program = compile(access)
        for count in 1_u64 until 200
        {
            let size = access == .Halved ? (count + 1) / 2 : count * 8 - 3
            for from in [page + PageBytes - size, page]
            {
                var into: [200] u8
                discard cast(Loop, program.address(0))(access == .Halved ? from : from - 1, ref into, count, 0)
                for i in count
                {
                    let wanted = access == .Halved ? cast(u32, from[i / 2]) : cast(u32, from[i * 8 + 4]) * 3 + from[i * 8]
                    Swag.require(into[i] == cast #wrap(u8, wanted), Format.toString("access % count % element %", access, count, i).toString())
                }
            }
        }
    }

    // The elements after the limit do not exist.
    let numbers = cast([*] s32, page)
    for i in PageBytes / 4
    {
        numbers[i] = cast(s32, i % 100)
    }

    let load = compile(.GuardedLoad)
    for limit in 60_u64
    {
        var wanted: u64
        let from = numbers + PageBytes / 4 - limit
        for i in limit
        {
            wanted += cast(u64, from[i])
        }

        var none: u64
        Swag.require(cast(Loop, load.address(0))(from, ref none, 100, limit) == wanted)
    }

    // One element in two ends where the page does, or starts with it.
    for access in [Access.First, .Second]
    {
        let program = compile(access)
        let isBoth  = access == .Second
        for count in 1_u64 until 100
        {
            let reach = count * 2 - (isBoth ? 0_u64 : 1)
            for from in [numbers + PageBytes / 4 - reach, numbers]
            {
                var into: [100] s32
                discard cast(Loop, program.address(0))(from, ref into, count, 0)
                for i in count
                {
                    let wanted = from[i * 2] ^ (isBoth ? from[i * 2 + 1] : 0)
                    Swag.require(into[i] == wanted, Format.toString("access % count % element %", access, count, i).toString())
                }
            }
        }
    }

    // No number is negative: nothing may be written.
    let store = compile(.GuardedStore)
    Swag.require(mprotect(page, PageBytes, 1) == 0)
    discard cast(Loop, store.address(0))(page, page + PageBytes / 2, PageBytes / 8, 0)
}

// A comparison may overlap the vectors it has read, but must stay inside the range.
#test
{
    let pages = cast([*] u8, unwrap mmap(null, PageBytes * 3, 3, 0x22, -1, 0))
    defer discard munmap(pages, PageBytes * 3)
    let page = pages + PageBytes
    Swag.require(mprotect(pages, PageBytes, 0) == 0)
    Swag.require(mprotect(page + PageBytes, PageBytes, 0) == 0)

    var other: [322] u8
    for size in 1_u64 until other.count
    {
        for from in [page, page + PageBytes - size]
        {
            Swag.require(Swag.memcmp(from, ref other[0], size) == 0)
            for at in size
            {
                from[at] = 0xFF
                // The first difference decides the order even when the last one disagrees.
                if at + 1 < size { other[size - 1] = 0xFF }
                Swag.require(Swag.memcmp(from, ref other[0], size) != 0)
                Swag.require(Swag.memcmp(from, ref other[0], size) > 0)
                Swag.require(Swag.memcmp(ref other[0], from, size) < 0)
                other[size - 1] = 0
                from[at] = 0
            }
        }
    }
}
