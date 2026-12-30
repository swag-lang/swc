#global internal

using Core

// Four six-bit fields of three bytes choose four bytes from a table. Sixteen
// independent choices fit in a vector, whatever the contents of the table.
struct SextetPacker
{
    private
    {
        defs:     maybe *const Definitions
        code:     Array!{IrInst}
        first:    u32
        end:      u32
        source:   u32
        target:   u32
        table:    u32
        index:    u32
        offset:   u32
        last:     u32
        count:    u64
        position: u32
        lowFirst: bool
    }
}

impl SextetPacker
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if places.count < 3
        {
            return false
        }

        for loop in graph.loops
        {
            let header = loop.header
            let last   = f.terminatorOf(header)
            let preds  = graph.predecessorsOf(header)
            if header == 0 or
               last.op != .Branch or
               last.a != header or
               last.b == header or
               preds.count != 2 or
               f.blocks[header].count < 32
            {
                continue
            }

            let entry = preds[0] == header ? preds[1] : preds[0]
            if f.terminatorOf(entry).op != .Jump
            {
                continue
            }

            .first = f.blocks[header].first
            .end   = .first + f.blocks[header].count - 5
            .defs  = graph.describeValues(f)
            if .matches(f, entry, places)
            {
                .write(f, entry, header)
                return true
            }
        }

        return false
    }
}

private impl SextetPacker
{
    // Match only the single definitions of this iteration, before either cursor advances.
    mtd read(f: *IrFunction, value: u32, op: IrOp, type: IrType)->IrInst
    {
        if value != NoValue
        {
            let at = .defs!.homeOf(value)
            if at >= .first and at < .end
            {
                let inst = f.code[at]
                if inst.op == op and inst.type == type and inst.imm == 0
                {
                    return inst
                }
            }
        }

        return {op: .Nop, dst: NoValue, a: NoValue, b: NoValue}
    }

    mtd number(f: *IrFunction, value: u32)->u64
    {
        return value == NoValue ? Swag.U64.Max : .defs!.numberOf(f, value, Swag.U64.Max)
    }

    mtd starts(f: *IrFunction, entry, cursor: u32, start: u64)->bool
    {
        let block = f.blocks[entry]
        var found = false
        for at in block.first until block.first + block.count
        {
            let inst = ref f.code[at]
            if inst.dst == cursor and writesValue(inst)
            {
                found = inst.op == .Copy and .number(f, inst.a) == start or inst.op == .Const and inst.imm == start
            }
        }

        return found
    }

    mtd atOffset(f: *IrFunction, value, base: u32, offset: u64)->bool
    {
        if not offset
        {
            return value == base
        }

        let sum = .read(f, value, .Add, .I64)
        return sum.a == base and .number(f, sum.b) == offset
    }

    // Follow table[(word >> shift) & 63] back to word. Its top field needs no mask.
    mtd field(f: *IrFunction, store: *const IrInst, lane: u32)->u32
    {
        let dest = .read(f, store.a, .Add, .I64)
        let load = .read(f, store.b, .Load, .I8)
        let key  = .read(f, load.a, .Add, .I64)
        if lane == 0
        {
            .target = dest.a
            .table  = key.a
        }

        if dest.a != .target or key.a != .table or not .atOffset(f, dest.b, .offset, lane)
        {
            return NoValue
        }

        var value = .read(f, key.b, .ExtendU, .I64).a
        let mask  = .read(f, value, .And, .I32)
        if .number(f, mask.b) == 63
        {
            value = mask.a
        }
        else if lane != 0
        {
            return NoValue
        }

        if lane == 3
        {
            return value
        }

        let shift = .read(f, value, .ShrU, .I32)
        return .number(f, shift.b) == 18 - 6 * lane ? shift.a : NoValue
    }

