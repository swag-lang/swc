#global internal

using Core

// Replaces stack variables by values.
//
// A slot qualifies when its address is only used to access it at offsets known now, and when each of
// its bytes is always accessed as a part of the same scalar. Every such scalar becomes a value, so an
// aggregate is split in its fields. A lane of a vector is a part of it. Clearing a slot and copying it to or from another place work on
// the scalars; two slots copied to each other end with the same ones.
struct SlotPromoter
{
    isForDevice: bool     // A copy of a structure is worth as many scalars as it has, none of 64 bits

    private
    {
        writes:     Array!{u32}
        definition: Array!{u32}            // Last instruction that writes each value
        origins:    Array!{SlotOrigin}     // Slot each value points into
        slots:      Array!{SlotState}
        pieces:     Array!{SlotPiece}
        copies:     Array!{u32}     // Instructions that copy from or to a slot
        code:       Array!{IrInst}
        function:   maybe *IrFunction     // The one being rewritten
        position:   u32
        hasHalves:  bool     // The two halves of a vector are written one after the other
    }
}

private struct SlotOrigin
{
    slot:   u32 = NoValue
    offset: u64
}

private struct SlotState
{
    isKept:     bool     // The slot must stay in memory
    isCleared:  bool     // Some of it is cleared as raw memory
    isReceiver: bool     // Some of it comes from a copy
    isMixed:    bool     // Some of it comes from a copy of something else than constant data
    isFilled:   bool     // Scalars cover the bytes that only a copy accesses
    storeCount: u32      // Scalars that the function writes
    exitCount:  u32      // Copies that read it
    firstPiece: u32 = NoValue
    pieceCount: u32
}

// Holds one scalar of a slot.
private struct SlotPiece
{
    offset: u32
    type:   IrType
    value:  u32 = NoValue     // Value that replaces it
    next:   u32     // Next piece of the same slot
}

private const MaxPieces       = 64     // More than that is an array
private const MaxCopiedPieces = 8      // More than that is cheaper to copy as memory
private const MaxBuiltPieces  = 24     // The same for what the function writes field by field
private const MaxExits        = 2      // Copies of what the function writes: `list.add` has one for each of its two ways

impl SlotPromoter
{
    // Rewrites `function`, and tells whether a slot was promoted.
    mtd run(function: *IrFunction)->bool
    {
        if function.slots.count == 0
        {
            return false
        }

        .findOrigins(function)
        .findAccesses(function)
        .shareScalars(function)
        .checkCopies(function)

        var changed = false
        for ref slot in .slots where not slot.isKept
        {
            changed = true
            var piece = slot.firstPiece
            while piece != NoValue
            {
                .pieces[piece].value = function.addValue(.pieces[piece].type)
                piece = .pieces[piece].next
            }
        }

        if changed
        {
            .rewrite(function)
        }

        return changed
    }
}

