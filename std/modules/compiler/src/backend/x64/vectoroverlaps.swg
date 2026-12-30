#global internal
#global namespace X64

using Core

// Two accesses which tell whether the last step can work again on elements that the loop is done with.
struct Overlap
{
    load:  u32     // Accesses
    store: u32
    start: s64
    extra: u64
}

// Tells what is known of two accesses, one of which writes.
private enum AccessRelation: u8
{
    Apart       // Their order can change
    Mixed       // It cannot
    Unknown     // Only the addresses tell
}

// Holds the first address that some accesses touch, and the one that follows the last.
struct Span
{
    first: Known
    end:   Known
}

// Tells whether the arrays that a loop reads and writes overlap, from their variables or with tests before the loop.
private impl Vectorizer
{
    // Goes to the scalar loop when an array that the loop writes overlaps another.
    mtd checkOverlaps(width: u32, rounds: Known)->bool
    {
        const MaxChecks = 12_u32

        var checks = 0_u32
        for k in .accesses.count
        {
            for i in k
            {
                switch .relationOf(ref .accesses[i], ref .accesses[k], width, rounds)
                {
                case .Apart:   break
                case .Mixed:   return false
                case .Unknown: checks += 1
                }
            }
        }

        if checks > MaxChecks
        {
            return .checkGroups(width, rounds, MaxChecks)
        }

        for k in .accesses.count
        {
            for i in k
            {
                var a = .accesses[i]
                let b = .accesses[k]
                if .relationOf(ref a, ref b, width, rounds) != .Unknown
                {
                    continue
                }

                if .haveSameStep(a.group, b.group) and .isOrdered(ref a, ref b)
                {
                    let bytes = cast(u64, width * .groups[a.group].step)
                    var extra = 0_u64
                    if checks > 1 and not a.isStore and b.isStore
                    {
                        let range = .loadRange(i, k, width, rounds)
                        if range.skip
                        {
                            continue
                        }

                        a.disp = range.start
                        extra  = range.extra
                    }

                    let shifted = .distanceTo(b, a, Swag.U64.Max)
                    if not .require(.LeU, .I64, constant(.I64, bytes - 1 + extra), shifted)
                    {
                        return false
                    }
                }
                else if not .requireApart(.spanOf(a, a, rounds), .spanOf(b, b, rounds))
                {
                    return false
                }
            }
        }

        return true
    }

    // A load forbids stores from one byte ahead to just short of one vector step. When these intervals touch,
    // test their union once, starting at the first address in the direction of the loop.
    mtd loadRange(i, k: u64, width: u32, rounds: Known, isLast = false)->struct {start: s64, extra: u64, skip: bool}
    {
        let load  = ref .accesses[i]
        let store = ref .accesses[k]
        var low   = load.disp
        var high  = low
        var first = i

        // The last step repeats some loads. A store anywhere in the step can have changed them.
        let end = isLast ? .accesses.count : k
        for ref other, j in .accesses[0 until end] where other.group == load.group and not other.isStore and j != i
        {
            if isLast or (.isOrdered(other, store) and .relationOf(other, store, width, rounds) == .Unknown)
            {
                low   = Math.min(low, other.disp)
                high  = Math.max(high, other.disp)
                first = Math.min(first, j)
            }
        }

        let span = cast #bit(u64, high - #wrap low)
        if span >= width * .groups[load.group].step
        {
            return {load.disp, 0, false}
        }

        return {.way < 0 ? high : low, span, first != i}
    }

    // Does the same with fewer tests: each one compares all that two groups can touch.
    mtd checkGroups(width: u32, rounds: Known, most: u32)->bool
    {
        var checks = 0_u32
        for into in cast(u32, .groups.count)
        {
            for from in cast(u32, .groups.count)
            {
                var isNeeded: bool
                for ref a in .accesses where a.group == from
                {
                    for ref b in .accesses where b.group == into and b.isStore and (not a.isStore or from < into)
                    {
                        isNeeded = isNeeded or
                                   .relationOf(a, b, width, rounds) == .Unknown or
                                   .relationOf(b, a, width, rounds) == .Unknown
                    }
                }

                if not isNeeded
                {
                    continue
                }

                checks += 1
                if checks > most or
                   from == into or
                   not .requireApart(.groupSpan(from, rounds), .groupSpan(into, rounds))
                {
                    return false
                }
            }
        }

        return true
    }

