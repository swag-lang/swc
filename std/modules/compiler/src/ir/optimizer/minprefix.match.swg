#global #[Swag.StrictSafety]
#global internal

using Core

impl MinPrefix
{
    mtd matches(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, h: u32)->bool
        where ends .temporary
    {
        let start = f.blocks[h].first
        let code  = f.code.toSlice()[start until start + 20]
        const Ops = [IrOp.Shl, .Add, .Load, .Add, .Add, .Load, .Ne, .ExtendU, .Add, .LtU, .Add, .Add, .Select, .LtU, .Select, .Store, .Copy, .Add, .LtU, .Branch]
        for op, i in Ops where code[i].op != op
        {
            return false
        }

        .index  = code[0].a
        .row    = code[1].a
        .bytes  = code[4].a
        .key    = code[6].a
        .corner = code[8].a
        .left   = code[9].b
        .limit  = defs.numberOf(f, code[18].b, 0)
        if .limit < 33 or
           .limit > 1 << 30 or
           .left == .corner or
           code[0].type != .I64 or
           defs.numberOf(f, code[0].b, 0) != 2 or
           code[1].b != code[0].dst or
           code[2].a != code[1].dst or
           code[2].imm != 0 or
           code[2].type != .I32 or
           code[3].a != .index or
           defs.numberOf(f, code[3].b, 0) != Swag.U64.Max or
           code[4].b != code[3].dst or
           code[5].a != code[4].dst or
           code[5].imm != 0 or
           code[5].type != .I8 or
           code[6].b != code[5].dst or
           code[7].a != code[6].dst or
           code[8].b != code[7].dst
        {
            return false
        }

        let up = code[2].dst
        if code[9].a != up or
           code[10].a != up or
           defs.numberOf(f, code[10].b, 0) != 1 or
           code[11].a != .left or
           code[11].b != code[10].b or
           code[12].imm != code[9].dst or
           code[12].a != code[10].dst or
           code[12].b != code[11].dst or
           code[13].a != code[8].dst or
           code[13].b != code[12].dst or
           code[14].imm != code[13].dst or
           code[14].a != code[8].dst or
           code[14].b != code[12].dst or
           code[14].dst != .left or
           code[15].a != code[1].dst or
           code[15].b != .left or
           code[15].imm != 0 or
           code[15].type != .I32 or
           code[16].dst != .corner or
           code[16].a != up or
           code[17].dst != .index or
           code[17].a != .index or
           defs.numberOf(f, code[17].b, 0) != 1 or
           code[18].a != .index or
           code[19].dst != code[18].dst
        {
            return false
        }

        let row   = defs.instructionOf(f, .row)
        let bytes = defs.instructionOf(f, .bytes)
        if row == null or bytes == null
        {
            return false
        }

        let a = KeptCode.objectAt(places, row, .limit * 4 + 1)
        let b = KeptCode.objectAt(places, bytes, .limit)
        if a == NoValue or b == NoValue or a == b
        {
            return false
        }

        let entry = f.blocks[h - 1]
        .dynamicStart = true
        for i in entry.first until entry.first + entry.count - 1
        {
            let item = ref f.code[i]
            if writesValue(item) and item.dst == .index
            {
                if item.op != .Copy or defs.numberOf(f, item.a, 0) != 1
                {
                    return false
                }

                .dynamicStart = false
            }
        }

        // The vector exit reconstructs only the two carries and the index.
        reset(ref .temporary, f.values.count, false)
        for k in 19_u32 where k != 14 and k != 15 and k != 16 and k != 17
        {
            let v = code[k].dst
            if defs.isVariable[v] or v == .left or v == .corner or v == .index
            {
                return false
            }

            .temporary[v] = true
        }

        if .temporary[.key]
        {
            return false
        }

        for block, i in f.blocks where i != h
        {
            for k in block.first until block.first + block.count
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
