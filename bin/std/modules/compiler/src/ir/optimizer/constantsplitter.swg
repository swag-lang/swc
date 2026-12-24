#global public

using Core

// Takes the long runs of zeros out of the constants that the program only copies, such as the first value of a
// structure with large arrays.
//
// Each copy of such a constant then clears the place of the zeros, and copies or writes the rest. The other
// constants stay as they are. Call it before [[Compiler.placeData]], which leaves out the bytes that no value of
// [[Compiler.IrModule.variables]] holds.
func splitConstants(module: *IrModule)
{
    if module.variables.isEmpty()
    {
        return
    }

    var splitter: ConstantSplitter
    splitter.run(module)
}

// Tells how a copy makes a part of a constant.
private enum PartKind: u8
{
    Clear     // The part is zeros, except where the next parts write
    Word      // Writes 8 bytes that hold no address
    Copy      // Copies the bytes from the data
}

private struct ConstantPart
{
    kind:   PartKind
    offset: u64     // In the constant
    size:   u64
}

private struct SplitConstant
{
    copies:    u32      // Number of copies in the code
    isRefused: bool     // Something else reads it, or it is too small
    parts:     Array!{ConstantPart}     // What replaces each copy, in order, or nothing
}

private const WordSize = 8_u64

// Returns about how many bytes of machine code one part takes in each copy.
private func codeSize(kind: PartKind, size: u64)->u64
{
    const MaxInline = 192_u64     // A longer range is moved by a loop or by one instruction

    switch kind
    {
    case .Word:  return 16
    case .Clear: return size > MaxInline ? 45 : 8 + size / 2
    case .Copy:  return size > MaxInline ? 45 : 8 + size
    }
}

private struct ConstantSplitter
{
    constants:  Array!{SplitConstant}     // For each value of the data
    links:      Array!{u64}               // Offsets of the addresses that the data holds, in increasing order
    owners:     Array!{u32}               // For each value of a function, the constant whose address it is, or `NoValue`
    writes:     Array!{u32}               // For each value of a function, the number of instructions that write it
    code:       Array!{IrInst}            // New code of a function
    splitCount: u64                       // Number of constants to split
}

private impl ConstantSplitter
{
    mtd run(module: *IrModule)
    {
        if not .findCandidates(module)
        {
            return
        }

        for ref function in module.functions where .findAddresses(module, function)
        {
            .countCopies(module, function)
        }

        for ref it, i in .constants where not it.isRefused and it.copies != 0
        {
            .split(module, module.variables[i], it)
            .splitCount += it.parts.isEmpty() ? 0 : 1
        }

        if .splitCount == 0
        {
            return
        }

        for ref function in module.functions where .findAddresses(module, function)
        {
            .rewrite(module, function)
        }

        .replaceVariables(module)
    }

    // Refuses the values that the program can reach through the data. Returns false when the values are not known well
    // enough to change any.
    mtd findCandidates(module: *const IrModule)->bool
    {
        const MinSize = 128_u64

        .constants.resize(module.variables.count)
        for ref it, i in module.variables
        {
            .constants[i].isRefused = not it.isConstant or it.size <= MinSize
        }

        var targets = readDistances(module)
        targets.add(module.distances.toSlice())
        for ref it in module.relocations
        {
            .links.add(it.offset)
            if not it.isFunction
            {
                targets.add(it.target)
            }
        }

        for place in [module.interpreted, module.sources] where place != 0
        {
            targets.add(place - 1)
        }

        for target in targets
        {
            let owner = findVariable(module, target)
            if owner == NoValue
            {
                return false
            }

            .constants[owner].isRefused = true
        }

        .links.sort()
        return true
    }

    // Finds the values of a function that are the address of a constant to split. Returns false when there is none.
    mtd findAddresses(module: *const IrModule, function: *const IrFunction)->bool
    {
        var hasAddress = false
        for ref inst in function.code where inst.op == .GlobalAddress
        {
            let owner = findVariable(module, inst.imm)
            hasAddress = hasAddress or (owner != NoValue and not .constants[owner].isRefused)
        }

        if not hasAddress
        {
            return false
        }

        reset(ref .owners, function.values.count, NoValue)
        reset(ref .writes, function.values.count, 0)
        for ref inst in function.code where writesValue(inst)
        {
            .writes[inst.dst] += 1
            if inst.op == .GlobalAddress
            {
                let owner = findVariable(module, inst.imm)
                if owner != NoValue and not .constants[owner].isRefused
                {
                    .owners[inst.dst] = owner
                    .constants[owner].isRefused = inst.imm != module.variables[owner].offset
                }
            }
        }

        return true
    }

