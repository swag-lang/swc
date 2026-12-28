#global public

using Core

// Takes the long runs of zeros out of the constants that the program only copies, such as the first value of a
// structure with large arrays.
//
// Each copy of such a constant then clears the place of the zeros, and copies or writes the rest. The other
// constants stay as they are. Call it before [[Compiler.placeData]], which leaves out the bytes that no value of
// [[Compiler.IrModule.variables]] holds.
//
// At most `workers` threads take part, or one per processor when it is zero.
func splitConstants(module: *IrModule, workers = 0_u32)
{
    var names: ModuleNames
    names.read(module, workers)
    names.readLinks(module)
    splitConstants(module, ref names)
}

// Does it for a module whose names and links are known, and leaves them up to date.
internal func splitConstants(module: *IrModule, names: *ModuleNames)
{
    if module.variables.isEmpty()
    {
        return
    }

    var splitter: ConstantSplitter
    splitter.run(module, names)
}

// Tells how a copy makes a part of a constant.
private enum PartKind: u8
{
    Clear     // The part is zeros, except where the next parts write
    Word      // Writes 8 bytes that hold no address
    Copy      // Copies the bytes from the data
    Runs      // Writes `size` runs of words, listed in the data at `offset`
}

private struct ConstantPart
{
    kind:   PartKind
    offset: u64     // In the constant
    size:   u64
}

// Words of a constant that are equal and evenly spaced, as the same field of an array of structures.
private struct WordRun
{
    value:  u64
    offset: u32     // Place of the first one in the constant
    count:  u32
    stride: u32     // Bytes from one to the next
}

// Size of a run in the data: its fields in order, without padding.
private const RunSize = 20_u64

private struct SplitConstant
{
    copies:    u32                      // Number of copies in the code
    isRefused: bool                     // Something else reads it, or it is too small
    parts:     Array!{ConstantPart}     // What replaces each copy, in order, or nothing
    runs:      Array!{WordRun}          // Those of a part `Runs`
}

// Finds how some functions use the constants that can be split.
private struct CopyFinder
{
    constants: *const Array!{SplitConstant}
    owners:    Array!{u32}     // As in [[ConstantSplitter.owners]]
    writes:    Array!{u32}     // For each value of a function, the number of instructions that write it
    found:     FoundCopies
}

private struct FoundCopies
{
    copied:  Array!{u32}     // The constant of each copy
    refused: Array!{u32}     // Constants that are used in another way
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
    case .Runs:  return 40
    }
}

private struct ConstantSplitter
{
    constants:  Array!{SplitConstant}     // For each value of the data
    links:      Array!{u64}               // Offsets of the addresses that the data holds, in increasing order
    owners:     Array!{u32}               // For each value of a function, the constant whose address it is, or `NoValue`
    rewritten:  Array!{u32}               // Functions that named one of these constants
    code:       Array!{IrInst}            // New code of a function
    splitCount: u64                       // Number of constants to split
    writer:     u32                       // Function that writes the runs, or `NoValue`
}

private impl CopyFinder
{
    mtd run(module: *const IrModule, function: *IrFunction, names: [..] const ModuleName)
    {
        var hasAddress = false
        for ref it in names
        {
            hasAddress = hasAddress or .canSplit(it)
        }

        if not hasAddress
        {
            return
        }

        reset(ref .owners, function.values.count, NoValue)
        reset(ref .writes, function.values.count, 0)
        for ref inst in function.code where writesValue(inst)
        {
            .writes[inst.dst] += 1
        }

        for ref it in names where .canSplit(it)
        {
            .owners[it.inst.dst] = it.index
            if it.inst.imm != module.variables[it.index].offset or .writes[it.inst.dst] != 1
            {
                .found.refused.add(it.index)
            }
        }

        for ref inst in function.code
        {
            if inst.op == .MemCopy and .owners[inst.a] == NoValue
            {
                let owner = .owners[inst.b]
                if owner != NoValue
                {
                    .found.copied.add(owner)
                    if inst.detail != 0 or inst.imm != module.variables[owner].size - 1
                    {
                        .found.refused.add(owner)
                    }
                }

                continue
            }

            visitReads(function, inst)
            {
                if .owners[deref operand] != NoValue
                {
                    .found.refused.add(.owners[deref operand])
                }
            }
        }
    }

