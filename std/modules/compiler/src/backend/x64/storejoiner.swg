#global internal
#global namespace X64

using Core

// Writes neighbor integers in memory at once.
//
// ```text
// p[0] = v            p[0] = 1            p.x = q.x
// p[1] = v >> 8       p[1] = 0            p.y = q.y
// p[2] = v >> 16
// p[3] = v >> 24      each group is one store
// ```
//
// What the stores write must be the parts of one integer: constants, places next to each other in memory, the bytes of
// a value in either order, or a bitwise operation on them. The last store of a group does the work of all of them, and
// the instructions that computed the parts change in place.
struct StoreJoiner
{
    private
    {
        target:    maybe *Body
        accesses:  maybe *Packer       // Tells which ones cannot meet
        first:     u32                 // First instruction of the block
        isLast:    bool                // After vectorization
        size:      u32                 // Size of each part, in bytes
        count:     u32                 // Number of parts
        parts:     [MaxJoined] u32     // The stores, in the order of their addresses
        nodes:     [MaxJoinNodes] JoinNode
        reads:     [MaxJoinNodes * MaxJoined] u32     // The loads that a node replaces, `count` for each node
        nodeCount: u32
        released:  Array!{u32}     // Values that lose a use
    }
}

private enum JoinShape: u8
{
    Constant     // `imm`
    Value        // `value`, whose bytes go in the other order when `isSwapped` is set
    Load         // The instruction at `at` reads the first address
    Binary       // The instruction at `at` works on nodes `a` and `b`
}

private struct JoinNode
{
    shape:     JoinShape
    isSwapped: bool
    at:        u32
    a, b:      u32
    value:     u32
    imm:       u64
}

// Tells what the store of a part writes.
private struct JoinPart
{
    value: u32 = NoValue     // Or `imm`
    imm:   u64
}

private struct JoinParts
{
    items: [MaxJoined] JoinPart
}

private const MaxJoined     = 8_u32
private const MaxJoinNodes  = 6_u32
private const MaxJoinRegion = 96_u32     // Instructions between the first access of a group and its store

impl StoreJoiner
{
    // Before vectorization, join only loop stores that make whole lanes. Afterwards try every width.
    mtd run(body: *Body, packer: *Packer, isLast: bool)
        where .accesses keeps packer
        where .target keeps body
        where ends .released
    {
        .target   = body
        .accesses = packer
        .isLast   = isLast
        for block in body.blocks where isLast or block.depth
        {
            .first = block.first
            var i = block.end
            while i > block.first
            {
                i -= 1
                if isPart(ref body.insts[i])
                {
                    .join(i)
                }
            }
        }
    }
}

private impl StoreJoiner
{
    #[Swag.Inline]
    {
        mtd const body()->*Body     => unwrap .target
        mtd const packer()->*Packer => unwrap .accesses
    }

    // Joins the store at `at` with some that come before, if it is the last one of a group.
    mtd join(at: u32)
    {
        let body = .body()
        let last = body.insts[at]
        let home = body.addresses[last.c]
        .size = 1_u32 << sizeLog2(last.type)

        // The latest store of each place around, the one at `at` in the middle.
        var near: [MaxJoined * 2] u32
        near[MaxJoined] = at + 1
        var found = 0_u32
        let start = at - .first > MaxJoinRegion ? at - MaxJoinRegion : .first
        var i     = at
        while i > start
        {
            i -= 1
            let inst = ref body.insts[i]
            if isPart(inst) and
               1_u32 << sizeLog2(inst.type) == .size and
               hasSameBase(ref body.addresses[inst.c], ref home) and
               (.isLast or body.addresses[inst.c].object == home.object)
            {
                let step = body.addresses[inst.c].disp - #wrap home.disp
                let slot = step / cast(s64, .size) + MaxJoined
                if step % cast(s64, .size) == 0 and
                   slot >= 0 and
                   slot < MaxJoined * 2 and
                   not near[slot]
                {
                    near[slot] = i + 1
                    found      += 1
                }
            }
            else if .packer().isBarrier(inst)
            {
                break
            }
        }

        if not found
        {
            return
        }

        var total = MaxJoined
        while total > .size
        {
            .count = total / .size
            if .count > found + 1 or (not .isLast and total == 8 and .size != 1)
            {
                total /= 2
                continue
            }

            for shift in .count
            {
                if .takeParts(ref near[MaxJoined - shift]) and .tryJoin(at)
                {
                    return
                }
            }

            total /= 2
        }
    }

    mtd takeParts(near: [*] const u32)->bool
    {
        for k in .count
        {
            if not near[k]
            {
                return false
            }

            .parts[k] = near[k] - 1
        }

        return true
    }

