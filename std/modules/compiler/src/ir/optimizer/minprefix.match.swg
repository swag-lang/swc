#global #[Swag.StrictSafety]
#global internal

using Core

// Names the values that the loop computes, as what they mean rather than the instructions that make them.
enum PrefixKind: u8
{
    Entry      // What value `a` holds when the turn starts, or through the loop
    Const      // The number `imm`
    Add        // `a + b`
    Scaled     // `a << imm`
    Load       // The memory at `a + imm`
    Differ     // Whether bytes `a` and `b` differ, as zero or one
    Less       // Whether `a` is below `b`, without a sign; with `imm`, or equal
    NotEqual   // Whether `a` and `b` differ
    Equal      // Whether `a` and `b` are the same
    Min        // The smallest of `a` and `b`, without a sign
}

struct PrefixNode
{
    kind: PrefixKind
    type: IrType
    a:    u32
    b:    u32
    imm:  u64
}

// An address as `base + scale * index + offset`.
struct PrefixAddress
{
    base:   u32 = NoValue     // Node
    scale:  u64
    offset: u64
}

impl MinPrefix
{
    // Recognizes a loop of one block that computes, for each element of a row, the smallest of the previous
    // element plus one, the element above plus one, and the one above on the left plus one when two bytes
    // differ. The order of the operations, the operands of the sums and of the minimums and the names do
    // not matter: what each value means is computed, and compared.
    mtd matches(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, h: u32)->bool
        where ends .nodes
        where ends .temporary
        where ends .written
    {
        const MaxCount = 40

        let block = f.blocks[h]
        if block.count > MaxCount
        {
            return false
        }

        .nodes.clear()
        .written.clear()
        var store: PrefixNode
        var stores = 0
        for k in block.first until block.first + block.count - 1
        {
            let inst = ref f.code[k]
            if inst.op == .Store
            {
                if stores != 0 or inst.type != .I32
                {
                    return false
                }

                stores += 1
                store = {a: .read(f, defs, inst.a), b: .read(f, defs, inst.b), imm: inst.imm}
                continue
            }

            if not writesValue(inst)
            {
                return false
            }

            let node = .evaluate(f, defs, inst, stores != 0)
            if node == NoValue
            {
                return false
            }

            .bind(inst.dst, node)
        }

        return stores != 0 and .check(f, defs, places, h, store)
    }

    private mtd node(value: PrefixNode)->u32
        where ends .nodes
    {
        for item, i in .nodes
        {
            if item.kind == value.kind and item.type == value.type and item.a == value.a and item.b == value.b and item.imm == value.imm
            {
                return cast(u32, i)
            }
        }

        .nodes.add(value)
        return cast(u32, .nodes.count - 1)
    }

    private mtd bind(value, node: u32)
        where ends .written
    {
        for ref item in .written
        {
            if item.value == value
            {
                item.node = node
                return
            }
        }

        .written.add({value, node})
    }

    private mtd const boundTo(value: u32)->u32
    {
        for item in .written
        {
            if item.value == value
            {
                return item.node
            }
        }

        return NoValue
    }

    private mtd read(f: *IrFunction, defs: *const Definitions, value: u32)->u32
        where ends .nodes
    {
        let bound = .boundTo(value)
        if bound != NoValue
        {
            return bound
        }

        if defs.constantOf(f, value) != null
        {
            return .node({kind: .Const, imm: defs.numberOf(f, value, 0)})
        }

        return .node({kind: .Entry, type: f.values[value], a: value})
    }