    // An earlier iteration may have set bits in this byte. Each use of the load
    // must discard all the bits the only store can set.
    mtd keepsReadBits(a, b: *const Access)->bool
    {
        if a.isStore or not b.isStore or .fields != 1 or .groups[b.group].step != 1
        {
            return false
        }

        let ops   = .body().vectorOps.toSlice()
        let store = ref ops[b.op]
        if store.shape != .Store or
           store.from != .I8 or
           store.type != .I8 or
           store.imm or
           store.b != NoValue or
           store.c != NoValue or
           ops[a.op].shape != .Load or
           ops[a.op].from != .I8 or
           ops[a.op].type != .I8 or
           ops[a.op].c != NoValue
        {
            return false
        }

        // old | (flags & mask), where old is the byte at the store address.
        let merge = ref ops[store.a]
        if not isByteLogic(merge, 0xEB) or
           ops[merge.a].shape != .Load or
           ops[merge.a].from != .I8 or
           ops[merge.a].type != .I8 or
           ops[merge.a].c != NoValue
        {
            return false
        }

        var same = false
        for ref other in .accesses
        {
            if other.isStore and other.op != b.op
            {
                return false
            }

            if other.op == merge.a and other.group == b.group and other.disp == b.disp
            {
                same = true
            }
        }

        // VPANDN complements the first operand and leaves the mask alone.
        let bits = ref ops[merge.b]
        if not same or (not isByteLogic(bits, 0xDB) and not isByteLogic(bits, 0xDF))
        {
            return false
        }

        let mask = ref ops[bits.b]
        if mask.shape != .Constant or mask.scalar != NoValue or mask.imm != repeatLane(.I8, mask.imm)
        {
            return false
        }

        for i in .firstOp until cast(u32, ops.count)
        {
            let op = ref ops[i]
            if op.b == a.op or op.c == a.op
            {
                return false
            }

            if op.a == a.op and
               (not isByteLogic(op, 0xDB) or
                ops[op.b].shape != .Constant or
                ops[op.b].scalar != NoValue or
                (ops[op.b].imm & mask.imm))
            {
                return false
            }
        }

        return true
    }

