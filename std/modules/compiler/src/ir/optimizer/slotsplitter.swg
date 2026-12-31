#global #[Swag.StrictSafety]
#global internal

using Core

// Gives each member of a structure on the stack a variable of its own, for a device.
//
// A structure that holds an array read at an index known when it runs has to stay in memory. Its other members do not:
// once apart, [[Compiler.SlotPromoter]] makes values of them. This runs before the addresses are simplified, when each
// one still names its member before it adds an index.
struct SlotSplitter
{
    private
    {
        #[Swag.View]
        device:    maybe *const IrDevice
        #[Swag.View]
        function:  maybe *IrFunction
        writes:    Array!{u32}
        constants: Array!{u32}     // Instruction that writes each constant, or `NoValue`
        origins:   Array!{MemberOrigin}
        slots:     Array!{SplitSlot}
        code:      Array!{IrInst}
        position:  u32
    }
}

// Names the place in a slot that a value is the address of.
private struct MemberOrigin
{
    slot:     u32 = NoValue
    offset:   u64      // The part known now, up to the first index
    isInside: bool     // An index was added: it stays in the member at `offset`
}

private struct SplitSlot
{
    isKept:    bool     // What its address is used for is not known
    isIndexed: bool     // An index known when the function runs is added to its address
    first:     u32 = NoValue     // Slot of its first member, once split
}

private const MaxMembers = 64_u32

impl SlotSplitter
{
    // Splits the slots of `function`, whose types `device` describes, and tells whether there was one.
    mtd run(function: *IrFunction, device: *const IrDevice)->bool
        where .function keeps function
        where .device keeps device
        where ends .code
        where ends .constants
        where ends .writes
        where ends function
        where ends any IrFunction.values
    {
        const MaxDepth = 4
        .function = function
        .device   = device
        var changed = false
        for _ in MaxDepth
        {
            if function.slots.isEmpty() or not .runOnce(function)
            {
                break
            }

            changed = true
        }

        return changed
    }
}

private impl SlotSplitter
{
    mtd runOnce(function: *IrFunction)->bool
    {
        .findOrigins(function)
        .findUses(function)
        var found = false
        for i in .slots.count
        {
            let layout = .structureOf(cast(u32, i))
            if layout and .slots[i].isIndexed and not .slots[i].isKept
            {
                .slots[i].first = cast(u32, function.slots.count)
                found = true
                for at in layout.count
                {
                    let member = .device!.members[layout.first + at]
                    function.slots.add(IrSlot{size: .device.layouts[member.layout].size, align: function.slots[i].align, layout: member.layout})
                }
            }
        }

        if found
        {
            .rewrite(function)
        }

        return found
    }

    // Returns the layout of a slot that holds a structure, or null.
    mtd structureOf(slot: u32)->maybe *const IrLayout
    {
        let it = ref .function!.slots[slot]
        if it.isShown or it.layout == NoValue
        {
            return null
        }

        let layout = ref .device!.layouts[it.layout]
        return layout.kind == .Structure and layout.count <= MaxMembers ? layout : null
    }

    mtd findOrigins(function: *IrFunction)
    {
        reset(ref .writes, function.values.count, 0)
        reset(ref .constants, function.values.count, NoValue)
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for ref inst, i in function.code where writesValue(inst)
        {
            .writes[inst.dst] += 1
            if inst.op == .Const
            {
                .constants[inst.dst] = cast(u32, i)
            }
        }

        .slots.clear()
        .slots.resize(function.slots.count)
        .origins.clear()
        .origins.resize(function.values.count)
        for ref inst in function.code where writesValue(inst) and .writes[inst.dst] == 1
        {
            let origin = ref .origins[inst.dst]
            switch inst.op
            {
            case .SlotAddress:
                deref origin = {inst.a, inst.imm, false}

            case .Copy:
                deref origin = .origins[inst.a]

            case .Add where .origins[inst.a].slot != NoValue and .origins[inst.b].slot == NoValue:
                deref origin = .origins[inst.a]
                if origin.isInside
                {
                    break
                }

                if .writes[inst.b] == 1 and .constants[inst.b] != NoValue
                {
                    origin.offset += #wrap function.code[.constants[inst.b]].imm
                }
                else
                {
                    origin.isInside = true
                    .slots[origin.slot].isIndexed = true
                }

            default:
                break
            }
        }
    }

    // Finds the slots whose address goes where it cannot be followed.
    mtd findUses(function: *IrFunction)
    {
        for ref inst in function.code
        {
            if writesValue(inst) and .origins[inst.dst].slot != NoValue
            {
                let origin = .origins[inst.dst]
                if origin.isInside and .memberAt(origin.slot, origin.offset) == NoValue
                {
                    .slots[origin.slot].isKept = true
                }

                continue
            }

            let isAccess = inst.op == .Load or inst.op == .Store
            let isRange  = inst.op == .MemZero or inst.op == .MemCopy
            visitReads(function, inst)
            {
                let origin = .origins[deref operand]
                if origin.slot == NoValue
                {
                    continue
                }

                let isAddress = (isAccess or isRange) and operand == ref inst.a or inst.op == .MemCopy and operand == ref inst.b
                if not isAddress or isAccess and not origin.isInside and not .fits(origin, inst)
                {
                    .slots[origin.slot].isKept = true
                }
            }

            // Both operands of a store can be the same value.
            if inst.op == .Store and .origins[inst.b].slot != NoValue
            {
                .slots[.origins[inst.b].slot].isKept = true
            }
        }
    }

