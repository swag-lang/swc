#global internal
#global namespace X64

using Core

// Computes two square roots or two divisions of 64-bit floats at once.
//
// ```text
// m = t / (d * sqrt(d))                   s, _ = sqrt(d, e)
// ... what follows writes with `m`        m, n = (t, t) / ((d, e) * s)
// n = t / (e * sqrt(e))
// ```
//
// The processor starts few of them, and one on two lanes takes the time of one on a float. A pair needs the same
// operations on both sides up to their operands. What the second side needs moves before the first one: this is only
// done when no store in between can change it, and it cannot depend on the first side.
struct RootPairer
{
    private
    {
        target:  maybe *Body
        packer:  maybe *Packer
        nodes:   Array!{RootNode}
        moves:   Array!{u32}      // Instructions that come before the pair, as marks to follow, then in order
        isMoved: Array!{bool}     // For each instruction of the block
        isGone:  Array!{bool}
        pairs:   Array!{RootPair}
        code:    Array!{Inst}     // Instructions of the pairs
        insts:   Array!{Inst}
        moved:   Array!{u32}     // New position of each instruction
        block:   Block
    }
}

// Holds an operation on two values, `one` and `two`.
private struct RootNode
{
    one: u32
    two: u32
    a:   u32 = NoValue     // Vector of each operand
    b:   u32 = NoValue
    dst: u32     // The vector, or `NoValue` for operands that are not operations of the pair
}

// Holds the instructions to put before the one at `at`.
private struct RootPair
{
    at:    u32
    first: u32     // In `code`
    end:   u32
}

private const MaxRootDistance = 256_u32     // Instructions between the two sides
private const MaxRootNodes    = 12_u64
private const MaxRootMoves    = 64_u64
private const MaxVectorSize   = 32_u32

impl RootPairer
{
    mtd run(body: *Body, packer: *Packer)
        where .target keeps body
        where .packer keeps packer
        where ends .code
        where ends .insts
        where ends .moved
        where ends .isGone
        where ends .isMoved
        where ends .pairs
    {
        .target = body
        .packer = packer
        .pairs.clear()
        .code.clear()
        var isStarted = false
        for block in body.blocks
        {
            var count = 0_u32
            for i in block.first until block.end
            {
                count += isRoot(ref body.insts[i]) ? 1 : 0
            }

            if count < 2
            {
                continue
            }

            if not isStarted
            {
                isStarted = true
                .isGone.clear()
                .isGone.resize(body.insts.count)
                .isMoved.clear()
                .isMoved.resize(body.insts.count)
            }

            .block = block
            .pairBlock(.DivF)
            .pairBlock(.SqrtF)
        }

        if not .pairs.isEmpty()
        {
            .rebuild()
        }
    }
}

// Tells whether `inst` takes a long time.
private func isRoot(inst: *const Inst)->bool => (inst.op == .DivF or inst.op == .SqrtF) and inst.type == .F64

// Analysis.
private impl RootPairer
{
    #[Swag.Inline]
    mtd body()->*Body => unwrap .target

    mtd pairBlock(op: IrOp)
    {
        for i in .block.first until .block.end where .isFree(i, op)
        {
            for k in i + 1 until Swag.min(.block.end, i + MaxRootDistance) where .isFree(k, op)
            {
                if .pair(i, k)
                {
                    break
                }
            }
        }
    }

    mtd isFree(at: u32, op: IrOp)->bool
    {
        let inst = ref .body().insts[at]
        return inst.op == op and
               inst.type == .F64 and
               not .isGone[at] and
               not .isMoved[at] and
               .body().onlyDef(inst.dst)
    }

    // Returns the position of the instruction of the block that writes `value`, or `NoValue`.
    mtd placeOf(value: u32)->u32
    {
        if value == NoValue or not .body().onlyDef(value)
        {
            return NoValue
        }

        let at = .body().values[value].lastDef - 1
        return at >= .block.first and at < .block.end ? at : NoValue
    }

    // Makes one operation of the ones at `one` and `two`, and tells whether it did.
    mtd pair(one, two: u32)->bool
    {
        .nodes.clear()
        let body = .body()
        if .add(body.insts[one].dst, body.insts[two].dst, 0) == NoValue
        {
            return false
        }

        // Each vector made of two floats, and each float taken from the second lane, costs an instruction.
        var gain = 0_u32
        var cost = 0_u32
        for ref node in .nodes
        {
            if node.dst == NoValue
            {
                cost += 1
                continue
            }

            gain += isRoot(ref body.insts[.placeOf(node.one)]) ? 2 : 0
            cost += .isReadElsewhere(node.two) ? 1 : 0
        }

        if cost > gain or not .findMoves(one, two)
        {
            return false
        }

        .write(one)
        return true
    }