    // Counts the copies of each constant, and refuses those that are used in another way.
    mtd countCopies(module: *const IrModule, function: *IrFunction)
    {
        for i in function.values.count where .owners[i] != NoValue and .writes[i] != 1
        {
            .constants[.owners[i]].isRefused = true
        }

        for ref inst in function.code
        {
            if inst.op == .MemCopy and .owners[inst.a] == NoValue
            {
                let owner = .owners[inst.b]
                if owner != NoValue
                {
                    let it = ref .constants[owner]
                    it.copies    += 1
                    it.isRefused = it.isRefused or inst.detail != 0 or inst.imm != module.variables[owner].size - 1
                }

                continue
            }

            visitReads(function, inst)
            {
                if .owners[deref operand] != NoValue
                {
                    .constants[.owners[deref operand]].isRefused = true
                }
            }
        }
    }

    // Chooses the parts of a constant that give the smallest program, or none when the whole constant does.
    mtd split(module: *const IrModule, variable: IrVariable, constant: *SplitConstant)
    {
        const Gaps: [..] const u64 = [128, 256, 512, 1024, 4096]

        var best = variable.size + constant.copies * codeSize(.Copy, variable.size)
        for gap in Gaps
        {
            var parts = .partsOf(module, variable, gap)
            var size  = 0_u64
            for part in parts
            {
                size += constant.copies * codeSize(part.kind, part.size) + (part.kind == .Copy ? part.size : 0)
            }

            if size < best
            {
                best = size
                constant.parts = #move parts
            }
        }
    }

    // Cuts a constant at its runs of at least `gap` zeros.
    mtd const partsOf(module: *const IrModule, variable: IrVariable, gap: u64)->Array!{ConstantPart}
    {
        const MaxIsland = 64_u64     // Longest part that is written over cleared bytes
        const MaxWords  = 4_u32      // More words are copied from the data

        let bytes = module.data.toSlice()[variable.offset until variable.offset + variable.size - 1]
        let size  = bytes.count
        var parts: #returntype

        // Bytes from one long run of zeros to the next.
        var clear = Swag.U64.Max     // Where the last `Clear` starts, when what follows can go on with it
        var at    = 0_u64
        while at < size
        {
            var end = .skipZeros(variable.offset, bytes, at)
            if end - at >= gap
            {
                if clear == Swag.U64.Max
                {
                    clear = parts.count
                    parts.add(ConstantPart{.Clear, at, 0})
                }

                let part = ref parts[clear]
                part.size = end - part.offset
                at        = end
                continue
            }

            // The zeros that are too short to stand alone belong to what is around them.
            let first = at
            while end < size
            {
                at = .skipWord(size, end)
                while at < size and not .isZeroWord(variable.offset, bytes, at)
                {
                    at = .skipWord(size, at)
                }

                end = .skipZeros(variable.offset, bytes, at)
                if end - at >= gap
                {
                    break
                }
            }

            at = end - at >= gap ? at : size
            if at - first > MaxIsland or (clear == Swag.U64.Max and at == size)
            {
                clear = Swag.U64.Max
                parts.add(ConstantPart{.Copy, first, at - first})
                continue
            }

            if clear == Swag.U64.Max
            {
                clear = parts.count
                parts.add(ConstantPart{.Clear, first, 0})
            }

            parts[clear].size = at - parts[clear].offset
            var words = 0_u32
            var place = first
            while place < at
            {
                words += .isZeroWord(variable.offset, bytes, place) ? 0 : .isPlainWord(variable.offset, size, place) ? 1 : MaxWords + 1
                place += WordSize
            }

            if words > MaxWords
            {
                parts.add(ConstantPart{.Copy, first, at - first})
                continue
            }

            place = first
            while place < at
            {
                if not .isZeroWord(variable.offset, bytes, place)
                {
                    parts.add(ConstantPart{.Word, place, WordSize})
                }

                place += WordSize
            }
        }

        return parts
    }

    mtd const skipWord(size, at: u64)->u64 => Math.min(at + WordSize, size)

