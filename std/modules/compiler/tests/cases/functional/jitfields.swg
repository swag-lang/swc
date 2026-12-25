#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Loops on elements of several small fields, whose sums need more bits than the fields have.

#test
{
    let source =
        """
            struct Pixel { r, g, b, a: u8 }
            struct Sound { left, right: s16 }

            var g_From: [160] Pixel
            var g_Into: [160] Pixel
            var g_Sounds: [160] Sound
            var g_Mixed: [160] Sound

            #[Swag.NoInline]
            func same(x: s32)->s32 => x

            // Fields read at several places, and each one in its own lane.
            #[Swag.NoInline]
            func blur(o, p: [*] Pixel, count: u64)
            {
                for i in count
                {
                    o[i].r = cast(u8, (cast(u32, p[i].r) + p[i + 1].r * 2_u32 + p[i + 2].r) >> 2)
                    o[i].g = cast(u8, (cast(u32, p[i].g) + p[i + 1].g * 2_u32 + p[i + 2].g) >> 2)
                    o[i].b = cast(u8, (cast(u32, p[i].b) + p[i + 1].b * 2_u32 + p[i + 2].b) >> 2)
                    o[i].a = cast(u8, (cast(u32, p[i].a) + p[i + 1].a * 2_u32 + p[i + 2].a) >> 2)
                }
            }

            // The fields come from other ones.
            #[Swag.NoInline]
            func turn(o, p: [*] Pixel, count: u64)
            {
                for i in count
                {
                    o[i].r = cast #wrap(u8, p[i].b * 3_u32 + 1)
                    o[i].g = cast #wrap(u8, p[i].g * 3_u32 + 2)
                    o[i].b = cast #wrap(u8, p[i].r * 3_u32 + 3)
                    o[i].a = cast #wrap(u8, p[i].a * 3_u32 + 4)
                }
            }

            // The numbers have a sign.
            #[Swag.NoInline]
            func mix(o, p: [*] Sound, count: u64, gain: s32)
            {
                for i in count
                {
                    o[i].left  = cast #wrap(s16, (p[i].left * #wrap gain + p[i + 1].left) >> 8)
                    o[i].right = cast #wrap(s16, (p[i].right * #wrap gain + p[i + 1].right) >> 8)
                }
            }

            // One field only counts for what it is, whatever the others hold.
            #[Swag.NoInline]
            func addField(p: [*] Pixel, count: u64)->u32
            {
                var sum = 0_u32
                for i in count
                {
                    sum += p[i].b
                }

                return sum
            }

            #main
            {
                var wrong = 0_u32
                for i in 160_u32
                {
                    let bits = i * #wrap 2654435761_u32
                    g_From[i]   = Pixel{cast(u8, bits >> 24), cast(u8, bits >> 16 & 255), cast(u8, bits >> 8 & 255), cast(u8, 255 - i)}
                    g_Sounds[i] = Sound{cast #wrap(s16, bits >> 16), cast #wrap(s16, bits)}
                }

                for count in 75_u32
                {
                    let isWide = cast(u64, count)
                    for ref o in g_Into { deref o = Pixel{9, 9, 9, 9} }
                    for ref o in g_Mixed { deref o = Sound{9, 9} }
                    blur(ref g_Into[1], ref g_From[3], isWide)
                    turn(ref g_Into[80], ref g_From[3], isWide)
                    mix(ref g_Mixed[1], ref g_Sounds[3], isWide, 300)
                    var sum = 0_u32
                    for i in 78_u32
                    {
                        let isInside = i < count
                        let a = cast([*] u8, ref g_From[i + 3])
                        let b = cast([*] u8, ref g_Into[i + 1])
                        let c = cast([*] u8, ref g_Into[i + 80])
                        for k in 4
                        {
                            let blurred = same(a[k] + a[k + 4] * 2_s32 + a[k + 8]) >> 2
                            let turned  = same(a[k == 0 ? 2 : k == 2 ? 0 : k] * 3_s32 + cast(s32, k) + 1) & 255
                            wrong += b[k] != (isInside ? blurred : 9) ? 1_u32 : 0
                            wrong += c[k] != (isInside ? turned : 9) ? 1_u32 : 0
                        }

                        let left  = same(g_Sounds[i + 3].left * 300_s32 + g_Sounds[i + 4].left) >> 8
                        let right = same(g_Sounds[i + 3].right * 300_s32 + g_Sounds[i + 4].right) >> 8
                        wrong += g_Mixed[i + 1].left != (isInside ? cast #wrap(s16, left) : 9) ? 1_u32 : 0
                        wrong += g_Mixed[i + 1].right != (isInside ? cast #wrap(s16, right) : 9) ? 1_u32 : 0
                        sum += isInside ? cast(u32, same(a[2])) : 0
                    }

                    wrong += sum != addField(ref g_From[3], isWide) ? 1_u32 : 0
                }

                Swag.print(wrong, "\\n")
            }
            """
    expectCompiledOutput(source, "0\n")
}

