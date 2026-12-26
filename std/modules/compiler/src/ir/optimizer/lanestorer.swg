#global internal

using Core

// Stores at once the lanes of a vector that go to consecutive places, and converts them together.
//
// ```text
// a = v[0], b = v[1]                    t = v as integers of 32 bits
// p[0] = a as s16                       t = the low half of each lane, side by side
// p[1] = b as s16                       p[0, 1] = the first 32 bits of t
// ```
//
// The vector often comes from [[Compiler.LanePacker]]. The stores that come first wait for the last one, so nothing in between can
// touch the same bytes.
struct LaneStorer
{
    private
    {
        reads:  Array!{u32}     // Number of reads of each value
        ends:   Array!{LaneEnd}
        isGone: Array!{bool}     // This store waits for another one, for the instructions of the block
        code:   Array!{IrInst}
        packed: Array!{IrInst}     // The new instructions
        groups: Array!{StoreGroup}
        finder: PlaceFinder
    }
}

private const MaxLanes = 4_u32

// A store of a lane.
private struct LaneEnd
{
    at:          u32     // Its place in the block
    vector:      u32
    lane:        u32
    type:        IrType     // Of what it writes
    isTruncated: bool       // The lane is a float, and the store writes an integer
}

// Instructions `first` to `last` of `packed`, which take the place of store `at` of the block.
private struct StoreGroup
{
    at: u32
    first, last: u64
}

impl LaneStorer
{
    // Changes the stores that can be, and tells whether there was one. `places` tells where the variables of the module are.
    mtd run(function: *IrFunction, places: [..] const KeptPlace)->bool
        where ends .finder.homes
        where ends .reads
    {
        var hasLanes = false
        for ref inst in function.code
        {
            hasLanes = hasLanes or isLane(inst)
        }

        if not hasLanes
        {
            return false
        }

        .prepare(function)
        var isChanged = false
        for number in cast(u32, function.blocks.count)
        {
            if .runBlock(function, places, number)
            {
                .prepare(function)
                isChanged = true
            }
        }

        return isChanged
    }
}

private func isLane(inst: *const IrInst)->bool
{
    return inst.op == .Packed and
           vectorOpOf(inst.detail) == .Extract and
           not isWideVector(inst.detail) and
           sizeOf(packedLane(inst.detail)) == 4
}

private func holds(group: [..] const u32, k: u32)->bool
{
    for other in group where other == k
    {
        return true
    }

    return false
}