    mtd tryJoin(at: u32)->bool
    {
        var values: JoinParts
        for k in .count
        {
            let store = ref .body().insts[.parts[k]]
            if store.flags & .ImmB
            {
                values.items[k].imm = store.imm
            }
            else
            {
                values.items[k].value = store.b
            }
        }

        .nodeCount = 0
        let root = .plan(ref values, at, 0)
        if root == NoValue or
           (not .isLast and not .isLane(ref .nodes[root])) or
           (.nodes[root].shape == .Constant and not .fits(.nodes[root].imm)) or
           not .isLegal(at)
        {
            return false
        }

        .write(root, at)
        return true
    }

    // The bytes of a whole integer can be copied or shuffled as one lane.
    mtd isLane(node: *const JoinNode)->bool
    {
        let size = .size * .count
        if node.shape == .Value and (node.isSwapped or size != 4)
        {
            return .body().values[node.value].type == .typeOf(size)
        }

        return size == 4 and node.shape != .Constant
    }

    // Tells whether an instruction can hold the constant.
    mtd fits(imm: u64)->bool
    {
        let number = cast #bit (s64, imm)
        return .size * .count < 8 or (number >= Swag.S32.Min and number <= Swag.S32.Max)
    }

    mtd typeOf(size: u32)->IrType => size == 1 ? .I8 : size == 2 ? .I16 : size == 4 ? .I32 : .I64

    mtd addNode(node: JoinNode)->u32
    {
        if .nodeCount == MaxJoinNodes
        {
            return NoValue
        }

        .nodes[.nodeCount] = node
        .nodeCount         += 1
        return .nodeCount - 1
    }

    // Returns the only instruction that computes `value`, when nothing else reads it and it is in the block, before `at`.
    mtd innerDef(value, at: u32)->maybe *Inst
    {
        let info = ref .body().values[value]
        if info.uses != 1 or
           info.defs != 1 or
           info.lastDef <= .first or
           info.lastDef > at or
           at - info.lastDef > MaxJoinRegion
        {
            return null
        }

        let def = ref .body().insts[info.lastDef - 1]
        return def.dst == value and def.form == .None ? def : null
    }

