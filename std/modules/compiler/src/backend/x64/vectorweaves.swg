#global internal
#global namespace X64

using Core

// Holds the neighbor elements that a loop writes one by one at each iteration.
struct Weave
{
    group:  u32
    stride: u32     // Elements
    type:   IrType
    count:  u32                 // Those found
    first:  u32                 // Instruction that writes the first one
    disps:  [MaxFields] s64     // Offset of each from the address of the group
    ats:    [MaxFields] u32     // Instruction that writes each
    places: [MaxFields] u32     // Address of each
    values: [MaxFields] u32     // Value that each takes, or `NoValue` for `imm`
    imms:   [MaxFields] u64
}

// Joins the neighbor elements that a loop writes one by one in one store, such as the bytes of a pixel.
private impl Vectorizer
{
    // Returns the elements between two that `inst` writes, or zero when they are neighbors, or too far.
    mtd strideOf(inst: *const Inst, at: u32)->u32
    {
        let size = 1_u32 << sizeLog2(inst.type)
        let step = .addressStep(inst.c, at)
        if .fields > 1 or size > 2 or .mask != NoValue or step <= size or step > 4 or (step & (size - 1))
        {
            return 0
        }

        return cast(u32, step) / size
    }

    // Keeps one of the neighbor elements that the loop writes one by one, and writes them after the last.
    // The other accesses know the place of the first. In between, only a load can use an element of this iteration,
    // before the loop writes it.
    mtd classifyWeave(inst: *const Inst, stride, at: u32)->bool
    {
        let address = .body().addresses[inst.c]
        let size    = 1_u32 << sizeLog2(inst.type)
        let group   = .groupOf(address, stride * size)
        let disp    = address.disp - .groups[group].address.disp
        var found: maybe *Weave
        for ref weave in .weaves
        {
            if weave.group == group and
               weave.type == inst.type and
               weave.count < weave.stride and
               Math.abs(weave.disps[0] - disp) < stride * size
            {
                found = weave
            }
        }

        if not found
        {
            .weaves.add(Weave{group: group, stride: stride, type: inst.type, first: at})
            found = .weaves.backPtr()
        }

        // Each one once.
        let weave = found
        for i in weave.count where weave.disps[i] == disp or (Math.abs(weave.disps[i] - disp) & (size - 1))
        {
            return false
        }

        // Read the value here, since a later instruction can have the same name.
        var value = NoValue
        let lanes = stride * size == 2 ? IrType.I16 : .I32
        if not (inst.flags & .ImmB)
        {
            value = .elementOf(inst, lanes, at)
            if value == NoValue
            {
                return false
            }
        }

        let last = weave.count
        weave.disps[last]  = disp
        weave.ats[last]    = at
        weave.places[last] = inst.c
        weave.values[last] = value
        weave.imms[last]   = zeroExtend(inst.type, inst.imm)
        weave.count        += 1
        return weave.count < stride or .writeWeave(weave, lanes)
    }

    // Returns what `inst` writes, extended with zeros to lanes of type `lanes`, or repeated.
    mtd elementOf(inst: *const Inst, lanes: IrType, at: u32)->u32
    {
        let fact = .factOf(inst.b, at)
        if fact.kind != .Vector or not .setField(fact.field)
        {
            return fact.kind == .Invariant ? .broadcastOp(inst.type, inst.b) : NoValue
        }

        .body().vectorOps[fact.index].isRead = true
        return fact.isMask ? .numberOf(fact, lanes) : .extendLow(fact.index, inst.type, lanes, false)
    }

    // Writes the neighbor elements of `weave`, joined in lanes of type `lanes`.
    mtd writeWeave(weave: *const Weave, lanes: IrType)->bool
    {
        let bits  = 8_u32 << sizeLog2(weave.type)
        var least = 0_u32
        for i in 1 until weave.stride where weave.disps[i] < weave.disps[least]
        {
            least = i
        }

        var joined = NoValue
        var number = 0_u64
        for i in weave.stride
        {
            // Each is there once, so that the farthest one tells whether they are neighbors.
            let rank = cast(u32, weave.disps[i] - weave.disps[least]) >> sizeLog2(weave.type)
            if rank >= weave.stride
            {
                return false
            }

            var part = weave.values[i]
            if part == NoValue
            {
                number |= weave.imms[i] << (rank * bits)
                continue
            }

            if .body().vectorOps[part].shape == .Broadcast
            {
                part = .binaryOp(.And, lanes, part, .constantOp(lanes, zeroExtend(weave.type, Swag.U64.Max) << (rank * bits)))
            }
            else
            {
                part = .shiftOp(.Shl, lanes, part, rank * bits)
            }

            joined = joined == NoValue ? part : .binaryOp(.Or, lanes, joined, part)
        }

        // All the loads come before this store, which is right for those that read what the loop has not written yet.
        for ref access in .accesses where access.group == weave.group and not access.isStore
        {
            for i in weave.stride where weave.disps[i] == access.disp and access.at[0] < weave.ats[i]
            {
                let isWhole = .body().vectorOps[access.op].from == weave.type
                access.before = isWhole ? weave.first : access.before
            }
        }

        let constants = joined == NoValue or number != 0 ? .constantOp(lanes, number) : NoValue
        joined = joined == NoValue ? constants : constants == NoValue ? joined : .binaryOp(.Or, lanes, joined, constants)
        let store = VectorOp{shape: .Store, type: lanes, from: lanes, a: joined, imm: weave.stride == 3 ? 3_u64 : 0}
        return .accessOp(store, weave.places[least], weave.first) != NoValue
    }
}
