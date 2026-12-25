#global internal
#global namespace X64

using Core

// Changes an integer in memory with one instruction instead of three.
//
// ```text
// x = count[i]
// x = x + 1            count[i] += 1
// count[i] = x
// ```
//
// The code is shorter and needs no register. It also counts in memory that nothing has used yet: the first access to a
// page is then a write, and the system gives the page at once instead of a shared page of zeros before it.
//
// The value must have no other use, and nothing between the load and the store can write memory or change the address.
struct StoreUpdater
{
    private
    {
        target: maybe *Body
        first:  u32     // First instruction of the block
        at:     u32     // The store
    }
}

private const MaxDistance = 32_u32

impl StoreUpdater
{
    mtd run(body: *Body)
        where .target keeps body
    {
        .target = body
        for block in body.blocks
        {
            .first = block.first
            for i in block.first until block.end where body.insts[i].op == .Store
            {
                .at = i
                .update(ref body.insts[i])
            }
        }
    }
}

private impl StoreUpdater
{
    #[Swag.Inline]
    mtd const body()->*Body => unwrap .target

    // Makes `store` do the work of the operation that gives its value, when this one reads the same place.
    mtd update(store: *Inst)
    {
        if store.form != .None or store.flags != .Zero or store.type > .I64
        {
            return
        }

        let operation = .innerDef(store.b)
        if not operation or
           operation.type != store.type or
           operation.form != .None or
           operation.flags & ~(.ImmB | .MemB) != .Zero
        {
            return
        }

        switch operation.op
        {
        case .Add, .Sub, .And, .Or, .Xor: break
        default: return
        }

        var other = operation.b
        var from  = .indexOf(operation)
        let since = from
        if operation.flags & .MemB
        {
            // The operation reads its second operand itself.
            if operation.op == .Sub or not .isSamePlace(operation.c, store.c)
            {
                return
            }

            other = operation.a
        }
        else
        {
            var load = .loadOf(operation.a, store)
            if not load and
               operation.flags == .Zero and
               operation.op != .Sub and
               operation.a != operation.b
            {
                load  = .loadOf(operation.b, store)
                other = operation.a
            }

            if not load
            {
                return
            }

            from = .indexOf(load)
        }

        let isImmediate = operation.flags & .ImmB == .ImmB
        let imm         = isImmediate ? signExtend(store.type, operation.imm) : 0
        if store.type == .I16 and not fits8(imm) or not fits32(imm) or not .isQuiet(from, store) or not isImmediate and not .isSame(other, since)
        {
            return
        }

        // The value goes away, with the instructions that nothing uses any more.
        let value = store.b
        let op    = operation.op
        if not isImmediate
        {
            .body().values[other].uses += 1
        }

        .body().release(value)
        store.form  = .Update
        store.width = cast(u8, op)
        store.b     = isImmediate ? NoValue : other
        store.imm   = cast #bit(u64, imm)
        store.flags = isImmediate ? .ImmB : .Zero
    }

    // Returns the instruction of the block that computes `value` for its only use, if there is one.
    mtd innerDef(value: u32)->maybe *Inst
    {
        if value == NoValue
        {
            return null
        }

        let info = ref .body().values[value]
        if info.uses != 1 or
           info.defs != 1 or
           info.lastDef <= .first or
           info.lastDef > .at or
           .at - info.lastDef > MaxDistance
        {
            return null
        }

        let def = ref .body().insts[info.lastDef - 1]
        return def.dst == value ? def : null
    }

    // Returns the load that gives `value` from the place that `store` writes, if there is one.
    mtd loadOf(value: u32, store: *const Inst)->maybe *Inst
    {
        let def    = .innerDef(value)
        let isLoad = def and
                     def.op == .Load and
                     def.form == .None and
                     def.type == store.type and
                     .isSamePlace(def.c, store.c)
        return isLoad ? def : null
    }

    mtd isSamePlace(left, right: u32)->bool
    {
        let a = ref .body().addresses[left]
        let b = ref .body().addresses[right]
        return a.kind == b.kind and
               a.base == b.base and
               a.index == b.index and
               a.scale == b.scale and
               a.disp == b.disp
    }

    // Tells whether nothing after the instruction at `from` writes memory before `store`, or changes its address.
    mtd isQuiet(from: u32, store: *const Inst)->bool
    {
        for i in from + 1 until .at
        {
            let inst = ref .body().insts[i]
            if traits(inst.op) & .Writes or inst.flags & .Vector
            {
                return false
            }
        }

        let address = ref .body().addresses[store.c]
        return .isSame(address.index, from) and (address.kind != .Value or .isSame(address.base, from))
    }

    // Tells whether `value` is the same at the store as where the instruction at `since` reads it.
    mtd isSame(value, since: u32)->bool
    {
        if value == NoValue
        {
            return true
        }

        for i in since until .at where .body().insts[i].dst == value
        {
            return false
        }

        return true
    }

    mtd indexOf(inst: *const Inst)->u32 => .body().values[inst.dst].lastDef - 1
}
