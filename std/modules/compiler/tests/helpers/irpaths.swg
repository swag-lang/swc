#global internal

using Core

// Builds a small random function whose variables hold few constants, and are only written on some of its
// paths: chains of exits, merges of merges, and conditions that a later block tests.
//
// A block only reads a variable that every path to it has written.
struct PathBuilder
{
    writer:   IrWriter
    state:    u64
    vars:     Array!{u32}
    assigned: Array!{u64}     // Variables that every path to each block has written, as a bit set
}

private const PathConstants: [8] s64 = [0, 1, 0, 1, 2, 7, 127, -1]

// Adds `paths(x, y, z, w)` to `module`.
func buildPaths(module: *IrModule, seed: u64)
{
    var builder = PathBuilder{writer: IrWriter.start(module, "paths", .I64, [.I64, .I64, .I64, .I64])}
    builder.build(seed)
}

impl PathBuilder
{
    private mtd build(seed: u64)
    {
        const Types: [6] IrType = [.I64, .I32, .I64, .I8, .I16, .I32]

        .state = seed * #wrap 0x9E37_79B9_7F4A_7C15 + #wrap 0x5DEE_CE66_D123_4567
        let b = ref .writer

        // The total comes first and the flags last.
        .vars.add(b.value(.I64))
        let type = Types[.random(6)]
        for _ in 2 + .random(3)
        {
            .vars.add(b.value(.random(4) ? type : Types[.random(6)]))
        }

        for _ in .random(3)
        {
            .vars.add(b.value(.I8))
        }

        // The last block goes back to the second one some times.
        let count  = 4 + .random(11)
        let fuel   = b.value(.I64)
        let isLoop = .random(3) == 0
        .assigned.resize(count)
        .assigned.fill(Swag.U64.Max)
        .assigned[0] = 1
        for _ in 1_u32 until count
        {
            discard b.addBlock()
        }

        b.copy(.vars[0], b.integer(.I64, 17))
        b.copy(fuel, b.integer(.I64, .random(4)))
        for k in count
        {
            if k
            {
                b.begin(k)
            }

            for _ in .random(4)
            {
                .write(k)
            }

            if k + 1 == count
            {
                break
            }

            // Without another way to the next block, only a loop would reach it, and nothing be known there.
            let first = .assigned[k + 1] == Swag.U64.Max ? k + 1 : .target(k, count)
            if .random(4) == 0
            {
                b.jump(first)
                .assigned[first] &= .assigned[k]
                continue
            }

            let second = .target(k, count)
            b.branch(.condition(k), first, second)
            .assigned[first]  &= .assigned[k]
            .assigned[second] &= .assigned[k]
        }

        let last = count - 1
        if isLoop
        {
            // The first block gives what every path to the second one has.
            let done = b.addBlock()
            .assigned.add(.assigned[last])
            b.copy(fuel, b.op(.Sub, .I64, fuel, b.integer(.I64, 1)))
            b.branch(b.op(.LtS, .I64, b.integer(.I64, 0), fuel), 1, done)
            b.begin(done)
        }

        for i in 1 until cast(u32, .vars.count)
        {
            if .assigned[last] & (1_u64 << i)
            {
                .observe(.vars[i])
            }
        }

        b.ret(.vars[0])
    }

    private mtd random(count: u32)->u32
    {
        .state ^= .state << 13
        .state ^= .state >> 7
        .state ^= .state << 17
        return cast(u32, (.state >> 20) % count)
    }

    private mtd const typeOf(value: u32)->IrType => .writer.module.functions[.writer.index].values[value]

    // Returns one of the next blocks, often a near one or the last.
    private mtd target(block, count: u32)->u32
    {
        let left = count - 1 - block
        return .random(4) == 0 ? count - 1 : block + 1 + .random(Math.min(left, .random(2) ? 2_u32 : 5))
    }

    // Returns a variable of `type` that holds something in `block`, or `NoValue`.
    private mtd known(block: u32, type: IrType)->u32
    {
        for _ in 6
        {
            let i = 1 + .random(cast(u32, .vars.count - 1))
            if .assigned[block] & (1_u64 << i) and .typeOf(.vars[i]) == type
            {
                return .vars[i]
            }
        }

        return NoValue
    }

    private mtd observe(value: u32)
    {
        let b    = ref .writer
        let wide = .typeOf(value) == .I64 ? value : b.op(.ExtendU, .I64, value)
        b.copy(.vars[0], b.op(.Add, .I64, b.op(.Mul, .I64, .vars[0], b.integer(.I64, 31)), wide))
    }

    private mtd constant(type: IrType)->u32 => .writer.integer(type, PathConstants[.random(8)])

    // Returns a truth value.
    private mtd condition(block: u32)->u32
    {
        const Compares: [6] IrOp = [.Eq, .Ne, .LtS, .LtU, .LeS, .LeU]

        let b    = ref .writer
        let kind = .random(8)
        if kind < 2
        {
            let flag = .known(block, .I8)
            if flag != NoValue
            {
                return b.op(.Ne, .I8, flag, b.integer(.I8, 0))
            }
        }

        let type  = kind < 5 ? .typeOf(.vars[1]) : IrType.I64
        let value = kind < 5 ? .known(block, type) : NoValue
        if value != NoValue
        {
            return b.op(Compares[.random(6)], type, value, .constant(type))
        }

        let low = b.op(.And, .I64, .random(4), b.integer(.I64, 1 + .random(3)))
        return b.op(Compares[.random(6)], .I64, low, .constant(.I64))
    }

    // Writes one of the variables, or adds one to the total.
    private mtd write(block: u32)
    {
        let b      = ref .writer
        let index  = 1 + .random(cast(u32, .vars.count - 1))
        let target = .vars[index]
        let type   = .typeOf(target)
        let source = .known(block, type)
        let kind   = .random(10)
        if kind < 2 and source != NoValue
        {
            .observe(source)
            return
        }

        if kind < 4 and source != NoValue
        {
            const Ops: [4] IrOp = [.Add, .Xor, .And, .Or]
            b.copy(target, kind == 2 ? source : b.op(Ops[.random(4)], type, source, .constant(type)))
        }
        else if type == .I8 and kind < 7
        {
            b.copy(target, .condition(block))
        }
        else if kind == 4
        {
            b.copy(target, .constant(type))
        }
        else
        {
            b.emit({op: .Const, type: type, dst: target, imm: zeroExtendTo(type, PathConstants[.random(8)])})
        }

        .assigned[block] |= 1_u64 << index
    }
}

private func zeroExtendTo(type: IrType, value: s64)->u64
{
    let bits = cast #bit(u64, value)
    return type == .I8 ? bits & 0xFF : type == .I16 ? bits & 0xFFFF : type == .I32 ? bits & 0xFFFF_FFFF : bits
}