    private mtd add(type: IrType, a, b: u32)->u32
        where ends .nodes
    {
        var x = a
        var y = b
        if .nodes[x].kind == .Const or (.nodes[y].kind != .Const and x > y)
        {
            swap(ref x, ref y)
        }

        let second = .nodes[y]
        if second.kind == .Const
        {
            let first = .nodes[x]
            if first.kind == .Add and .nodes[first.b].kind == .Const
            {
                let sum = .node({kind: .Const, imm: .nodes[first.b].imm + #wrap second.imm})
                return .node({kind: .Add, type: type, a: first.a, b: sum})
            }

            if not second.imm
            {
                return x
            }
        }

        return .node({kind: .Add, type: type, a: x, b: y})
    }

    private mtd evaluate(f: *IrFunction, defs: *const Definitions, inst: *const IrInst, afterStore: bool)->u32
        where ends .nodes
    {
        switch inst.op
        {
        case .Const:
            return .node({kind: .Const, imm: inst.imm})

        case .Copy, .ExtendU:
            let a = .read(f, defs, inst.a)
            return inst.op == .Copy or .nodes[a].kind == .Differ ? a : NoValue

        case .Add:
            return .add(inst.type, .read(f, defs, inst.a), .read(f, defs, inst.b))

        case .Sub:
            let b = .read(f, defs, inst.b)
            if .nodes[b].kind != .Const
            {
                return NoValue
            }

            return .add(inst.type, .read(f, defs, inst.a), .node({kind: .Const, imm: 0 - #wrap .nodes[b].imm}))

        case .Shl:
            let b = .read(f, defs, inst.b)
            if .nodes[b].kind != .Const or .nodes[b].imm > 3
            {
                return NoValue
            }

            return .node({kind: .Scaled, type: inst.type, a: .read(f, defs, inst.a), imm: .nodes[b].imm})

        case .Load:
            return afterStore ? NoValue : .node({kind: .Load, type: inst.type, a: .read(f, defs, inst.a), imm: inst.imm})

        case .Ne, .Eq:
            var a = .read(f, defs, inst.a)
            var b = .read(f, defs, inst.b)
            if a > b
            {
                swap(ref a, ref b)
            }

            if inst.op == .Ne and inst.type == .I8
            {
                return .node({kind: .Differ, a: a, b: b})
            }

            return .node({kind: inst.op == .Ne ? .NotEqual : .Equal, type: inst.type, a: a, b: b})

        case .LtU, .LeU, .LtS:
            // A signed comparison only matters for the end of the loop, whose numbers are positive.
            return .node({kind: .Less, type: inst.op == .LtS ? .Void : inst.type, a: .read(f, defs, inst.a), b: .read(f, defs, inst.b), imm: inst.op == .LeU ? 1 : 0})

        case .Select:
            let condition = .nodes[.read(f, defs, cast(u32, inst.imm))]
            let a         = .read(f, defs, inst.a)
            let b         = .read(f, defs, inst.b)

            // `differ ? 1 : 0` is the difference itself.
            if condition.kind == .Differ and .isNumber(a, 1) and .isNumber(b, 0)
            {
                return .read(f, defs, cast(u32, inst.imm))
            }

            if condition.kind == .Less and condition.type == inst.type
            {
                if condition.a == a and condition.b == b
                {
                    return .smallest(inst.type, a, b)
                }

                // `x < y ? x + k : y + k` is the smallest of the two, plus `k`.
                let first  = .nodes[a]
                let second = .nodes[b]
                if first.kind == .Add and second.kind == .Add and first.a == condition.a and second.a == condition.b and first.b == second.b
                {
                    return .add(inst.type, .smallest(inst.type, condition.a, condition.b), first.b)
                }
            }

            return NoValue

        default:
            return NoValue
        }
    }

    private mtd smallest(type: IrType, a, b: u32)->u32
        where ends .nodes
    {
        return .node({kind: .Min, type: type, a: Math.min(a, b), b: Math.max(a, b)})
    }

    private mtd const isNumber(node: u32, number: u64)->bool
    {
        let item = .nodes[node]
        return item.kind == .Const and item.imm == number
    }

    // Adds to `terms` the values whose smallest is `node + offset`.
    private mtd const split(node: u32, offset: u64, terms: *Array!{PrefixNode})->bool
        where ends terms
    {
        if terms.count > 3 or offset > 1
        {
            return false
        }

        let item = .nodes[node]
        if item.kind == .Min and item.type == .I32
        {
            return .split(item.a, offset, terms) and .split(item.b, offset, terms)
        }

        if item.kind == .Add and item.type == .I32
        {
            let other = .nodes[item.b]
            if other.kind == .Const
            {
                return .split(item.a, offset + #wrap other.imm, terms)
            }

            // The sum with a difference stays one term, whichever side holds it.
            if .nodes[item.a].kind == .Differ or other.kind == .Differ
            {
                let isFirst = .nodes[item.a].kind == .Differ
                terms.add({kind: .Differ, a: isFirst ? item.b : item.a, b: isFirst ? item.a : item.b, imm: offset})
                return true
            }
        }

        terms.add({kind: .Entry, a: node, imm: offset})
        return true
    }

    private mtd const address(node: u32, index: u32, scale: u64, into: *PrefixAddress)->bool
    {
        let item = .nodes[node]
        if item.kind == .Add
        {
            return .address(item.a, index, scale, into) and .address(item.b, index, scale, into)
        }

        if item.kind == .Const
        {
            into.offset += #wrap item.imm * scale
            return true
        }

        if item.kind == .Scaled
        {
            return .address(item.a, index, scale << item.imm, into)
        }

        if item.kind == .Entry and item.a == index
        {
            into.scale += #wrap scale
            return true
        }

        if scale != 1 or into.base != NoValue
        {
            return false
        }

        into.base = node
        return true
    }

    // Returns the value written once per turn that the one of `.index` is, or `NoValue`.
    private mtd check(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, h: u32, store: PrefixNode)->bool
        where ends .nodes
        where ends .temporary
    {
        let branch = f.terminatorOf(h)
        let again  = .nodes[.read(f, defs, branch.dst)]
        // An inclusive bound would give one more turn.
        if (again.kind != .Less or again.imm) and again.kind != .NotEqual
        {
            return false
        }

        // `index + 1 < limit`
        let next  = .nodes[again.a]
        let limit = .nodes[again.b]
        if next.kind != .Add or
           limit.kind != .Const or
           .nodes[next.a].kind != .Entry or
           .nodes[next.b].kind != .Const or
           .nodes[next.b].imm != 1 or
           next.type != .I64
        {
            return false
        }

        .index = .nodes[next.a].a
        .limit = limit.imm
        if .limit > 1 << 30 or .boundTo(.index) != again.a
        {
            return false
        }

        var above, previous: PrefixAddress
        if not .address(store.a, .index, 1, ref above) or above.scale != 4 or above.offset + #wrap store.imm != 0
        {
            return false
        }

        var terms: Array!{PrefixNode}
        if not .split(store.b, 0, ref terms) or terms.count != 3
        {
            return false
        }

        var corner, left, byteLoad, keyNode, up, previousLoad: u32 = NoValue
        for term in terms
        {
            if term.kind == .Differ
            {
                if corner != NoValue or term.imm
                {
                    return false
                }

                let base = .nodes[term.a]
                let test = .nodes[term.b]
                if base.kind != .Entry or base.type != .I32
                {
                    return false
                }

                corner = base.a
                let first  = .nodes[test.a]
                let isLoad = first.kind == .Load and first.type == .I8
                byteLoad = isLoad ? test.a : test.b
                keyNode  = isLoad ? test.b : test.a
                let key = .nodes[keyNode]
                if .nodes[byteLoad].kind != .Load or .nodes[byteLoad].type != .I8 or
                   (key.kind != .Const and (key.kind != .Entry or key.type != .I8))
                {
                    return false
                }
            }
            else
            {
                let item = .nodes[term.a]
                if term.imm != 1
                {
                    return false
                }

                if item.kind == .Load and item.type == .I32
                {
                    previous = {}
                    if not .address(item.a, .index, 1, ref previous) or previous.scale != 4 or previous.base != above.base
                    {
                        return false
                    }

                    // The element before has what the turn before stored, the one here what was there.
                    let offset = previous.offset + #wrap item.imm
                    if not offset and up == NoValue
                    {
                        up = term.a
                    }
                    else if offset == 0 - #wrap 4_u64 and left == NoValue and previousLoad == NoValue
                    {
                        previousLoad = term.a
                    }
                    else
                    {
                        return false
                    }
                }
                else if item.kind == .Entry and item.type == .I32 and left == NoValue and previousLoad == NoValue
                {
                    left = item.a
                }
                else
                {
                    return false
                }
            }
        }

        if corner == NoValue or (left == NoValue and previousLoad == NoValue) or up == NoValue or left == corner or corner == .index or left == .index
        {
            return false
        }

        .corner       = corner
        .left         = left
        .leftInMemory = previousLoad != NoValue
        .keyIsNumber  = .nodes[keyNode].kind == .Const
        .keyNumber    = .nodes[keyNode].imm
        .key          = .keyIsNumber ? NoValue : .nodes[keyNode].a
        if .boundTo(corner) != up or (not .leftInMemory and .boundTo(left) != store.b)
        {
            return false
        }

        // The other loads of the turn would be lost.
        for item, i in .nodes
        {
            if item.kind == .Load and i != cast(u64, up) and i != cast(u64, byteLoad) and i != cast(u64, previousLoad)
            {
                return false
            }
        }

        var bytes: PrefixAddress
        let byteItem = .nodes[byteLoad]
        if not .address(byteItem.a, .index, 1, ref bytes) or bytes.scale != 1 or bytes.base == NoValue or above.base == NoValue
        {
            return false
        }

        let first = .nodes[above.base]
        let other = .nodes[bytes.base]
        if first.kind != .Entry or other.kind != .Entry or .boundTo(first.a) != NoValue or .boundTo(other.a) != NoValue or (not .keyIsNumber and .boundTo(.key) != NoValue)
        {
            return false
        }

        .row     = first.a
        .bytes   = other.a
        .shift   = bytes.offset + #wrap byteItem.imm
        let rows = defs.instructionOf(f, .row)
        let text = defs.instructionOf(f, .bytes)
        if rows == null or text == null
        {
            return false
        }

        // The index starts at a number that the block before gives it, or at one.
        let entry = f.blocks[h - 1]
        .start        = 1
        .dynamicStart = true
        for i in entry.first until entry.first + entry.count - 1
        {
            let item = ref f.code[i]
            if writesValue(item) and item.dst == .index
            {
                var number = cast(u64, NoValue)
                if item.op == .Const
                {
                    number = item.imm
                }
                else if item.op == .Copy
                {
                    number = defs.numberOf(f, item.a, NoValue)
                }

                if number == NoValue or number > 1 << 20
                {
                    return false
                }

                .start        = number
                .dynamicStart = false
            }
        }

        if .leftInMemory and not .start
        {
            return false
        }

        let shift = cast #bit(s64, .shift)
        if .limit < .start + 32 or shift < -cast(s64, .start) or shift > 1 << 20
        {
            return false
        }

        let span = .limit + cast(u64, Math.max(shift, 0))
        let a    = KeptCode.objectAt(places, rows, .limit * 4 + 1)
        let b    = KeptCode.objectAt(places, text, span)
        if a == NoValue or b == NoValue or a == b
        {
            return false
        }

        // The vector exit only gives the two carries and the index back.
        reset(ref .temporary, f.values.count, false)
        for item in .written where item.value != .index and item.value != .corner and item.value != .left
        {
            .temporary[item.value] = true
        }

        // Nothing the loop computes is read before the turn writes it, and nothing else reads it.
        for item in .nodes where item.kind == .Entry and item.a < f.values.count and .temporary[item.a]
        {
            return false
        }

        for other2, i in f.blocks where i != h
        {
            for k in other2.first until other2.first + other2.count
            {
                visitReads(f, ref f.code[k])
                {
                    if .temporary[deref operand]
                    {
                        return false
                    }
                }
            }
        }

        return true
    }
}