    // The input bytes can come in either order. The middle one is always shifted by eight.
    mtd triplet(f: *IrFunction, word: u32)->bool
    {
        var rest = word
        for lane in 3_u32
        {
            var value = rest
            if lane != 2
            {
                let join = .read(f, rest, .Or, .I32)
                value = join.b
                rest  = join.a
            }

            if lane != 0
            {
                let shift = .read(f, value, .Shl, .I32)
                if .number(f, shift.b) != lane * 8
                {
                    return false
                }

                value = shift.a
            }

            let load = .read(f, .read(f, value, .ExtendU, .I32).a, .Load, .I8)
            let addr = .read(f, load.a, .Add, .I64)
            if lane == 0
            {
                .source   = addr.a
                .lowFirst = addr.b == .index
            }

            let offset = .lowFirst ? lane : 2 - lane
            if addr.a != .source or not (offset == 2 ? addr.b == .last : .atOffset(f, addr.b, .index, offset))
            {
                return false
            }
        }

        return true
    }

    mtd object(f: *IrFunction, places: [..] const KeptPlace, value: u32, size: u64, readOnly = false)->u32
    {
        if value == NoValue
        {
            return NoValue
        }

        let root = .defs!.instructionOf(f, value)
        if not root
        {
            return NoValue
        }

        // A place includes its trailing byte. The table must be immutable since the
        // shuffles read all of it even if the original indices skip some entries.
        if not readOnly
        {
            return KeptCode.objectAt(places, root, size + 1)
        }

        if root.op != .GlobalAddress or root.a == WholeData or root.detail != 1
        {
            return NoValue
        }

        let place = KeptCode.findPlace(places, root.imm)
        return place != NoValue and places[place].offset == root.imm and places[place].size > size ? place : NoValue
    }

    mtd matches(f: *IrFunction, entry: u32, places: [..] const KeptPlace)->bool
    {
        let outStep = ref f.code[.end]
        let inStep  = ref f.code[.end + 1]
        let next    = ref f.code[.end + 2]
        let test    = ref f.code[.end + 3]
        if test.op != .LtS or
           test.type != .I64 or
           test.dst != f.code[.end + 4].dst or
           inStep.op != .Add or
           inStep.type != .I64 or
           inStep.dst != inStep.a or
           .number(f, inStep.b) != 3 or
           outStep.op != .Add or
           outStep.type != .I64 or
           outStep.dst != outStep.a or
           .number(f, outStep.b) != 4 or
           next.op != .Add or
           next.type != .I64 or
           next.a != inStep.dst or
           .number(f, next.b) != 2 or
           next.dst != test.a
        {
            return false
        }

        .index  = inStep.dst
        .offset = outStep.dst
        .last   = next.dst
        .count  = .number(f, test.b) / 3
        if .count < 6 or
           .count > Swag.U32.Max or
           .index == .offset or
           .defs!.homeOf(test.dst) != .end + 3 or
           not .starts(f, entry, .index, 0) or
           not .starts(f, entry, .offset, 0) or
           not .starts(f, entry, .last, 2)
        {
            return false
        }

        var loads, stores: u32
        var word = NoValue
        for at in .first until .end
        {
            let inst = ref f.code[at]
            if inst.op == .Store
            {
                if stores == 4 or inst.type != .I8 or inst.imm != 0
                {
                    return false
                }

                let packed = .field(f, inst, stores)
                if packed == NoValue or stores != 0 and packed != word
                {
                    return false
                }

                word   = packed
                stores += 1
                continue
            }

            switch inst.op
            {
            case .Load: loads += 1
            case .ExtendU, .Shl, .ShrU, .Or, .And, .Add: break
            default:    return false
            }

            if .defs!.homeOf(inst.dst) != at
            {
                return false
            }
        }

        // Every load belongs to the three source bytes or the four lookups.
        // The scalar tail redefines all the temporaries before the loop exits.
        if loads != 7 or stores != 4 or not .triplet(f, word)
        {
            return false
        }

        let source = .object(f, places, .source, .count * 3)
        let target = .object(f, places, .target, .count * 4)
        let table  = .object(f, places, .table, 64, true)
        return source != NoValue and
               target != NoValue and
               table != NoValue and
               source != target and
               source != table and
               target != table
    }
}

private impl SextetPacker
{
    mtd op(f: *IrFunction, kind: IrVector, type: IrType, a, b: u32)->u32
    {
        return f.compute(ref .code, packedInst(packedDetail(kind, type, false), a, b, .position))
    }

    mtd mask(f: *IrFunction, low: u64, step = 0_u64)->u32
    {
        let first = f.constant(ref .code, .V128, low, .position)
        let next  = f.constant(ref .code, .I64, low + step, .position)
        return f.compute(ref .code, packedInst(packedDetail(.Insert, .I64, false, 1), first, next, .position))
    }