    // Returns the end of the zeros that start at a word.
    mtd const skipZeros(offset: u64, bytes: [..] const u8, at: u64)->u64
    {
        // The whole blocks before the next address.
        let link  = .nextLink(offset + at)
        let limit = link < .links.count ? Math.min(bytes.count, Math.max(.links[link], offset + at) - offset) : bytes.count
        var end   = at
        while limit - end >= ZeroBlockSize and isZeroBlock(bytes.buffer + end)
        {
            end += ZeroBlockSize
        }

        while end < bytes.count and .isZeroWord(offset, bytes, end)
        {
            end = .skipWord(bytes.count, end)
        }

        return end
    }

    // Tells whether the word at `at`, which can be shorter at the end of the constant, is zeros without an address.
    mtd const isZeroWord(offset: u64, bytes: [..] const u8, at: u64)->bool
    {
        for i in at until Math.min(at + WordSize, bytes.count)
        {
            if bytes[i]
            {
                return false
            }
        }

        return not .hasLink(offset + at)
    }

    // Tells whether a constant can hold the word at `at`.
    mtd const isPlainWord(offset, size, at: u64)->bool => at + WordSize <= size and not .hasLink(offset + at)

    // Tells whether an address of the data takes some of the 8 bytes at `place`.
    mtd const hasLink(place: u64)->bool
    {
        let link = .nextLink(place)
        return link < .links.count and .links[link] < place + WordSize
    }

    // Returns the place in `links` of the first address that ends after `place`.
    mtd const nextLink(place: u64)->u64
    {
        var first = 0_u64
        var end   = .links.count
        while first < end
        {
            let middle = (first + end) / 2
            if .links[middle] + WordSize <= place
            {
                first = middle + 1
            }
            else
            {
                end = middle
            }
        }

        return first
    }

    // Replaces the copies of the constants that have parts.
    mtd rewrite(module: *const IrModule, function: *IrFunction)
    {
        .code.clear()
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst  = function.code[at]
                let isUse = inst.op == .MemCopy or inst.op == .GlobalAddress
                let owner = isUse ? .owners[inst.op == .MemCopy ? inst.b : inst.dst] : NoValue
                if owner == NoValue or .constants[owner].parts.isEmpty()
                {
                    .code.add(inst)
                }
                else if inst.op == .MemCopy
                {
                    .writeParts(module, function, inst, owner)
                }
            }

            block.first = first
            block.count = cast(u32, .code.count) - first
        }

        swap(ref function.code, ref .code)
    }

    mtd writeParts(module: *const IrModule, function: *IrFunction, copy: IrInst, owner: u32)
    {
        let start = module.variables[owner].offset

        #[Swag.Macro]
        func write(op: IrOp, a = NoValue, b = NoValue, imm = 0_u64)->IrValue
        {
            let result = function.addValue(.I64)
            .code.add(IrInst{op: op, type: .I64, dst: result, a: a, b: b, position: copy.position, imm: imm})
            return result
        }

        for part in .constants[owner].parts
        {
            if part.kind == .Word
            {
                var bits = 0_u64
                for i in WordSize
                {
                    bits |= cast(u64, module.data[start + part.offset + i]) << cast(u32, i * 8)
                }

                let value = write(.Const, imm: bits)
                .code.add(IrInst{op: .Store, type: .I64, dst: NoValue, a: copy.a, b: value, position: copy.position, imm: part.offset})
                continue
            }

            let target = part.offset == 0 ? copy.a : write(.Add, a: copy.a, b: write(.Const, imm: part.offset))
            if part.kind == .Clear
            {
                .code.add(IrInst{op: .MemZero, dst: NoValue, a: target, b: NoValue, position: copy.position, imm: part.size})
                continue
            }

            let source = write(.GlobalAddress, imm: start + part.offset)
            .code.add(IrInst{op: .MemCopy, dst: NoValue, a: target, b: source, position: copy.position, imm: part.size})
        }
    }

    // Keeps only the parts that are copied in the values of the data.
    mtd replaceVariables(module: *IrModule)
    {
        const Align = 16_u32

        var variables: Array!{IrVariable}
        variables.reserve(module.variables.count)
        for ref it, i in module.variables
        {
            if .constants[i].parts.isEmpty()
            {
                variables.add(it)
                continue
            }

            // The byte after a value belongs to it.
            for part in .constants[i].parts where part.kind == .Copy
            {
                variables.add({it.offset + part.offset, part.size + 1, part.offset ? Math.min(it.align, Align) : it.align, true})
            }
        }

        module.variables = #move variables
    }
}