    // Finds how to compute at once what instructions before `at` read, one for each part. Returns a node, or `NoValue`.
    mtd plan(values: *const JoinParts, at, depth: u32)->u32
    {
        const MaxDepth = 2_u32

        // Constants.
        let bits       = .size * 8
        var imm        = 0_u64
        var isConstant = true
        for k in .count
        {
            isConstant = isConstant and values.items[k].value == NoValue
            imm        |= (values.items[k].imm & Swag.U64.Max >> (64 - bits)) << (k * bits)
        }

        if isConstant
        {
            return .addNode({shape: .Constant, imm: .size * .count == 4 ? cast #bit (u64, cast(s64, cast #bit (s32, cast(u32, imm)))) : imm})
        }

        for k in .count where values.items[k].value == NoValue
        {
            return NoValue
        }

        let node = .planValue(values)
        if node != NoValue
        {
            return node
        }

        let def = .innerDef(values.items[0].value, at)
        if not def or sizeLog2(def.type) != sizeLog2(.typeOf(.size))
        {
            return NoValue
        }

        switch def.op
        {
        case .Load: return .planLoad(values, at)
        case .And, .Or, .Xor: return depth == MaxDepth ? NoValue : .planBinary(values, at, depth)
        default:    return NoValue
        }
    }

    // Finds the bytes of one value. The first part, or the last one when they are in the other order, is read from an
    // instruction that shifts the value.
    mtd planValue(values: *const JoinParts)->u32
    {
        var source = NoValue
        var shifts:  [MaxJoined] u64
        var shifted: [MaxJoined] u32
        for k in .count
        {
            var value = values.items[k].value
            var def   = .body().onlyDef(value)
            if def and def.op == .Truncate and def.form == .None
            {
                value = def.a
                def   = .body().onlyDef(value)
            }

            shifted[k] = value
            if def and def.op == .ShrU and def.form == .None and def.flags == .ImmB
            {
                shifts[k] = def.imm
                value     = def.a
            }

            if source != NoValue and value != source
            {
                return NoValue
            }

            source = value
        }

        let info = ref .body().values[source]
        let bits = .size * 8_u64
        if info.defs != 1 or isFloat(info.type) or info.type >= .V128
        {
            return NoValue
        }

        let isSwapped = shifts[0] > shifts[1]
        let least     = isSwapped ? .count - 1 : 0
        if (isSwapped and .size != 1) or shifts[least] + bits * .count > 8_u64 << sizeLog2(info.type)
        {
            return NoValue
        }

        for k in .count
        {
            if shifts[k] != shifts[least] + (isSwapped ? .count - 1 - k : k) * bits
            {
                return NoValue
            }
        }

        // A value of the block must be there already.
        let value = shifted[least]
        return .body().values[value].defs == 1 ? .addNode({shape: .Value, isSwapped: isSwapped, value: value}) : NoValue
    }

    mtd planLoad(values: *const JoinParts, at: u32)->u32
    {
        let body   = .body()
        var latest = 0_u32
        let node   = .nodeCount
        if node == MaxJoinNodes
        {
            return NoValue
        }

        var lowest: Address
        for k in .count
        {
            let def = .innerDef(values.items[k].value, at)
            if not def or
               def.op != .Load or
               sizeLog2(def.type) != sizeLog2(.typeOf(.size)) or
               (isFloat(def.type) and not .isLast)
            {
                return NoValue
            }

            let place = ref body.addresses[def.c]
            if k == 0
            {
                lowest = deref place
            }

            if not hasSameBase(place, ref lowest) or
               (not .isLast and place.object != lowest.object) or
               place.disp != lowest.disp + cast(s64, k * .size)
            {
                return NoValue
            }

            let index = body.values[values.items[k].value].lastDef - 1
            .reads[node * MaxJoined + k] = index
            latest = Math.max(latest, index)
        }

        return .addNode({shape: .Load, at: latest, value: body.insts[latest].dst})
    }

    mtd planBinary(values: *const JoinParts, at, depth: u32)->u32
    {
        let body   = .body()
        var latest = 0_u32
        var op:   IrOp
        var a, b: JoinParts
        for k in .count
        {
            let def = .innerDef(values.items[k].value, at)
            if not def or
               (def.flags & ~InstFlags.ImmB) != .Zero or
               sizeLog2(def.type) != sizeLog2(.typeOf(.size)) or
               (k and def.op != op)
            {
                return NoValue
            }

            op = def.op
            a.items[k].value = def.a
            if def.flags & .ImmB
            {
                b.items[k].imm = def.imm
            }
            else
            {
                b.items[k].value = def.b
            }

            latest = Math.max(latest, body.values[values.items[k].value].lastDef - 1)
        }

        if op != .And and op != .Or and op != .Xor
        {
            return NoValue
        }

        let first = .plan(ref a, at, depth + 1)
        if first == NoValue or .nodes[first].isSwapped or .nodes[first].shape == .Constant
        {
            return NoValue
        }

        let second = .plan(ref b, at, depth + 1)
        if second == NoValue or
           .nodes[second].isSwapped or
           (.nodes[second].shape == .Constant and not .fits(.nodes[second].imm))
        {
            return NoValue
        }

        return .addNode({shape: .Binary, at: latest, a: first, b: second, value: body.insts[latest].dst})
    }

    // Tells whether the stores can all happen at `at`, and each load where the last one of its group does.
    mtd isLegal(at: u32)->bool
    {
        let body = .body()
        var from = at
        for k in .count
        {
            from = Math.min(from, .parts[k])
        }

        for node in .nodeCount where .nodes[node].shape == .Load
        {
            for k in .count
            {
                from = Math.min(from, .reads[node * MaxJoined + k])
            }
        }

        if at - from > MaxJoinRegion
        {
            return false
        }

        for i in from to at
        {
            let inst = ref body.insts[i]
            if inst.op == .Nop and not (inst.flags & .Vector)
            {
                continue
            }

            if .packer().isBarrier(inst) or inst.op == .Select and inst.flags & .Fused
            {
                return false
            }

            if inst.op == .Load or inst.flags & (.MemA | .MemB)
            {
                if not .isApart(inst, i, false)
                {
                    return false
                }
            }
            else if inst.op == .Store and i != at and not .isApart(inst, i, true)
            {
                return false
            }

            if inst.dst != NoValue and i != at and .movesAddress(inst.dst, i)
            {
                return false
            }
        }

        // The processor makes a load wait when smaller stores just wrote what it reads.
        for node in .nodeCount where .nodes[node].shape == .Load
        {
            if .readsNewBytes(.reads[node * MaxJoined])
            {
                return false
            }
        }

        return true
    }

    // Tells whether the access of `inst`, at `i`, can stay before those of the group that came first: the stores, and
    // the loads too when it writes. A store of the group only has to be apart from the loads.
    mtd isApart(inst: *const Inst, i: u32, isStore: bool)->bool
    {
        let body  = .body()
        let size  = 1_u32 << sizeLog2(inst.type)
        var isOwn = false
        for k in .count
        {
            isOwn = isOwn or .parts[k] == i
        }

        for k in .count where not isOwn and .parts[k] < i
        {
            if not .packer().areDisjoint(inst.c, size, body.insts[.parts[k]].c, .size)
            {
                return false
            }
        }

        // The stores of the group come after all its loads, as they did before.
        for node in .nodeCount where isStore and not isOwn and .nodes[node].shape == .Load
        {
            for k in .count where .reads[node * MaxJoined + k] < i
            {
                if not .packer().areDisjoint(inst.c, size, body.insts[.reads[node * MaxJoined + k]].c, .size)
                {
                    return false
                }
            }
        }

        return true
    }

    // Tells whether an instruction at `i` that writes `value` changes the address of an access that came before.
    mtd movesAddress(value, i: u32)->bool
    {
        let body = .body()
        if body.values[value].defs == 1
        {
            return false
        }

        for k in .count where .parts[k] < i and readsValue(ref body.addresses[body.insts[.parts[k]].c], value)
        {
            return true
        }

        for node in .nodeCount where .nodes[node].shape == .Load
        {
            for k in .count
            {
                let load = .reads[node * MaxJoined + k]
                if load < i and readsValue(ref body.addresses[body.insts[load].c], value)
                {
                    return true
                }
            }
        }

        return false
    }

    mtd readsNewBytes(load: u32)->bool
    {
        let body  = .body()
        let place = ref body.addresses[body.insts[load].c]
        let start = load - .first > MaxJoinRegion ? load - MaxJoinRegion : .first
        for i in start until load where body.insts[i].op == .Store and body.insts[i].form == .None
        {
            let store = ref body.insts[i]
            let size  = 1_u32 << sizeLog2(store.type)
            let other = ref body.addresses[store.c]
            if size < .size * .count and
               hasSameBase(place, other) and
               other.disp < place.disp + cast(s64, .size * .count) and
               place.disp < other.disp + cast(s64, size)
            {
                return true
            }
        }

        return false
    }

    // Writes the joined store at `at`, and what computes node `root`.
    mtd write(root, at: u32)
    {
        let body = .body()
        let type = .typeOf(.size * .count)
        .released.clear()
        for i in .nodeCount
        {
            let node = ref .nodes[i]
            if node.shape != .Load and node.shape != .Binary
            {
                continue
            }

            // The operands of a node come before it.
            let old  = body.insts[node.at]
            var inst = old
            inst.type = type
            if node.shape == .Load
            {
                inst.c = body.insts[.reads[i * MaxJoined]].c
            }
            else
            {
                .setOperands(ref inst, ref .nodes[node.a], ref .nodes[node.b])
            }

            body.values[inst.dst].type = type
            .replace(node.at, inst)
        }

        var store = body.insts[at]
        let node  = ref .nodes[root]
        store.type  = type
        store.c     = body.insts[.parts[0]].c
        store.form  = node.isSwapped ? .SwapBytes : .None
        store.flags = .Zero
        store.imm   = 0
        if node.shape == .Constant
        {
            store.flags = .ImmB
            store.imm   = node.imm
            store.b     = NoValue
        }
        else
        {
            store.b = node.value
        }

        .replace(at, store)
        for k in .count where .parts[k] != at
        {
            body.remove(ref body.insts[.parts[k]])
        }

        for value in .released
        {
            body.release(value)
        }
    }

    mtd setOperands(inst: *Inst, a, b: *const JoinNode)
    {
        inst.a     = a.value
        inst.b     = b.shape == .Constant ? NoValue : b.value
        inst.flags = b.shape == .Constant ? .ImmB : .Zero
        inst.imm   = b.shape == .Constant ? b.imm : 0
    }

    // Writes `inst` at `at`. What was there keeps its operands until the end.
    mtd replace(at: u32, inst: Inst)
    {
        let body = .body()
        var old:  UseList
        var uses: UseList
        body.collectUses(ref body.insts[at], ref old)
        body.collectUses(ref inst, ref uses)
        for i in uses.count
        {
            body.values[uses.items[i]].uses += 1
        }

        for i in old.count
        {
            .released.add(old.items[i])
        }

        body.insts[at] = inst
    }
}

// Tells whether `inst` writes an integer or a float that can be a part of a larger one.
private func isPart(inst: *const Inst)->bool
{
    return inst.op == .Store and
           inst.form == .None and
           (inst.flags & ~InstFlags.ImmB) == .Zero and
           sizeLog2(inst.type) < 3
}

private func readsValue(address: *const Address, value: u32)->bool
{
    return address.index == value or (address.kind == .Value and address.base == value)
}