    // Tells whether an access at a place known now stays in one member.
    mtd fits(origin: MemberOrigin, inst: *const IrInst)->bool
    {
        let start = origin.offset + #wrap inst.imm
        let first = .memberAt(origin.slot, start)
        return first != NoValue and first == .memberAt(origin.slot, start + sizeOf(inst.type) - 1)
    }

    // Returns the member that holds the byte `offset` of a slot, or `NoValue`.
    mtd memberAt(slot: u32, offset: u64)->u32
    {
        let layout = .structureOf(slot)
        if not layout
        {
            return NoValue
        }

        for i in layout.count
        {
            let member = ref .device!.members[layout.first + i]
            if offset >= member.offset and offset - member.offset < .device.layouts[member.layout].size
            {
                return i
            }
        }

        return NoValue
    }

    mtd isSplit(origin: MemberOrigin)->bool => origin.slot != NoValue and not origin.isInside and .slots[origin.slot].first != NoValue

    mtd rewrite(function: *IrFunction)
    {
        .code.clear()
        rewriteBlocks(function, ref .code)
        {
            for at in block.first until block.first + block.count
            {
                var inst = function.code[at]
                .position = inst.position
                switch inst.op
                {
                case .Load, .Store where .isSplit(.origins[inst.a]):
                    let place = .placeOf(.origins[inst.a], inst.imm)
                    inst.a   = .addressOf(place.slot, 0)
                    inst.imm = place.offset

                case .Add where .isSplit(.origins[inst.a]) and writesValue(ref inst) and .origins[inst.dst].isInside:
                    let place = .placeOf(.origins[inst.a], 0)
                    inst.a = .addressOf(place.slot, place.offset)

                case .MemZero, .MemCopy:
                    if .isSplit(.origins[inst.a]) or inst.op == .MemCopy and .isSplit(.origins[inst.b])
                    {
                        .splitRange(inst)
                        continue
                    }

                default:
                    break
                }

                .code.add(inst)
            }
        }
    }

    // Returns the slot of a member, and the place in it, of what is `more` bytes after an address.
    mtd placeOf(origin: MemberOrigin, more: u64)->struct {slot: u32, offset: u64}
    {
        let offset = origin.offset + #wrap more
        let index  = .memberAt(origin.slot, offset)
        let layout = unwrap .structureOf(origin.slot)
        return {.slots[origin.slot].first + index, offset - .device!.members[layout.first + index].offset}
    }

    mtd emit(inst: IrInst)->u32
    {
        var made = inst
        made.position = .position
        .code.add(made)
        return inst.dst
    }

    mtd addressOf(slot: u32, offset: u64)->u32
    {
        return .emit({op: .SlotAddress, type: .I64, dst: .function!.addValue(.I64), a: slot, b: NoValue, imm: offset})
    }

    // Writes the part of `inst` that concerns each member, for one side or for both.
    mtd splitRange(inst: IrInst)
    {
        var done = 0_u64
        while done < inst.imm
        {
            let target = .partOf(inst.a, done, inst.imm - done)
            let source = inst.op == .MemCopy ? .partOf(inst.b, done, inst.imm - done) : target
            let size   = Swag.min(target.size, source.size)
            if not target.isHole and not source.isHole
            {
                var part = inst
                part.a   = .addressAt(inst.a, done)
                part.b   = inst.op == .MemCopy ? .addressAt(inst.b, done) : inst.b
                part.imm = size
                .code.add(part)
            }

            done += size
        }
    }

    // Returns how many bytes from `done` on are in the same member. Nothing reads the ones between two members.
    mtd partOf(address: u32, done, left: u64)->struct {size: u64, isHole: bool}
    {
        let origin = .origins[address]
        if not .isSplit(origin)
        {
            return {left, false}
        }

        let offset = origin.offset + #wrap done
        let layout = unwrap .structureOf(origin.slot)
        var next   = left
        for i in layout.count
        {
            let member = ref .device!.members[layout.first + i]
            let size   = .device.layouts[member.layout].size
            if offset >= member.offset and offset - member.offset < size
            {
                return {Swag.min(left, member.offset + size - offset), false}
            }

            if member.offset > offset
            {
                next = Swag.min(next, member.offset - offset)
            }
        }

        return {next, true}
    }

    mtd addressAt(address: u32, done: u64)->u32
    {
        let origin = .origins[address]
        if .isSplit(origin)
        {
            let place = .placeOf(origin, done)
            return .addressOf(place.slot, place.offset)
        }

        if done == 0
        {
            return address
        }

        let more = .emit({op: .Const, type: .I64, dst: .function!.addValue(.I64), a: NoValue, b: NoValue, imm: done})
        return .emit({op: .Add, type: .I64, dst: .function.addValue(.I64), a: address, b: more})
    }
}