    // Tells whether two accesses of `rounds` iterations can keep the order that vectors of `width` lanes give them, where
    // `a` comes before `b`.
    mtd relationOf(a, b: *const Access, width: u32, rounds: Known)->AccessRelation
    {
        if not a.isStore and not b.isStore or .areApart(a.group, b.group)
        {
            return .Apart
        }

        // Operation `a` runs before `b`, over all the lanes: `b` must not be where an earlier lane was to write or read
        // before `a`.
        let from    = .groups[a.group].start
        let into    = .groups[b.group].start
        let same    = .haveSameStep(a.group, b.group)
        let bytes   = cast(s64, width * .groups[a.group].step)
        let isKnown = from.kind == into.kind and (from.kind == .Data or from.base == into.base)
        let first   = from.disp + a.disp
        let second  = into.disp + b.disp
        if not .isOrdered(a, b)
        {
            // Only elements that no iteration has in common can change order. Two other arrays must then not touch at
            // all.
            let distance = Math.abs(second - first)
            if (.fields > 1 or (same and isKnown)) and
               (not same or not isKnown or distance < .groups[a.group].step)
            {
                return .Mixed
            }
        }

        if same and isKnown
        {
            let distance = (second - first) * .way
            return distance > 0 and distance < bytes and not .keepsReadBits(a, b) ? .Mixed : .Apart
        }

        if isKnown and rounds.kind == .Constant
        {
            let sizeA  = .sizeOf(a)
            let sizeB  = .sizeOf(b)
            let spanA  = .reachOf(a.group, cast #bit(s64, rounds.bits))
            let spanB  = .reachOf(b.group, cast #bit(s64, rounds.bits))
            let startA = .way < 0 ? first - spanA : first
            let startB = .way < 0 ? second - spanB : second
            return startB < startA + spanA + sizeA and startA < startB + spanB + sizeB ? .Mixed : .Apart
        }

        return .Unknown
    }

    #[Swag.Inline]
    mtd haveSameStep(a, b: u32)->bool => .groups[a].step == .groups[b].step and .groups[a].isHalved == .groups[b].isHalved

    // Returns the bytes from the first element of `group` to that of the last of `rounds` iterations.
    mtd reachOf(group: u32, rounds: s64)->s64
    {
        let moves = .groups[group].isHalved ? (rounds - 1) >> 1 : rounds - 1
        return moves * .groups[group].step
    }

    // Returns whether two groups are in different variables. A caller cannot know the address of one of this function.
    mtd areApart(a, b: u32)->bool
    {
        let from = .groups[a].start
        let into = .groups[b].start
        if from.kind != .Value and into.kind != .Value
        {
            return from.kind != into.kind or (from.kind == .Slot and from.base != into.base)
        }

        return (from.kind == .Slot and .isArgument(b)) or (into.kind == .Slot and .isArgument(a))
    }

    // Returns whether the addresses of `group` come from the caller.
    mtd isArgument(group: u32)->bool
    {
        let address = ref .groups[group].address
        return address.kind == .Value and
               .body().values[address.base].isParam and
               .body().values[address.base].defs == 1
    }

    // Returns the bytes between two elements of an access, or those of its only one.
    mtd sizeOf(access: *const Access)->s64
    {
        let step = .groups[access.group].step
        return step ? cast(s64, step) : 1_s64 << sizeLog2(.body().vectorOps[access.op].from)
    }

    // Returns whether, in one iteration, `a` handles each field before `b` does it and the next ones.
    mtd isOrdered(a, b: *const Access)->bool
    {
        if b.isStore and a.before != NoValue and a.before == b.at[0]
        {
            return true
        }

        for i in .fields
        {
            for k in i until .fields
            {
                if a.at[i] > b.at[k]
                {
                    return false
                }
            }
        }

        return true
    }

    // Returns the distance in the direction of the loop, shifted for the unsigned test.
    mtd distanceTo(access, other: Access, shift: u64)->Known
    {
        let a = .groups[access.group].start
        let b = .groups[other.group].start
        if a.kind == .Value and b.kind == .Value
        {
            // When the offsets cancel the shift, only the distance between the bases remains.
            let delta = cast #bit(u64, a.disp + #wrap access.disp - #wrap b.disp - #wrap other.disp)
            if delta == (.way < 0 ? shift : 0 - #wrap shift)
            {
                return .compute(.Sub, .I64, .way < 0 ? b.base : a.base, .way < 0 ? a.base : b.base)
            }
        }

        let place = .addressValue(access)
        let from  = .addressValue(other)
        let gap   = .way < 0 ? .binary(.Sub, .I64, from, place) : .binary(.Sub, .I64, place, from)
        return .binary(.Add, .I64, gap, constant(.I64, shift))
    }

    // Returns what `rounds` iterations touch from access `low` to access `high`, of the same group.
    mtd spanOf(low, high: Access, rounds: Known)->Span
    {
        let step = .groups[low.group].step
        let size = constant(.I64, cast(u64, .sizeOf(ref high)))
        let from = .addressValue(low)
        if step == 0
        {
            return Span{from, .binary(.Add, .I64, .addressValue(high), size)}
        }

        var moves = .binary(.Mul, .I64, rounds, constant(.I64, step))
        if .groups[low.group].isHalved
        {
            // The number of iterations is even here.
            moves = moves.kind == .Constant ? constant(.I64, moves.bits / 2) : .compute(.ShrU, .I64, moves.value, NoValue, 1)
        }

        let last = .addressValue(high)
        return .way > 0 ? Span{from, .binary(.Add, .I64, last, moves)}
               : Span{.binary(.Sub, .I64, .binary(.Add, .I64, from, size), moves), .binary(.Add, .I64, last, size)}
    }

    // Returns what all the accesses of `group` touch.
    mtd groupSpan(group: u32, rounds: Known)->Span
    {
        var low, high = NoValue
        for ref access, i in .accesses where access.group == group
        {
            if low == NoValue or access.disp < .accesses[low].disp
            {
                low = cast(u32, i)
            }

            if high == NoValue or access.disp + .sizeOf(access) > .accesses[high].disp + .sizeOf(ref .accesses[high])
            {
                high = cast(u32, i)
            }
        }

        return .spanOf(.accesses[low], .accesses[high], rounds)
    }

    mtd addressValue(access: Access)->Known
    {
        let group = ref .groups[access.group]
        let disp  = constant(.I64, cast #bit(u64, access.disp))
        if group.start.kind != .Value
        {
            return .binary(.Add, .I64, Known{kind: .Place, address: group.start}, disp)
        }

        let base = .binary(.Add, .I64, Known{value: group.start.base}, constant(.I64, cast #bit(u64, group.start.disp)))
        return .binary(.Add, .I64, base, disp)
    }

    // Tells whether a last step on the `rest` last iterations gives the same result when some of them
    // were done before, and finds the accesses that must be compared for that.
    //
    // What an iteration loads must not be what this step, or an iteration of these, has stored.
    mtd canRepeat(rest: u32)->bool
    {
        const MaxOverlaps = 2
        const MaxGrouped  = 4

        if .fields != 1 or
           .needsScalar or
           not .hasStore or
           not .totals.isEmpty() or
           not .halves.isEmpty() or
           not .searches.isEmpty()
        {
            return false
        }

        for i in .firstOp until cast(u32, .body().vectorOps.count)
        {
            let shape = .body().vectorOps[i].shape
            if shape == .Accumulate or shape == .Index
            {
                return false
            }
        }

        var grouped = false
        .overlaps.clear()
        for ref store, k in .accesses where store.isStore
        {
            for ref load, i in .accesses where not load.isStore
            {
                let from = .groups[load.group].start
                let into = .groups[store.group].start
                let step = .groups[store.group].step
                if step != .groups[load.group].step or
                   (from.kind != .Value and
                    into.kind != .Value and
                    (from.kind != into.kind or (from.kind == .Slot and from.base != into.base)))
                {
                    // They never touch.
                    continue
                }

                if from.kind == into.kind and (from.kind == .Data or from.base == into.base)
                {
                    let distance = (into.disp + store.disp - from.disp - load.disp) * .way
                    if distance <= 0 and distance > -cast(s64, rest * step)
                    {
                        return false
                    }

                    continue
                }

                let range = .loadRange(i, k, rest, {}, isLast: true)
                grouped = grouped or range.skip
                if not range.skip
                {
                    .overlaps.add(Overlap{cast(u32, i), cast(u32, k), range.start, range.extra})
                }
            }
        }

        return .overlaps.count <= (grouped ? MaxGrouped : MaxOverlaps)
    }
}

private func isByteLogic(op: *const VectorOp, opcode: u16)->bool
{
    return op.shape == .Binary and
           op.type == .I8 and
           op.code.map == .Op0F and
           op.code.prefix == .P66 and
           op.code.opcode == opcode
}