    mtd address(f: *IrFunction, base, index: u32)->u32
    {
        return f.compute(ref .code, IrInst{op: .Add, type: .I64, dst: NoValue, a: base, b: index, position: .position})
    }

    mtd write(f: *IrFunction, entry, header: u32)
    {
        .position = f.terminatorOf(header).position
        .code.clear()

        // Each vector reads sixteen bytes and consumes twelve. Keep at least two
        // triplets for the scalar loop, so the four extra bytes belong to the input.
        let limit    = f.constant(ref .code, .I64, ((.count - 2) / 4) * 12, .position)
        let fromStep = f.constant(ref .code, .I64, 12, .position)
        let toStep   = f.constant(ref .code, .I64, 16, .position)
        let two      = f.constant(ref .code, .I64, 2, .position)

        // Put each pair of adjacent bytes in a little-endian word. The high
        // product shifts the even fields right, the low one the odd fields left.
        let order    = .mask(f, .lowFirst ? 0x0403_0504_0100_0201 : 0x0405_0304_0102_0001, 0x0606_0606_0606_0606)
        let evenMask = .mask(f, 0x0FC0_FC00_0FC0_FC00)
        let oddMask  = .mask(f, 0x003F_03F0_003F_03F0)
        let high     = .mask(f, 0x0400_0040_0400_0040)
        let low      = .mask(f, 0x0100_0010_0100_0010)
        let step     = .mask(f, 0xF0F0_F0F0_F0F0_F0F0)
        let bias     = .mask(f, 0x7070_7070_7070_7070)
        var tables: [4] u32
        for i in 4_u64
        {
            tables[i] = f.compute(ref .code, IrInst{op: .Load, type: .V128, dst: NoValue, a: .table, imm: i * 16, position: .position})
        }

        let setup = f.addBlock()
        let loop  = f.addBlock()
        f.terminatorOf(entry).a = setup
        .code.add({op: .Jump, dst: NoValue, a: loop, position: .position})
        let start = cast(u32, .code.count)
        let input = .address(f, .source, .index)
        let bytes = f.compute(ref .code, IrInst{op: .Load, type: .V128, dst: NoValue, a: input, position: .position})
        let words = .op(f, .Permute, .I8, bytes, order)
        let even  = .op(f, .MulHighU, .I16, .op(f, .And, .I16, words, evenMask), high)
        let odd   = .op(f, .Mul, .I16, .op(f, .And, .I16, words, oddMask), low)
        let key   = .op(f, .Or, .I16, even, odd)

        // A shuffle reads the low four bits or returns zero for a negative index.
        // For each quarter of the table set that sign bit on both sides of its range.
        var result = NoValue
        var offset = key
        for i in 4_u32
        {
            if i != 0
            {
                offset = .op(f, .Add, .I8, offset, step)
            }

            var pick = offset
            if i < 3
            {
                let bound = .op(f, .Add, .I8, offset, bias)
                pick = i == 0 ? bound : .op(f, .Or, .I8, pick, bound)
            }

            let part = .op(f, .Permute, .I8, tables[i], pick)
            result = i == 0 ? part : .op(f, .Or, .I8, result, part)
        }

        let output = .address(f, .target, .offset)
        .code.add({op: .Store, type: .V128, dst: NoValue, a: output, b: result, position: .position})
        .code.add({op: .Add, type: .I64, dst: .offset, a: .offset, b: toStep, position: .position})
        .code.add({op: .Add, type: .I64, dst: .index, a: .index, b: fromStep, position: .position})
        .code.add({op: .Add, type: .I64, dst: .last, a: .index, b: two, position: .position})
        let more = f.compute(ref .code, IrInst{op: .LtU, type: .I64, dst: NoValue, a: .index, b: limit, position: .position})
        .code.add({op: .Branch, dst: more, a: loop, b: header, position: .position})
        let first = cast(u32, f.code.count)
        f.blocks[setup] = IrBlock{first, start}
        f.blocks[loop]  = IrBlock{first + start, cast(u32, .code.count) - start}
        f.code.add(.code.toSlice())
    }
}