    mtd const canSplit(name: *const ModuleName)->bool
    {
        return name.op == .GlobalAddress and
               name.index != NoValue and
               not (deref .constants)[name.index].isRefused
    }
}

private impl ConstantSplitter
{
    mtd run(module: *IrModule, names: *ModuleNames)
    {
        if not .findCandidates(module, names)
        {
            return
        }

        .countCopies(module, names)
        var copied: Array!{u32}
        for ref it, i in .constants where not it.isRefused and it.copies != 0
        {
            copied.add(cast(u32, i))
        }

        Driver.forEachIndex(copied.count, names.workers, func|me, module, ref copied|(i: u64)
        {
            me.split(module, module.variables[copied[i]], ref me.constants[copied[i]])
        })

        for i in copied
        {
            .splitCount += .constants[i].parts.isEmpty() ? 0 : 1
        }

        if .splitCount == 0
        {
            return
        }

        .placeRuns(module)
        for i in cast(u32, names.lists.count) where .namesSplit(names.lists[i].names)
        {
            .rewrite(module, ref module.functions[i], names.lists[i].names)
            .rewritten.add(i)
        }

        .replaceVariables(module, names)
    }

    // Refuses the values that the program can reach through the data. Returns false when the values are not known well
    // enough to change any.
    mtd findCandidates(module: *const IrModule, names: *const ModuleNames)->bool
    {
        const MinSize = 128_u64

        .constants.resize(module.variables.count)
        for ref it, i in module.variables
        {
            .constants[i].isRefused = not it.isConstant or it.size <= MinSize
        }

        let links    = ref names.links
        let count    = module.relocations.count
        var isSorted = true
        .links.reserve(count)
        for ref it, i in module.relocations
        {
            isSorted = isSorted and (i == 0 or .links[i - 1] <= it.offset)
            .links.add(it.offset)
            if not it.isFunction and not .refuse(links.targets[i])
            {
                return false
            }
        }

        for i in count until links.places.count
        {
            if not .refuse(links.places[i]) or not .refuse(links.targets[i])
            {
                return false
            }
        }

        for place in [module.interpreted, module.sources] where place != 0
        {
            if not .refuse(findVariable(module, place - 1))
            {
                return false
            }
        }

        if not isSorted
        {
            .links.sort()
        }

        return true
    }

    mtd refuse(constant: u32)->bool
    {
        if constant == NoValue
        {
            return false
        }

        .constants[constant].isRefused = true
        return true
    }

    // Counts the copies of each constant, and refuses those that are used in another way.
    mtd countCopies(module: *IrModule, names: *const ModuleNames)
    {
        var found: Array!{FoundCopies}
        found.resize((module.functions.count + GroupSize - 1) / GroupSize)
        forEachGroup(module.functions.count, names.workers, func|me, module, names, ref found|(start, end: u64)
        {
            var finder = CopyFinder{constants: ref me.constants}
            for i in start until end
            {
                finder.run(module, ref module.functions[i], names.lists[i].names)
            }

            found[start / GroupSize] = #move finder.found
        })

        for ref list in found
        {
            for constant in list.copied
            {
                .constants[constant].copies += 1
            }

            for constant in list.refused
            {
                .constants[constant].isRefused = true
            }
        }
    }

    // Tells whether a function names a constant that now has parts.
    mtd const namesSplit(names: [..] const ModuleName)->bool
    {
        for ref it in names where it.op == .GlobalAddress and it.index != NoValue and not .constants[it.index].parts.isEmpty()
        {
            return true
        }

        return false
    }

    // Chooses the parts of a constant that give the smallest program, or none when the whole constant does.
    mtd split(module: *const IrModule, variable: IrVariable, constant: *SplitConstant)
    {
        const Gaps: [..] const u64 = [128, 256, 512, 1024, 4096]

        var best = variable.size + constant.copies * codeSize(.Copy, variable.size)
        for gap in Gaps
        {
            var parts = .partsOf(module, variable, gap)
            var runs  = .joinWords(module, variable, constant.copies, ref parts)
            var size  = runs.count * RunSize
            for part in parts
            {
                size += constant.copies * codeSize(part.kind, part.size) + (part.kind == .Copy ? part.size : 0)
            }

            if size < best
            {
                best = size
                constant.parts = #move parts
                constant.runs  = #move runs
            }
        }
    }