    // Finds the vector of `one` and `two`, and returns its node or `NoValue`.
    mtd add(one, two, depth: u32)->u32
    {
        const MaxDepth = 4_u32
        for ref node, i in .nodes where node.one == one and node.two == two
        {
            return cast(u32, i)
        }

        if .nodes.count == MaxRootNodes
        {
            return NoValue
        }

        var node = RootNode{one: one, two: two, dst: NoValue}
        if one != two and .hasRoot(one, 0) and .hasRoot(two, 0) and depth <= MaxDepth
        {
            let first  = .body().insts[.placeOf(one)]
            let second = .body().insts[.placeOf(two)]
            if first.op == second.op
            {
                node.a = .add(first.a, second.a, depth + 1)
                if node.a == NoValue
                {
                    return NoValue
                }

                if first.op != .SqrtF
                {
                    node.b = .add(first.b, second.b, depth + 1)
                    if node.b == NoValue
                    {
                        return NoValue
                    }
                }

                node.dst = one
            }
        }

        if not depth and node.dst == NoValue
        {
            return NoValue
        }

        .nodes.add(node)
        return cast(u32, .nodes.count - 1)
    }

    // Tells whether `value` comes from a root or a division, by operations that a vector can do.
    mtd hasRoot(value, depth: u32)->bool
    {
        const MaxDepth = 3_u32

        let at = .placeOf(value)
        if at == NoValue or .isGone[at] or .isMoved[at]
        {
            return false
        }

        let inst = ref .body().insts[at]
        if inst.type != .F64 or inst.flags != .Zero or inst.form != .None
        {
            return false
        }

        if isRoot(inst)
        {
            return true
        }

        return (inst.op == .MulF or inst.op == .AddF or inst.op == .SubF) and
               depth < MaxDepth and
               (.hasRoot(inst.a, depth + 1) or .hasRoot(inst.b, depth + 1))
    }

    // Tells whether something else than the pair reads `value`.
    mtd isReadElsewhere(value: u32)->bool
    {
        var uses = .body().values[value].uses
        for ref node in .nodes where node.dst != NoValue
        {
            let inst = ref .body().insts[.placeOf(node.two)]
            uses -= inst.a == value ? 1 : 0
            uses -= inst.op != .SqrtF and inst.b == value ? 1 : 0
        }

        return uses != 0
    }

    // Lists what the pair needs that comes after `one`, and tells whether it can all be there.
    mtd findMoves(one, two: u32)->bool
    {
        .moves.clear()
        for ref node in .nodes where node.dst != NoValue
        {
            // What reads the values of the two sides comes after the pair.
            for value in [node.one, node.two]
            {
                for at in .placeOf(value) + 1 until one
                {
                    if not .isNode(at) and .doesRead(ref .body().insts[at], value)
                    {
                        return false
                    }
                }

                for ref pair in .pairs where pair.at <= one
                {
                    for ref inst in .code[pair.first until pair.end] where .doesRead(inst, value)
                    {
                        return false
                    }
                }
            }
        }

        for ref node in .nodes where node.dst == NoValue
        {
            if not .need(node.one, one) or not .need(node.two, one)
            {
                return false
            }
        }

        // The list grows while it is read.
        var next = 0_u64
        while next < .moves.count
        {
            let at = .moves[next]
            next += 1
            if .moves.count > MaxRootMoves or not .canMove(at, one)
            {
                return false
            }

            var uses: UseList
            .body().collectUses(ref .body().insts[at], ref uses)
            for i in uses.count
            {
                if not .need(uses.items[i], one)
                {
                    return false
                }
            }
        }

        // They keep their order.
        for i in 1 until .moves.count
        {
            var k = i
            while k > 0 and .moves[k - 1] > .moves[k]
            {
                swap(ref .moves[k - 1], ref .moves[k])
                k -= 1
            }
        }

        return .moves.isEmpty() or .moves[.moves.count - 1] < two
    }

    // Adds the instruction that writes `value` when it comes after `since`.
    mtd need(value, since: u32)->bool
    {
        let body = .body()
        if body.values[value].defs != 1
        {
            // A variable must keep its value.
            for at in .block.first until .block.end where body.insts[at].dst == value
            {
                return false
            }

            return true
        }

        // What one side computes comes out of the pair.
        let at = .placeOf(value)
        if at != NoValue and .isNode(at)
        {
            return false
        }

        if at == NoValue or at < since and not .isGone[at]
        {
            return true
        }

        if .isGone[at] or .isMoved[at]
        {
            // The place of an earlier pair decides.
            return .pairPlace(at) <= since
        }

        for it in .moves where it == at
        {
            return true
        }

        .moves.add(at)
        return true
    }

    // Returns the position before which the instruction at `at` went.
    mtd pairPlace(at: u32)->u32
    {
        let value = .body().insts[at].dst
        for ref pair in .pairs
        {
            for i in pair.first until pair.end where .code[i].dst == value
            {
                return pair.at
            }
        }

        return NoValue
    }

    mtd isNode(at: u32)->bool
    {
        let value = .body().insts[at].dst
        for ref node in .nodes where node.dst != NoValue and (node.one == value or node.two == value)
        {
            return true
        }

        return false
    }

    mtd doesRead(inst: *const Inst, value: u32)->bool
    {
        var uses: UseList
        .body().collectUses(inst, ref uses)
        for i in uses.count
        {
            if uses.items[i] == value
            {
                return true
            }
        }

        return false
    }