private impl SlotPromoter
{
    // Finds the values that always hold the address of the same byte of a slot.
    mtd findOrigins(function: *IrFunction)
    {
        reset(ref .writes, function.values.count, 0)
        reset(ref .definition, function.values.count, NoValue)
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for ref inst, i in function.code where writesValue(inst)
        {
            .writes[inst.dst]     += 1
            .definition[inst.dst] = cast(u32, i)
        }

        .origins.clear()
        .origins.resize(function.values.count)
        for ref inst in function.code
        {
            if inst.op == .SlotAddress and (.writes[inst.dst] == 1 or .isForDevice)
            {
                .origins[inst.dst] = {inst.a, inst.imm}
            }
        }

        // Both ways of a choice can compute the same address, which then follows the choice.
        for ref inst in function.code where .isForDevice and writesValue(inst) and .writes[inst.dst] != 1
        {
            let origin = ref .origins[inst.dst]
            if inst.op != .SlotAddress or inst.a != origin.slot or inst.imm != origin.offset
            {
                deref origin = {}
            }
        }

        // An address computed from another one comes after it, except around a loop, where it is
        // enough not to know it.
        for ref inst in function.code where writesValue(inst) and .writes[inst.dst] == 1
        {
            switch inst.op
            {
            case .Copy:
                .origins[inst.dst] = .origins[inst.a]

            case .Add, .Sub:
                if .origins[inst.a].slot != NoValue and .isConstant(function, inst.b)
                {
                    let offset = function.code[.definition[inst.b]].imm
                    let origin = .origins[inst.a]
                    .origins[inst.dst] = {origin.slot, inst.op == .Add ? origin.offset + #wrap offset : origin.offset - #wrap offset}
                }
                else if inst.op == .Add and
                        .origins[inst.b].slot != NoValue and
                        .isConstant(function, inst.a)
                {
                    let origin = .origins[inst.b]
                    .origins[inst.dst] = {origin.slot, origin.offset + #wrap function.code[.definition[inst.a]].imm}
                }

            default:
                break
            }
        }
    }

    mtd isConstant(function: *IrFunction, value: u32)->bool
    {
        return .writes[value] == 1 and
               .definition[value] != NoValue and
               function.code[.definition[value]].op == .Const
    }

    mtd isConstantData(function: *IrFunction, value: u32)->bool
    {
        if .writes[value] != 1 or .definition[value] == NoValue
        {
            return false
        }

        let inst = ref function.code[.definition[value]]
        return inst.op == .GlobalAddress and inst.detail != 0
    }

    // Finds the scalars of each slot, and the slots whose address goes elsewhere.
    mtd findAccesses(function: *IrFunction)
    {
        .slots.clear()
        .slots.resize(function.slots.count)
        .pieces.clear()
        .copies.clear()

        for ref slot, i in function.slots
        {
            .slots[i].isKept = slot.isShown
        }

        // The widest parts come first, for the other ones to be found inside. A read across two of them comes
        // after both.
        if .isForDevice
        {
            for size in [16_u32, 12, 8]
            {
                for ref inst in function.code where (inst.op == .Load or inst.op == .Store) and
                                                    hasLanes(inst.type) and
                                                    sizeOf(inst.type) == size
                {
                    .access(function, inst)
                }
            }
        }
        else if hasVectorValues(function)
        {
            for type, turn in [IrType.V256, .V128, .V128]
            {
                for ref inst in function.code where (inst.op == .Load or inst.op == .Store) and inst.type == type
                {
                    if type == .V256 or (turn == 1) == ((.origins[inst.a].offset + #wrap inst.imm) % 16 == 0)
                    {
                        .access(function, inst)
                    }
                }
            }
        }

        for ref inst, i in function.code
        {
            switch inst.op
            {
            case .Load, .Store:
                .access(function, inst)
                if inst.op == .Store
                {
                    .keep(inst.b)
                    let origin = .origins[inst.a]
                    if origin.slot != NoValue
                    {
                        .slots[origin.slot].storeCount += 1
                    }
                }

            case .MemZero:
                .checkRange(function, inst.a, inst.imm)
                let origin = .origins[inst.a]
                if origin.slot != NoValue
                {
                    .slots[origin.slot].isCleared = true
                }

            case .MemCopy:
                .checkRange(function, inst.a, inst.imm)
                .checkRange(function, inst.b, inst.imm)
                let target = .origins[inst.a]
                let source = .origins[inst.b]
                if target.slot != NoValue
                {
                    let state = ref .slots[target.slot]
                    state.isReceiver = true
                    state.isMixed    = state.isMixed or not .isConstantData(function, inst.b)
                }

                if source.slot != NoValue
                {
                    .slots[source.slot].exitCount += 1
                }

                if target.slot != NoValue or source.slot != NoValue
                {
                    .copies.add(cast(u32, i))
                }

                if target.slot == source.slot
                {
                    .keep(inst.a)
                }

            default:

                // An address computed from this one is followed by itself.
                if writesValue(inst) and .origins[inst.dst].slot != NoValue
                {
                    continue
                }

                visitReads(function, inst)
                {
                    .keep(deref operand)
                }
            }
        }

        // A range that ends in the middle of a scalar does not work on scalars.
        for ref inst in function.code
        {
            if inst.op == .MemZero or inst.op == .MemCopy
            {
                .checkBorders(inst.a, inst.imm)
            }

            if inst.op == .MemCopy
            {
                .checkBorders(inst.b, inst.imm)
            }
        }
    }

    // Leaves in memory the slot that `value` points into, if there is one.
    mtd keep(value: u32)
    {
        let slot = .origins[value].slot
        if slot != NoValue
        {
            .slots[slot].isKept = true
        }
    }

    mtd checkRange(function: *IrFunction, value: u32, size: u64)
    {
        let origin = .origins[value]
        if origin.slot != NoValue
        {
            let limit = cast(u64, function.slots[origin.slot].size)
            if origin.offset > limit or size > limit - origin.offset
            {
                .slots[origin.slot].isKept = true
            }
        }
    }

    mtd access(function: *IrFunction, inst: *const IrInst)
    {
        let origin = .origins[inst.a]
        if origin.slot == NoValue
        {
            return
        }

        let offset = origin.offset + #wrap inst.imm
        let limit  = cast(u64, function.slots[origin.slot].size)
        if offset >= limit
        {
            .slots[origin.slot].isKept = true
            return
        }

        if inst.op != .Load or inst.type != .V128 or not .isAcross(origin.slot, offset)
        {
            discard .addPiece(origin.slot, cast(u32, offset), inst.type)
        }
    }

    // Tells whether the 16 bytes at `offset` are the end of a vector and the start of the next one.
    mtd isAcross(slot: u32, offset: u64)->bool
    {
        if offset % 16 == 0
        {
            return false
        }

        var count = 0_u32
        var at    = .slots[slot].firstPiece
        while at != NoValue
        {
            let piece = ref .pieces[at]
            if piece.type == .V128 and
               piece.offset % 16 == 0 and
               piece.offset < offset + 16 and
               offset < piece.offset + 16
            {
                count += 1
            }

            at = piece.next
        }

        return count == 2
    }

    // Adds a scalar to a slot, or finds it. Returns true when it is new.
    mtd addPiece(slot, offset: u32, type: IrType)->bool
    {
        let state = ref .slots[slot]
        let size  = sizeOf(type)
        var at    = state.firstPiece
        while at != NoValue
        {
            let piece     = ref .pieces[at]
            let pieceSize = sizeOf(piece.type)
            if piece.offset == offset and pieceSize == size
            {
                return false
            }

            if offset < piece.offset + pieceSize and piece.offset < offset + size
            {
                if hasLanes(piece.type) or hasLanes(type)
                {
                    if .holdsLanes(piece.offset, piece.type, offset, type)
                    {
                        return false
                    }

                    if .holdsLanes(offset, type, piece.offset, piece.type)
                    {
                        // The vector takes the place of the scalars that are its lanes.
                        .dropPiece(state, at)
                        at = piece.next
                        continue
                    }
                }

                if isVector(piece.type) and
                   offset >= piece.offset and
                   offset + size <= piece.offset + pieceSize and
                   (offset - piece.offset) % size == 0
                {
                    return false
                }

                state.isKept = true
                return false
            }

            at = piece.next
        }

        if state.pieceCount == MaxPieces
        {
            state.isKept = true
            return false
        }

        .pieces.add(SlotPiece{offset: offset, type: type, next: state.firstPiece})
        state.firstPiece = cast(u32, .pieces.count - 1)
        state.pieceCount += 1
        return true
    }

    // Tells whether a vector at `offset` has all of a value at `other` as some of its lanes.
    mtd holdsLanes(offset: u32, type: IrType, other: u32, otherType: IrType)->bool
    {
        let first = other - #wrap offset
        return hasLanes(type) and
               other >= offset and
               first + sizeOf(otherType) <= sizeOf(type) and
               first % 4 == 0 and
               laneOf(otherType) >= .I32 and
               sizeOf(laneOf(otherType)) == 4
    }

    // Takes a scalar out of the list of a slot. Its place in `pieces` stays, with what follows it.
    mtd dropPiece(state: *SlotState, index: u32)
    {
        let next = .pieces[index].next
        state.pieceCount -= 1
        if state.firstPiece == index
        {
            state.firstPiece = next
            return
        }

        var at = state.firstPiece
        while .pieces[at].next != index
        {
            at = .pieces[at].next
        }

        .pieces[at].next = next
    }

    mtd checkBorders(value: u32, size: u64)
    {
        let origin = .origins[value]
        if origin.slot == NoValue
        {
            return
        }

        let state = ref .slots[origin.slot]
        var at    = state.firstPiece
        while at != NoValue
        {
            let piece = ref .pieces[at]
            let end   = piece.offset + sizeOf(piece.type)
            let meets = piece.offset < origin.offset + size and origin.offset < end
            if meets and (piece.offset < origin.offset or end > origin.offset + size)
            {
                state.isKept = true
            }

            at = piece.next
        }
    }

    // Splits the source of a copy as its destination is, and the other way round, until nothing changes.
    mtd shareScalars(function: *IrFunction)
    {
        const MaxTurns = 8
        for turn in MaxTurns
        {
            var changed = false
            for index in .copies
            {
                let inst   = ref function.code[index]
                let target = .origins[inst.a]
                let source = .origins[inst.b]
                if target.slot == NoValue or source.slot == NoValue
                {
                    continue
                }

                // What stays in memory can be read by other pieces than the ones it is written by.
                if not .slots[target.slot].isKept
                {
                    changed = .shareRange(target, source, inst.imm) or changed
                }

                // Writing the fields of a destination in memory only to read it as a whole makes the reader wait.
                if not .slots[source.slot].isKept
                {
                    changed = .shareRange(source, target, inst.imm) or changed
                }

                .checkBorders(inst.a, inst.imm)
                .checkBorders(inst.b, inst.imm)
                if turn + 1 == MaxTurns and changed
                {
                    .keep(inst.a)
                    .keep(inst.b)
                }
            }

            if not changed
            {
                break
            }
        }

        // A scalar that a last turn added can still cross the border of any range.
        for ref inst in function.code where inst.op == .MemZero or inst.op == .MemCopy
        {
            .checkBorders(inst.a, inst.imm)
            if inst.op == .MemCopy
            {
                .checkBorders(inst.b, inst.imm)
            }
        }
    }

    // Splits `size` bytes of `into` as the ones of `from` are, and tells whether that adds a scalar.
    mtd shareRange(from, into: SlotOrigin, size: u64)->bool
    {
        var changed = false
        var at      = .slots[from.slot].firstPiece
        while at != NoValue
        {
            let piece = .pieces[at]
            if piece.offset >= from.offset and piece.offset < from.offset + size
            {
                let offset = piece.offset - from.offset + into.offset
                changed = .addPiece(into.slot, cast(u32, offset), piece.type) or changed
            }

            at = piece.next
        }

        return changed
    }

    // Keeps the slots that a copy exchanges with memory in a way the scalars do not cover.
    mtd checkCopies(function: *IrFunction)
    {
        var changed = true
        while changed
        {
            changed = false

            // What a variable receives is judged once it is known to be built for another place.
            var isFilled = false
            for index in .copies
            {
                isFilled = .fillBuilt(ref function.code[index]) or isFilled
            }

            if isFilled
            {
                .shareScalars(function)
            }

            for index in .copies
            {
                let inst        = ref function.code[index]
                let target      = .origins[inst.a]
                let source      = .origins[inst.b]
                let keepsTarget = not .isPromoted(target)
                if keepsTarget == not .isPromoted(source)
                {
                    continue
                }

                // Bytes that no scalar covers can only be left out when they hold nothing.
                let promoted = keepsTarget ? source : target
                let state    = ref .slots[promoted.slot]
                let covered  = .coverageOf(promoted, inst.imm)
                let limit    = .isForDevice ? MaxPieces : state.isFilled and not state.isMixed ? MaxBuiltPieces : MaxCopiedPieces
                if covered.count > limit or keepsTarget and covered.size != inst.imm and state.isReceiver
                {
                    state.isKept = true
                    changed      = true
                }
            }
        }
    }

    // Splits all of the source of `copy` when the function writes some of its fields for a place in memory.
    //
    // The function writes them in any case. In the destination, they need no copy, which would also have to wait for
    // them. Returns true when that can add scalars.
    mtd fillBuilt(copy: *const IrInst)->bool
    {
        let source = .origins[copy.b]
        if not .isPromoted(source) or .isPromoted(.origins[copy.a])
        {
            return false
        }

        let state     = ref .slots[source.slot]
        let minStores = state.isMixed ? 1_u32 : 2
        if state.isFilled or state.exitCount > MaxExits or state.storeCount < minStores
        {
            return false
        }

        state.isFilled = true
        if state.isReceiver
        {
            .fill(source, copy.imm)
        }

        return state.isReceiver
    }

    // Adds scalars where a range has none.
    mtd fill(origin: SlotOrigin, size: u64)
    {
        let end = origin.offset + size
        var at  = origin.offset
        while at < end
        {
            // The first scalar from there on.
            var next = end
            var item = .slots[origin.slot].firstPiece
            while item != NoValue
            {
                let piece = ref .pieces[item]
                if piece.offset <= at and at < piece.offset + sizeOf(piece.type)
                {
                    at   = piece.offset + sizeOf(piece.type)
                    next = end
                    item = .slots[origin.slot].firstPiece
                    continue
                }

                if piece.offset > at
                {
                    next = Math.min(next, piece.offset)
                }

                item = piece.next
            }

            while at < next
            {
                let type: IrType = at % 8 == 0 and next - at >= 8 and not .isForDevice ? .I64 :
                                   at % 4 == 0 and next - at >= 4 ? .I32 :
                                   at % 2 == 0 and next - at >= 2 ? .I16 : .I8
                discard .addPiece(origin.slot, cast(u32, at), type)
                at += sizeOf(type)
            }
        }
    }

    // Counts the scalars in a range, and their bytes.
    mtd coverageOf(origin: SlotOrigin, size: u64)->struct {count: u32, size: u64}
    {
        var count = 0_u32
        var total = 0_u64
        var at    = .slots[origin.slot].firstPiece
        while at != NoValue
        {
            let piece = ref .pieces[at]
            if piece.offset >= origin.offset and piece.offset < origin.offset + size
            {
                count += 1
                total += sizeOf(piece.type)
            }

            at = piece.next
        }

        return {count, total}
    }

    mtd isPromoted(origin: SlotOrigin)->bool => origin.slot != NoValue and not .slots[origin.slot].isKept

    // Returns the scalar, or the vector, that holds byte `offset` of a slot.
    mtd pieceAt(slot: u32, offset: u64)->*const SlotPiece
    {
        var at = .slots[slot].firstPiece
        while offset < .pieces[at].offset or offset >= .pieces[at].offset + sizeOf(.pieces[at].type)
        {
            at = .pieces[at].next
        }

        return ref .pieces[at]
    }

    // Reads `target` at `offset` of `slot`, in `piece` and maybe the next one.
    mtd emitRead(target: u32, type: IrType, slot: u32, piece: *const SlotPiece, offset: u64)
    {
        if offset + sizeOf(type) > piece.offset + sizeOf(piece.type)
        {
            let end    = .pieceAt(slot, offset + sizeOf(type) - 1)
            let detail = packedDetail(.ByteAlign, .I8, false, cast(u8, offset - piece.offset))
            .emit({op: .Packed, type: type, dst: target, a: piece.value, b: end.value, imm: piece.value, detail: detail})
            return
        }

        if sizeOf(type) == sizeOf(piece.type)
        {
            .emitCopy(target, type, piece.value, piece.type)
            return
        }

        if hasLanes(piece.type)
        {
            .emitReadLanes(target, type, piece, cast(u32, offset - piece.offset) / 4)
            return
        }

        let lane   = cast(u8, (offset - piece.offset) / sizeOf(type))
        let detail = packedDetail(.Extract, type, piece.type == .V256, lane)
        .emit({op: .Packed, type: type, dst: target, a: piece.value, b: piece.value, imm: piece.value, detail: detail})
    }

    // Reads `target` from lane `first` of a vector on.
    mtd emitReadLanes(target: u32, type: IrType, piece: *const SlotPiece, first: u32)
    {
        let function = unwrap .function
        let lane     = laneOf(piece.type)
        let count    = laneCount(type)
        let isSame   = laneOf(type) == lane
        let given    = count == 1 ? lane : vectorTypeOf(lane, count)
        let into     = isSame ? target : function.addValue(given)
        if count == 1
        {
            .emit({op: .Extract, type: given, dst: into, a: piece.value, detail: first})
        }
        else
        {
            var lanes = 0_u32
            for i in count
            {
                lanes |= (first + i) << (4 * i)
            }

            .emit({op: .Shuffle, type: given, dst: into, a: piece.value, b: piece.value, detail: lanes})
        }

        if not isSame
        {
            .emit({op: .BitCast, type: type, dst: target, a: into})
        }
    }

    // Writes `source` from lane `first` of a vector on.
    mtd emitWriteLanes(piece: *const SlotPiece, first, source: u32, type: IrType)
    {
        let function = unwrap .function
        let lane     = laneOf(piece.type)
        let count    = laneCount(type)
        var given    = source
        if laneOf(type) != lane
        {
            let wanted = count == 1 ? lane : vectorTypeOf(lane, count)
            given = function.addValue(wanted)
            .emit({op: .BitCast, type: wanted, dst: given, a: source})
        }

        if count == 1
        {
            .emit({op: .Insert, type: piece.type, dst: piece.value, a: piece.value, b: given, detail: first})
            return
        }

        var lanes = 0_u32
        let whole = laneCount(piece.type)
        for i in whole
        {
            lanes |= (i >= first and i < first + count ? whole + i - first : i) << (4 * i)
        }

        .emit({op: .Shuffle, type: piece.type, dst: piece.value, a: piece.value, b: given, detail: lanes})
    }

    // Writes `source` at `offset` of the slot that `piece` belongs to.
    mtd emitWrite(piece: *const SlotPiece, offset: u64, source: u32, type: IrType)
    {
        if sizeOf(type) == sizeOf(piece.type)
        {
            .emitCopy(piece.value, piece.type, source, type)
            return
        }

        if hasLanes(piece.type)
        {
            .emitWriteLanes(piece, cast(u32, offset - piece.offset) / 4, source, type)
            return
        }

        let lane = cast(u8, (offset - piece.offset) / sizeOf(type))
        if type == .V128
        {
            // The second half gives the first one something to start from, in `joinHalves`.
            .hasHalves = .hasHalves or lane == 1
            if lane == 0
            {
                .emit({op: .Nop, dst: NoValue})
            }
        }

        let detail = packedDetail(.Insert, type, piece.type == .V256, lane)
        .emit({op: .Packed, type: piece.type, dst: piece.value, a: piece.value, b: source, imm: piece.value, detail: detail})
    }

    mtd rewrite(function: *IrFunction)
    {
        .function = function
        defer .function = null
        .code.clear()
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                .position = inst.position
                .rewriteInstruction(inst)
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
        if .hasHalves
        {
            .joinHalves(function)
        }
    }

    // Finds the vectors whose two halves are written, the low one first, and starts them from zeros.
    //
    // They would otherwise keep a half of what the variable held, that nothing reads: each turn of a loop would wait
    // for the one before it.
    mtd joinHalves(function: *IrFunction)
    {
        const MaxDistance = 24_u32

        .hasHalves = false
        for block in function.blocks
        {
            for at in block.first until block.first + block.count
            {
                let last = ref function.code[at]
                if not isHalf(last, 1)
                {
                    continue
                }

                let whole = last.dst
                var first = at
                while first > block.first and at - first < MaxDistance
                {
                    first -= 1
                    let inst = ref function.code[first]
                    if isHalf(inst, 0) and inst.dst == whole
                    {
                        .startHalves(function, first, at)
                        break
                    }

                    var isUsed = inst.dst == whole
                    visitReads(function, inst)
                    {
                        isUsed = isUsed or deref operand == whole
                    }

                    if isUsed
                    {
                        break
                    }
                }
            }
        }
    }

    // Writes the halves at `first` and at `last` through a value that starts from zeros.
    mtd startHalves(function: *IrFunction, first, last: u32)
    {
        let start = ref function.code[first - 1]
        if start.op != .Nop
        {
            return
        }

        let zeros = function.addValue(.V256)
        let low   = function.addValue(.V256)
        deref start = IrInst{op: .Const, type: .V256, dst: zeros, position: start.position}
        let half = ref function.code[first]
        half.dst = low
        half.a   = zeros
        half.imm = zeros
        let other = ref function.code[last]
        other.a   = low
        other.imm = low
    }

    mtd emit(inst: IrInst)
    {
        let added = append(ref .code)
        deref added    = inst
        added.position = .position
    }

    // Copies a value to another one of the same size.
    mtd emitCopy(target: u32, targetType: IrType, source: u32, sourceType: IrType)
    {
        .emit({op: targetType == sourceType ? .Copy : .BitCast, type: targetType, dst: target, a: source})
    }

    mtd rewriteInstruction(inst: *const IrInst)
    {
        switch inst.op
        {
        case .Load, .Store:
            let origin = .origins[inst.a]
            if not .isPromoted(origin)
            {
                .emit(deref inst)
                return
            }

            let offset = origin.offset + #wrap inst.imm
            let piece  = .pieceAt(origin.slot, offset)
            if inst.op == .Load
            {
                .emitRead(inst.dst, inst.type, origin.slot, piece, offset)
            }
            else
            {
                .emitWrite(piece, offset, inst.b, inst.type)
            }

        case .MemZero:
            let origin = .origins[inst.a]
            if not .isPromoted(origin)
            {
                .emit(deref inst)
                return
            }

            var at = .slots[origin.slot].firstPiece
            while at != NoValue
            {
                let piece = ref .pieces[at]
                if piece.offset >= origin.offset and piece.offset < origin.offset + inst.imm
                {
                    .emit({op: .Const, type: piece.type, dst: piece.value})
                }

                at = piece.next
            }

        case .MemCopy:
            .rewriteCopy(inst)

        default:
            .emit(deref inst)
        }
    }

    mtd rewriteCopy(inst: *const IrInst)
    {
        let target = .origins[inst.a]
        let source = .origins[inst.b]
        if not .isPromoted(target) and not .isPromoted(source)
        {
            .emit(deref inst)
            return
        }

        let origin = .isPromoted(target) ? target : source
        let state  = ref .slots[origin.slot]
        if not .isPromoted(target) and
           state.isCleared and
           .coverageOf(origin, inst.imm).size != inst.imm
        {
            .emit({op: .MemZero, dst: NoValue, a: inst.a, imm: inst.imm})
        }

        var at = state.firstPiece
        while at != NoValue
        {
            let piece = ref .pieces[at]
            at = piece.next
            if piece.offset < origin.offset or piece.offset >= origin.offset + inst.imm
            {
                continue
            }

            let offset = piece.offset - origin.offset
            if not .isPromoted(source)
            {
                .emit({op: .Load, type: piece.type, dst: piece.value, a: inst.b, imm: offset})
            }
            else if not .isPromoted(target)
            {
                .emit({op: .Store, type: piece.type, dst: NoValue, a: inst.a, b: piece.value, imm: offset})
            }
            else
            {
                let from = source.offset + offset
                .emitRead(piece.value, piece.type, source.slot, .pieceAt(source.slot, from), from)
            }
        }
    }
}

// Tells whether `inst` writes half `half` of a vector of 32 bytes.
private func isHalf(inst: *const IrInst, half: u32)->bool
{
    return inst.op == .Packed and
           vectorOpOf(inst.detail) == .Insert and
           packedLane(inst.detail) == .V128 and
           selectorOf(inst.detail) == half
}