    // Replaces the words of `parts` by one part that writes runs of them, and returns the runs, when that takes less room.
    mtd joinWords(module: *const IrModule, variable: IrVariable, copies: u32, parts: *Array!{ConstantPart})->Array!{WordRun}
    {
        const MinWords    = 6_u32
        const MaxDistance = 64_u64     // Words looked at to find the second one of a run

        var words:  Array!{WordRun}
        var result: #returntype
        for part in deref parts where part.kind == .Word
        {
            words.add({value: wordAt(module, variable.offset + part.offset), offset: cast(u32, part.offset)})
        }

        if words.count < MinWords or variable.size > Swag.U32.Max
        {
            return result
        }

        // The words come by increasing offset, and `count` tells the ones that a run has.
        for i in words.count where words[i].count == 0
        {
            var run = words[i]
            run.count = 1
            for k in i + 1 until Math.min(i + 1 + MaxDistance, words.count)
            {
                if words[k].count or words[k].value != run.value
                {
                    continue
                }

                let stride = words[k].offset - run.offset
                let count  = countRun(words.toSlice(), k, stride) + 1
                if count > run.count
                {
                    run.count  = count
                    run.stride = stride
                }
            }

            var next = i
            for n in run.count
            {
                next = n ? findWord(words.toSlice(), next + 1, run.offset + n * run.stride) : i
                words[next].count = 1
            }

            result.add(run)
        }

        if result.count * RunSize + copies * codeSize(.Runs, 0) >= copies * words.count * codeSize(.Word, 0)
        {
            result.clear()
            return result
        }

        var kept = 0_u64
        for part in deref parts where part.kind != .Word
        {
            (deref parts)[kept] = part
            kept += 1
        }

        parts.resize(kept)
        parts.add({.Runs, 0, result.count})
        return result
    }

    // Returns how many free words, from the one at `index`, have its value and follow each other by `stride` bytes.
    func countRun(words: [..] const WordRun, index: u64, stride: u32)->u32
    {
        var count = 0_u32
        var at    = index
        while at < words.count and not words[at].count and words[at].value == words[index].value
        {
            count += 1
            at    = findWord(words, at + 1, words[at].offset + stride)
        }

        return count
    }