private impl LaneStorer
{
    mtd prepare(function: *IrFunction)
    {
        .finder.prepare(function)
        reset(ref .reads, function.values.count, 0_u32)
        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                .reads[deref operand] += 1
            }
        }
    }

    mtd runBlock(function: *IrFunction, places: [..] const KeptPlace, number: u32)->bool
    {
        let first = function.blocks[number].first
        let count = function.blocks[number].count
        .ends.clear()
        for k in count where function.code[first + k].op == .Store
        {
            var end: LaneEnd
            if .findLane(function, ref function.code[first + k], ref end)
            {
                end.at = k
                .ends.add(end)
            }
        }

        if .ends.count < 2
        {
            return false
        }

        reset(ref .isGone, count, false)
        .packed.clear()
        .groups.clear()
        var isChanged = false
        for ref end in .ends where not end.lane and not .isGone[end.at]
        {
            for width in [MaxLanes, MaxLanes / 2]
            {
                if .tryStore(function, places, first, end, width)
                {
                    isChanged = true
                    break
                }
            }
        }

        if isChanged
        {
            .rebuild(function, number)
        }

        return isChanged
    }

    // Finds the lane that a store writes, when nothing else reads what it becomes.
    mtd findLane(function: *IrFunction, store: *const IrInst, end: *LaneEnd)->bool
    {
        var def = .onlyRead(function, store.b)
        end.type = store.type
        if def and def.op == .Truncate
        {
            def = .onlyRead(function, def.a)
        }

        if def and (def.op == .FloatToIntS or def.op == .FloatToIntU and sizeOf(def.type) < 4)
        {
            if sizeOf(def.type) > 4 or function.values[def.a] != .F32
            {
                return false
            }

            end.isTruncated = true
            def = .onlyRead(function, def.a)
        }

        if not def or not isLane(def) or .finder.homes[def.a] == NoValue
        {
            return false
        }

        end.vector = def.a
        end.lane   = selectorOf(def.detail)
        return true
    }

    // Returns the instruction that computes `value`, when it is the only one and has one reader.
    mtd onlyRead(function: *IrFunction, value: u32)->maybe *const IrInst
    {
        let home = .finder.homes[value]
        return home != NoValue and .reads[value] == 1 ? ref function.code[home] : null
    }

    // Writes one store instead of `width` ones, of which `end` has the first lane. Tells whether it can.
    mtd tryStore(function: *IrFunction, places: [..] const KeptPlace, first: u32, end: *const LaneEnd, width: u32)->bool
    {
        let start = ref function.code[first + end.at]
        var group: [MaxLanes] u32
        group[0] = end.at
        var last = end.at
        for lane in 1_u32 until width
        {
            var found = NoValue
            for ref other in .ends
            {
                var bytes: u64
                if other.lane == lane and
                   other.vector == end.vector and
                   other.type == end.type and
                   other.isTruncated == end.isTruncated and
                   not .isGone[other.at] and
                   .finder.findDistance(function, start, ref function.code[first + other.at], first, first + Math.max(end.at, other.at), ref bytes) and
                   bytes == lane * sizeOf(end.type)
                {
                    found = other.at
                    break
                }
            }

            if found == NoValue
            {
                return false
            }

            group[lane] = found
            last        = Math.max(last, found)
        }

        if .finder.homes[start.a] == NoValue and (start.a >= function.paramCount or .isWritten(function, start.a))
        {
            return false
        }

        for k in group[until width]
        {
            if not .canWait(function, places, first, k, last, group[until width])
            {
                return false
            }
        }

        for k in group[until width]
        {
            .isGone[k] = true
        }

        .writeStore(function, end, start, last, cast(u64, width) * sizeOf(end.type))
        return true
    }

    mtd isWritten(function: *IrFunction, value: u32)->bool
    {
        for ref inst in function.code where inst.dst == value and writesValue(inst)
        {
            return true
        }

        return false
    }

    // Tells whether store `k` can move just before instruction `last`, over all but those of `group`.
    mtd canWait(function: *IrFunction, places: [..] const KeptPlace, first, k, last: u32, group: [..] const u32)->bool
    {
        let store = ref function.code[first + k]
        let place = .finder.placeOf(function, places, store)
        for i in k + 1 until last where not holds(group, i)
        {
            let inst = ref function.code[first + i]
            if inst.op != .Load and inst.op != .Store
            {
                if traitsOf(inst.op) & (.Effect | .LoadsMemory)
                {
                    return false
                }

                continue
            }

            var bytes: u64
            let other   = .finder.placeOf(function, places, inst)
            let isApart = areApart(ref place, sizeOf(store.type), ref other, sizeOf(inst.type)) or
                          .finder.findDistance(function, store, inst, first, first + last, ref bytes) and
                          areFar(0, sizeOf(store.type), bytes, sizeOf(inst.type))
            if not isApart
            {
                return false
            }
        }

        return true
    }

    // Writes in `packed` what stores `bytes` bytes instead of instruction `last`, whose place they keep.
    mtd writeStore(function: *IrFunction, end: *const LaneEnd, start: *const IrInst, last: u32, bytes: u64)
    {
        // The bytes of each lane that go to memory, side by side.
        const Halves = 0x0D0C_0908_0504_0100_u64
        const Bytes  = 0x0C08_0400_0C08_0400_u64

        let position = start.position
        let before   = .packed.count
        var vector   = end.vector
        if end.isTruncated
        {
            vector = .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: vector, b: vector, imm: vector, detail: packedDetail(.TruncToInt, .I32, false), position: position})
        }

        let size = sizeOf(end.type)
        if size < 4
        {
            let order = .emit(function, IrInst{op: .Const, type: .V128, dst: NoValue, imm: size == 2 ? Halves : Bytes, position: position})
            vector = .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: vector, b: order, imm: vector, detail: packedDetail(.Permute, .I8, false), position: position})
        }

        var type: IrType = .V128
        if bytes < 16
        {
            type   = bytes == 8 ? .I64 : .I32
            vector = .emit(function, IrInst{op: .Packed, type: type, dst: NoValue, a: vector, b: vector, imm: vector, detail: packedDetail(.Extract, type, false), position: position})
            if bytes == 2
            {
                type   = .I16
                vector = .emit(function, IrInst{op: .Truncate, type: .I16, dst: NoValue, a: vector, position: position})
            }
        }

        .packed.add(IrInst{op: .Store, type: type, dst: NoValue, a: start.a, b: vector, imm: start.imm, position: position})
        .groups.add(StoreGroup{at: last, first: before, last: .packed.count})
    }

    mtd emit(function: *IrFunction, inst: IrInst)->u32
    {
        let value = function.addValue(inst.type)
        .packed.add(inst)
        .packed.backPtr().dst = value
        return value
    }

    mtd rebuild(function: *IrFunction, number: u32)
    {
        .code.clear()
        .code.reserve(function.code.count + .packed.count)
        for ref block, i in function.blocks
        {
            let start = cast(u32, .code.count)
            for k in block.count
            {
                for group in .groups where i == number and group.at == k
                {
                    .code.add(.packed.toSlice()[group.first until group.last])
                }

                if i != number or not .isGone[k]
                {
                    .code.add(function.code[block.first + k])
                }
            }

            block.first = start
            block.count = cast(u32, .code.count) - start
        }

        swap(ref function.code, ref .code)
    }
}