    // Tells whether the instruction at `at` can be before the one at `place`.
    mtd canMove(at, place: u32)->bool
    {
        let body = .body()
        let inst = ref body.insts[at]
        if inst.op == .Select or
           inst.op == .Copy or
           (inst.flags & .Fused) or
           not body.onlyDef(inst.dst)
        {
            return false
        }

        // Some processors do not have every operation, and the program tests that before.
        var size = 1_u32 << sizeLog2(inst.type)
        if inst.op == .Packed
        {
            let op = vectorOpOf(cast(u32, inst.imm))
            if op > .Trunc and op != .MulAdd and op != .Extract and op != .Insert
            {
                return false
            }

            size = MaxVectorSize
        }

        let isRead = inst.op == .Load or inst.flags & (.MemA | .MemB) != .Zero
        if not isRead
        {
            return traits(inst.op) & .Pure != .Zero
        }

        for i in place until at
        {
            let other = ref body.insts[i]
            if .packer!.isBarrier(other) or
               (other.op == .Store and not .packer.areDisjoint(inst.c, size, other.c, 1_u32 << sizeLog2(other.type)))
            {
                return false
            }
        }

        return traits(inst.op) & .Pure != .Zero
    }
}

// The new code.
private impl RootPairer
{
    // Writes the pair, which goes before the instruction at `at`.
    mtd write(at: u32)
    {
        let body  = .body()
        let first = cast(u32, .code.count)
        for it in .moves
        {
            .isMoved[it] = true
            .code.add(body.insts[it])
        }

        // The operands of a node come before it.
        for ref node in .nodes
        {
            if node.dst == NoValue
            {
                let isSame = node.one == node.two
                node.dst = .emit(isSame ? .Splat : .Insert, node.one, isSame ? NoValue : node.two)
                body.values[node.one].uses += 1
                body.values[node.two].uses += isSame ? 0 : 1
                continue
            }

            let inst = body.insts[.placeOf(node.one)]
            var op   = IrVector.Sqrt
            switch inst.op
            {
            case .DivF: op = .Div
            case .MulF: op = .Mul
            case .AddF: op = .Add
            case .SubF: op = .Sub
            default:    break
            }

            node.a   = .nodes[node.a].dst
            node.b   = node.b == NoValue ? NoValue : .nodes[node.b].dst
            node.dst = .emit(op, node.a, node.b)
            body.values[node.a].uses += 1
            if node.b != NoValue
            {
                body.values[node.b].uses += 1
            }
        }

        // The floats that something else reads.
        for ref node in .nodes where node.a != NoValue
        {
            for value in [node.one, node.two]
            {
                let old  = .placeOf(value)
                let inst = body.insts[old]
                body.values[inst.a].uses -= 1
                if inst.op != .SqrtF
                {
                    body.values[inst.b].uses -= 1
                }

                .isGone[old] = true
            }
        }

        for ref node in .nodes where node.a != NoValue
        {
            for value, lane in [node.one, node.two]
            {
                if body.values[value].uses
                {
                    let detail = packedDetail(.Extract, .F64, false, cast(u8, lane))
                    .code.add(Inst{op: .Packed, type: .F64, form: .Packed, dst: value, a: node.dst, b: NoValue, c: NoValue, imm: detail})
                    body.values[node.dst].uses += 1
                }
                else
                {
                    body.values[value].defs    = 0
                    body.values[value].lastDef = 0
                }
            }
        }

        .pairs.add(RootPair{at, first, cast(u32, .code.count)})
        body.hasVectors = true
    }

    mtd emit(op: IrVector, a, b: u32)->u32
    {
        let result = .body().addTemporary(.V128)
        let detail = packedDetail(op, .F64, false, op == .Insert ? 1 : 0)
        .code.add(Inst{op: .Packed, type: .V128, form: .Packed, dst: result, a: a, b: b, c: NoValue, imm: detail})
        .body().values[result].defs = 1
        return result
    }

    // Puts the pairs in the code of the body.
    mtd rebuild()
    {
        let body = .body()
        .insts.clear()
        .moved.clear()
        .moved.resize(body.insts.count)
        for ref block in body.blocks
        {
            let first = cast(u32, .insts.count)
            for i in block.first until block.end
            {
                for ref pair in .pairs where pair.at == i
                {
                    .insts.add(.code[pair.first until pair.end])
                }

                .moved[i] = cast(u32, .insts.count)
                if not .isGone[i] and not .isMoved[i]
                {
                    .insts.add(body.insts[i])
                }
            }

            block.first = first
            block.end   = cast(u32, .insts.count)
        }

        // The positions of the comparisons in the tests change too.
        for ref inst, i in .insts
        {
            if (inst.op == .Branch or inst.op == .Select) and (inst.flags & .Fused)
            {
                inst.c = .moved[inst.c]
            }

            if inst.dst != NoValue
            {
                body.values[inst.dst].lastDef = cast(u32, i) + 1
            }
        }

        let old = #move body.insts
        body.insts = #move .insts
        .insts     = #move old
    }
}