// Writes a loop on elements of two or four fields, whose lanes do the same work, or almost.
private struct FieldWriter
{
    dice:    IrDice
    b:       IrWriter
    small:   IrType     // Type of a field
    fields:  u32
    from:    u32     // Addresses of the elements of the current turn
    into:    u32
    outside: u32     // A number that the loop does not change
    noise:   u32     // Chances in a hundred for a lane to be different
    signs:   u32     // The same for how it extends what it reads
    turns:   u32     // The same for the field that it reads
}

private const FieldBytes = 768_u32

private impl FieldWriter
{
    mtd write(module: *IrModule)
    {
        .b = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
        let b     = ref .b
        let size  = .dice.pick([1_u32, 1, 2])
        let least = 40_s64
        .small  = size == 1 ? .I8 : .I16
        .fields = .dice.pick([2_u32, 4, 4])
        .noise  = .dice.pick([0_u32, 0, 0, 15])
        .signs  = .dice.pick([0_u32, 0, 25])
        .turns  = .dice.pick([0_u32, 0, 25])
        let from  = b.op(.SlotAddress, .I64, b.slot(FieldBytes, 16))
        let into  = b.op(.SlotAddress, .I64, b.slot(FieldBytes, 16))
        let index = b.value(.I64)
        let loop  = b.addBlock()
        let next  = b.addBlock()
        let done  = b.addBlock()
        for at in FieldBytes / 8
        {
            let mixed = b.op(.Mul, .I64, b.op(.Xor, .I64, at & 1, b.integer(.I64, cast(s64, at) * 0x1234_5679)), b.integer(.I64, 0x1E37_79B9_7F4A_7C15))
            b.store(.I64, from, mixed, at * 8)
            b.store(.I64, into, b.integer(.I64, 0), at * 8)
        }

        .outside = b.op(.Truncate, .I32, 2)
        let start = b.integer(.I64, 0)
        let one   = b.integer(.I64, 1)
        let count = b.op(.Add, .I64, b.op(.And, .I64, 3, b.integer(.I64, 7)), b.integer(.I64, least))
        b.copy(index, start)
        b.jump(loop)
        b.begin(loop)
        let offset = b.op(.Mul, .I64, index, b.integer(.I64, size * .fields))
        .from = b.op(.Add, .I64, from, offset)
        .into = b.op(.Add, .I64, into, offset)
        let pattern = .dice.next()
        for lane in .fields
        {
            var same  = IrDice{pattern}
            let whole = .expression(ref same, lane, 0)
            b.store(.small, .into, b.op(.Truncate, .small, whole), lane * size)
        }

        let update = b.op(.Add, .I64, index, one)
        b.copy(index, update)
        b.branch(b.op(.LtU, .I64, update, count), loop, next)
        b.begin(next)
        let sum = b.value(.I64)
        b.copy(sum, one)
        for at in FieldBytes / 8
        {
            b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 0x100000001B3)), b.op(.Load, .I64, into, 0, at * 8)))
        }

        b.jump(done)
        b.begin(done)
        b.ret(sum)
    }

    // Returns what field `lane` computes. `same` draws the same choices for each one.
    mtd expression(same: *IrDice, lane, depth: u32)->u32
    {
        const Ops: [7] IrOp = [.Add, .Add, .Sub, .Mul, .And, .Or, .Xor]
        let b           = ref .b
        let kind        = same.below(depth < 3 ? 9 : 3)
        let number      = 1 + same.below(300)
        let choice      = same.next()
        let isDifferent = .dice.chance(.noise)
        switch kind
        {
        case 0, 1:
            let size  = .small == .I8 ? 1_u32 : 2
            let field = .dice.chance(.turns) ? .dice.below(.fields) : choice & 7 ? lane : .fields - 1 - lane
            let place = (cast(u32, choice >> 8) % 3 * .fields + field) * size
            let sign  = (choice >> 16 & 1) != 0 ? IrOp.ExtendS : .ExtendU
            return b.op(.dice.chance(.signs) ? .ExtendU : sign, .I32, b.op(.Load, .small, .from, 0, place))

        case 2:
            return choice & 3 ? b.integer(.I32, number) : .outside

        case 3:
            let shift = isDifferent ? 1 + .dice.below(8) : 1 + cast(u32, choice % 8)
            return b.op(choice >> 8 & 1 ? .ShrU : .ShrS, .I32, .expression(same, lane, depth + 1), b.integer(.I32, shift))
        }

        let a = .expression(same, lane, depth + 1)
        let c = .expression(same, lane, depth + 1)
        return b.op(isDifferent ? .dice.pick(Ops) : Ops[choice % Ops.count], .I32, a, c)
    }
}

// The fields of an element give the same numbers in one vector, whatever the size of their lanes.
#test
{
    let seeds = seedCount(1200)
    var mixed = 0_u32
    for seed in seeds
    {
        var module: IrModule
        var writer = FieldWriter{dice: IrDice{seed}, b: IrWriter{ref module, 0, 0}, small: .I8}
        writer.write(ref module)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        let source = module
        optimizeModule(ref module)
        Swag.require(checkModule(ref module, ref source), Format.toString("seed %", seed).toString())

        var body: X64.Body
        body.build(ref module, 0)
        for ref op in body.vectorOps where op.shape == .Widen or op.shape == .Narrow
        {
            mixed += 1
            break
        }
    }

    Swag.require(mixed > seeds / 10, Format.toString("only % loops", mixed).toString())
}
