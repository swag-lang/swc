#global internal

using Core

// Holds what a register of a function that looks for a value of a type is, when the type it receives is known.
private struct ViewerValue
{
    kind:   ViewerKind
    number: u64     // The offset, or whether the condition holds
}

private enum ViewerKind: u8
{
    Unknown
    Subject     // The first argument, and the bytes after it
    Data        // A place of the data of the module
    Number
}

impl BorrowAnalyzer
{
    // Returns what a call gives to a function that looks for a value of one type in a value whose type is known at run
    // time, or `NoPlace` when the path that it takes is not a plain one.
    //
    // Such a function looks in what the value refers to as many times as needed, and has no summary. The description
    // that it receives often decides the path: it is a constant, or the first word of the table of an interface.
    mtd viewedBy(target: u32)->PlaceSet
    {
        const MaxBlocks = 32
        let function = ref (unwrap .module).functions[target]
        var values: Array!{ViewerValue}
        values.resize(function.values.count)
        if function.paramCount < 2 or .given.count < 2 or function.code.isEmpty()
        {
            return NoPlace
        }

        values[0] = {.Subject, 0}
        let type = .descriptionAt(.given[1])
        if type == Swag.U64.Max
        {
            return .viewedByAny(function, ref values)
        }

        values[1] = {.Data, type}
        var block: u32
        for MaxBlocks
        {
            let range = function.blocks[block]
            for i in range.first until range.first + range.count - 1
            {
                let inst = ref function.code[i]
                if writesValue(inst)
                {
                    values[inst.dst] = inst.op == .Load ? .loadedBy(inst, values[inst.a]) : valueOf(inst, values.toSlice())
                }
                else if inst.op != .Nop
                {
                    return NoPlace
                }
            }

            let last = ref function.code[range.first + range.count - 1]
            let next = successorsOf(last)
            switch last.op
            {
            case .Jump:
                block = next.first

            case .Branch:
                let test = values[last.dst]
                if test.kind != .Number
                {
                    return NoPlace
                }

                block = test.number != 0 ? next.first : next.second

            case .Return:
                let result = values[last.a]
                return result.kind == .Subject
                       ? .table.moved(.given[0], result.number)
                       : result.kind == .Number and result.number == 0
                       ? NullPlace
                       : NoPlace

            default:
                return NoPlace
            }
        }

        return NoPlace
    }

    // Returns the parts of the value that the function can give when the type is not known. What the object of an
    // interface holds is not among them.
    private mtd viewedByAny(function: *const IrFunction, values: *Array!{ViewerValue})->PlaceSet
    {
        var result = NoPlace
        for ref inst in function.code
        {
            if inst.op == .Return and values[inst.a].kind == .Subject
            {
                result = .table.join(result, .table.moved(.given[0], values[inst.a].number))
            }
            else if writesValue(inst)
            {
                values[inst.dst] = valueOf(inst, values.toSlice())
            }
        }

        return result
    }

    // Returns a number that a load reads in the description of a type.
    private mtd const loadedBy(inst: *const IrInst, address: ViewerValue)->ViewerValue
    {
        let data   = ref (unwrap .module).data
        let size   = cast(u64, sizeOf(inst.type))
        let offset = address.number + #wrap inst.imm
        if address.kind != .Data or
           size > 4 or
           offset >= data.count or
           size > data.count - offset or
           (unwrap .summaries).isVariable(offset)
        {
            // An address takes eight bytes, and is not written in the data yet.
            return {}
        }

        var number: u64
        for i in size
        {
            number |= cast(u64, data[offset + i]) << cast(u32, i * 8)
        }

        return {.Number, number}
    }

    // Returns where the description of a type is in the data, or `Swag.U64.Max`.
    private mtd const descriptionAt(set: PlaceSet)->u64
    {
        let summaries = unwrap .summaries
        let places    = .table.placesOf(set)
        if places.count != 1 or places[0].stride != 0
        {
            return Swag.U64.Max
        }

        let region = ref .table.regions[places[0].region]
        if region.kind == .Global
        {
            return summaries.isVariable(places[0].offset) ? Swag.U64.Max : places[0].offset
        }

        let isConstant = region.kind == .Content and
                         region.parent == GlobalRegion and
                         region.stride == 0 and
                         places[0].offset == 0 and
                         not summaries.isVariable(region.offset)
        return isConstant ? summaries.targetAt(region.offset) : Swag.U64.Max
    }
}

private func valueOf(inst: *const IrInst, values: [..] const ViewerValue)->ViewerValue
{
    switch inst.op
    {
    case .Const:
        return {.Number, inst.imm}

    case .GlobalAddress:
        return {.Data, inst.imm}

    case .Copy:
        return values[inst.a]

    case .Add:
        let a = values[inst.a]
        let b = values[inst.b]
        return a.kind == .Subject and b.kind == .Number ? ViewerValue{.Subject, a.number + #wrap b.number} : ViewerValue{}

    case .And:
        let a = values[inst.a]
        let b = values[inst.b]
        return a.kind == .Number and b.kind == .Number ? ViewerValue{.Number, a.number & b.number} : ViewerValue{}

    case .Eq, .Ne:
        let a      = values[inst.a]
        let b      = values[inst.b]
        let isSame = a.kind == b.kind and a.number == b.number
        let isNull = a.kind == .Data and b.kind == .Number and b.number == 0
        return isNull or
               a.kind == b.kind and
               a.kind != .Unknown
               ? ViewerValue{.Number, isSame == (inst.op == .Eq) ? 1_u64 : 0}
               : ViewerValue{}

    default:
        return {}
    }
}