    // Returns the index of the word at `offset` among those from `first` on, or their number when there is none.
    func findWord(words: [..] const WordRun, first: u64, offset: u32)->u64
    {
        var low  = first
        var high = words.count
        while low < high
        {
            let middle = (low + high) / 2
            if words[middle].offset < offset
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low < words.count and words[low].offset == offset ? low : words.count
    }

    // Writes the runs in the data, after the values, and adds the function that reads them.
    mtd placeRuns(module: *IrModule)
    {
        .writer = NoValue
        for ref it in .constants where not it.runs.isEmpty()
        {
            if .writer == NoValue
            {
                .writer = addRunWriter(module)
            }

            let offset = Memory.align(module.data.count, 4)
            module.data.resize(offset + it.runs.count * RunSize + 1)
            it.parts.backPtr().offset = offset
            var place = module.data.storage() + offset
            for run in it.runs
            {
                Math.writeLittleEndian(place, run.value)
                Math.writeLittleEndian(place + 8, run.offset)
                Math.writeLittleEndian(place + 12, run.count)
                Math.writeLittleEndian(place + 16, run.stride)
                place += RunSize
            }
        }
    }

    // Adds the function that writes the runs from its second parameter to its third one in the constant at the first one.
    func addRunWriter(module: *IrModule)->u32
    {
        var function: IrFunction
        function.name       = "writeRuns"
        function.paramCount = 3
        function.isKept     = true
        function.isLocal    = true
        for _ in 3
        {
            discard function.addValue(.I64)
        }

        const Target = 0_u32
        const Run    = 1_u32
        const End    = 2_u32
        let enter = function.addBlock()
        let outer = function.addBlock()
        let inner = function.addBlock()
        let next  = function.addBlock()
        let done  = function.addBlock()

        #[Swag.Macro]
        func write(block: u32, op: IrOp, type: IrType, a = NoValue, b = NoValue, imm = 0_u64)->IrValue
        {
            let result = function.addValue(op == .LtU or op == .Ne ? .I8 : type)
            function.emit(block, {op: op, type: type, dst: result, a: a, b: b, position: NoValue, imm: imm})
            return result
        }

        #[Swag.Macro]
        func effect(block: u32, op: IrOp, type: IrType, dst = NoValue, a = NoValue, b = NoValue)
        {
            function.emit(block, {op: op, type: type, dst: dst, a: a, b: b, position: NoValue})
        }

        function.beginBlock(enter)
        effect(enter, .Jump, .Void, a: outer)

        // Read a run.
        function.beginBlock(outer)
        let value  = write(outer, .Load, .I64, Run, imm: 0)
        let offset = write(outer, .ExtendU, .I64, write(outer, .Load, .I32, Run, imm: 8))
        let count  = write(outer, .Load, .I32, Run, imm: 12)
        let stride = write(outer, .ExtendU, .I64, write(outer, .Load, .I32, Run, imm: 16))
        let place  = write(outer, .Add, .I64, Target, offset)
        effect(outer, .Jump, .Void, a: inner)

        // Write its words.
        function.beginBlock(inner)
        effect(inner, .Store, .I64, a: place, b: value)
        effect(inner, .Add, .I64, dst: place, a: place, b: stride)
        effect(inner, .Sub, .I32, dst: count, a: count, b: write(inner, .Const, .I32, imm: 1))
        effect(inner, .Branch, .Void, a: inner, b: next, dst: write(inner, .Ne, .I32, count, write(inner, .Const, .I32)))
        function.beginBlock(next)
        effect(next, .Add, .I64, dst: Run, a: Run, b: write(next, .Const, .I64, imm: RunSize))
        effect(next, .Branch, .Void, a: outer, b: done, dst: write(next, .LtU, .I64, Run, End))
        function.beginBlock(done)
        effect(done, .Return, .Void)
        module.functions.add(#move function)
        return cast(u32, module.functions.count - 1)
    }

    // Returns the 8 bytes of the data at `offset`.
    func wordAt(module: *const IrModule, offset: u64)->u64
    {
        return Math.readLittleEndian!{u64}(module.data.toSlice()[offset until offset + WordSize], 0)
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
    mtd rewrite(module: *const IrModule, function: *IrFunction, names: [..] const ModuleName)
    {
        reset(ref .owners, function.values.count, NoValue)
        for ref it in names where it.op == .GlobalAddress and it.index != NoValue
        {
            .owners[it.inst.dst] = it.index
        }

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
                let value = write(.Const, imm: wordAt(module, start + part.offset))
                .code.add({op: .Store, type: .I64, dst: NoValue, a: copy.a, b: value, position: copy.position, imm: part.offset})
                continue
            }

            if part.kind == .Runs
            {
                let first = write(.GlobalAddress, imm: part.offset)
                let last  = write(.GlobalAddress, imm: part.offset + part.size * RunSize)
                let args  = cast(u32, function.arguments.count)
                for argument in [copy.a, first, last]
                {
                    function.arguments.add(argument)
                }

                .code.add({op: .Call, dst: NoValue, a: .writer, b: args, position: copy.position, imm: 3})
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
    mtd replaceVariables(module: *IrModule, names: *ModuleNames)
    {
        const Align = 16_u32

        var variables: Array!{IrVariable}
        var places:    Array!{u32}     // New index of each value, or `NoValue` for one in parts
        variables.reserve(module.variables.count)
        places.reserve(module.variables.count)
        for ref it, i in module.variables
        {
            if .constants[i].parts.isEmpty()
            {
                places.add(cast(u32, variables.count))
                variables.add(it)
                continue
            }

            places.add(NoValue)

            // The byte after a value belongs to it.
            for part in .constants[i].parts where part.kind == .Copy
            {
                variables.add({it.offset + part.offset, part.size + 1, part.offset ? Math.min(it.align, Align) : it.align, true})
            }
        }

        // The runs come after all the values, in the same order.
        for ref it in .constants where not it.runs.isEmpty()
        {
            variables.add({it.parts.back().offset, it.runs.count * RunSize + 1, 4, true})
        }

        module.variables = #move variables

        // The instructions that these functions had are gone: nothing moves them.
        for i in .rewritten
        {
            names.forget(i)
        }

        names.move(values: places.toSlice())
        names.links.moveValues(module, places.toSlice())
        for i in .rewritten
        {
            names.readAgain(module, i)
        }

        names.readMore(module)
    }
}
