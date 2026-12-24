#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Instructions a branch can have and still be replaced by a selection between its results.
private const MaxSpeculated = 6_u32

// The memories whose writes are told apart. A write hides what was read before from its own group.
enum MemoryGroup: u8
{
    Function
    Private
    Output
    Shared
    Buffer
    ReadOnly     // Never written while the shader runs.
    Unknown      // Read again each time.
}

const MemoryGroupCount = 5_u32     // Those that writes change.

// How the shader accesses a global variable.
struct GlobalTraits
{
    group: MemoryGroup
}

// A block of [[Optimizer.output]].
struct WrittenBlock
{
    label:      Ref
    source:     u32     // The block of the input it starts with.
    first:      u32     // Place of its label.
    merge:      u32     // Place of its merge instruction, or of the terminator without one.
    terminator: u32
    end:        u32
    work:       u32      // Instructions that compute something.
    fixed:      bool     // It holds an instruction that must run where it is.
    epochs:     [MemoryGroupCount] u32

    last: u32     // The block of the input it ends with.

    // Used by the last step.
    predCount: u32
    pred:      u32      // The only predecessor, when there is one.
    enclosing: u32      // The block that heads the innermost construct around this one, or [[NoBlock]].
    head:      u32      // The block that this one is a part of, itself by default.
    named:     bool     // A merge instruction names it.
    dropped:   bool     // Its merge instruction is not needed.
    carries:   bool     // One of the blocks joined to it has a merge instruction.
    next:      u32      // The block that continues this one, or zero.
}

// What to forget at the end of the blocks a block dominates.
struct RewriteScope
{
    block:      u32
    valueCount: u32
    undoCount:  u32
}

// The former value of a leaf.
struct UndoEntry
{
    leaf:  u32
    value: Ref
}

// A value computed or read before.
struct ValueEntry
{
    hash:    u32
    next:    u32     // Next entry of the slot plus one, or zero.
    place:   u32     // Place of the instruction in `output`, or zero for a memory read.
    pointer: Ref     // Of a memory read.
    value:   Ref
    epoch:   u32     // The state of the memory or the block the value depends on, or zero.
}

impl Optimizer
{
    // Writes the blocks a path can reach to `output`, simplified.
    mtd rewrite()
    {
        .output.clear()
        .output.reserve(.input.count + .input.count / 2 + 64)
        .written.clear()
        .phiPlaces.clear()
        .scopes.clear()
        .undo.clear()
        .nextEpoch = 2
        .resetValues()

        for variable in .variables where variable.initializer != NoRef and not variable.inMemory
        {
            .storeLeaves(variable.firstLeaf, variable.type, variable.initializer)
        }

        for index in cast(u32, .blocks.count) where .blocks[index].reached
        {
            if index == 0 or .isLive(ref .blocks[index])
            {
                .rewriteBlock(index)
            }
        }
    }

    // Returns whether a path the walk found possible enters a block.
    private mtd const isLive(block: *const Block)->bool
    {
        for place in block.firstPred until block.firstPred + block.predCount where .predLive[place]
        {
            return true
        }

        return false
    }

    private mtd rewriteBlock(index: u32)
    {
        let block = ref .blocks[index]
        .current = index
        .openScope(index)
        if not .joinSelection(block)
        {
            .openBlock(block)
            .writePhis(block)
        }

        let words = .input.storage()
        for var at = block.first; at < block.merge; at += words[at] >> 16
        {
            .rewriteInstruction(words + at)
        }

        block.writtenBlock = cast(u32, .written.count) - 1
        .rewriteTerminator(block)
        .leaveBlock(block)
    }

    // Scopes.

    // Forgets what the blocks that do not dominate `index` learned.
    private mtd openScope(index: u32)
    {
        while .scopes.count and .scopes.back().block != .blocks[index].dominator
        {
            let left = .scopes.popBack()
            while .undo.count > left.undoCount
            {
                let entry = .undo.popBack()
                .leaves[entry.leaf].value = entry.value
            }

            while .values.count > left.valueCount
            {
                let entry = .values.popBack()
                .valueHeads[entry.hash >> .valueShift] = entry.next
            }
        }

        .scopes.add({block: index, valueCount: cast(u32, .values.count), undoCount: cast(u32, .undo.count)})
    }

    #[Swag.Inline]
    private mtd setLeaf(leaf: u32, value: Ref)
    {
        .undo.add({leaf: leaf, value: .leaves[leaf].value})
        .leaves[leaf].value = value
    }

    // Blocks.

    private mtd openBlock(block: *const Block)
    {
        let first = .append([(2_u32 << 16) | cast(u32, SpvOp.Label), block.label])
        .written.add({label: block.label, source: .current, first: first})

        // What the only predecessor knows of the memory still holds.
        let written = .written.backPtr()
        if block.predCount == 1
        {
            written.epochs = .written[.blocks[.preds[block.firstPred]].writtenBlock].epochs
        }
        else
        {
            for ref epoch in written.epochs
            {
                deref epoch = .newEpoch()
            }
        }

        .epochs = written.epochs
        .newSideEffect()
    }

    #[Swag.Inline]
    private mtd newEpoch()->u32
    {
        .nextEpoch += 1
        return .nextEpoch
    }

    // Marks a place that the instructions bound to their block cannot cross.
    #[Swag.Inline]
    private mtd newSideEffect() { .blockEpoch = .newEpoch(); }

    // Forgets what is known of the memory of `group`, or of all of them for `Unknown`.
    private mtd invalidate(group: MemoryGroup)
    {
        .newSideEffect()
        if group < .ReadOnly
        {
            .epochs[cast(u32, group)] = .newEpoch()
            return
        }

        if group == .Unknown
        {
            for ref epoch in .epochs
            {
                deref epoch = .newEpoch()
            }
        }
    }

    // Writes the phis of a block: those of the shader, then those of the variables.
    private mtd writePhis(block: *Block)
    {
        let words = .input.storage()
        while words[block.first] & 0xFFFF == cast(u32, SpvOp.Phi)
        {
            let phi   = words + block.first
            let count = phi[0] >> 16
            block.first += count

            let work = .workWords(count)
            work[1] = phi[1]
            work[2] = phi[2]
            var size = 3_u32
            for var at = 3_u32; at < count; at += 2
            {
                // An edge back to a loop comes from a block that is not written yet.
                let parent = .places[.replace[phi[at + 1]]]
                if .isEdgeLive(block, parent)
                {
                    work[size]     = parent >= .current ? phi[at] : .mapped(phi[at])
                    work[size + 1] = parent
                    size           += 2
                }
            }

            discard .writePhi(work, size)
        }

        var link = block.firstPhi
        while link
        {
            let phi  = ref .phis[link]
            let work = .workWords(3 + block.predCount * 2)
            work[1] = .leaves[phi.leaf].type
            work[2] = .newId()
            var size = 3_u32
            for slot in block.predCount
            {
                let parent = .preds[block.firstPred + slot]
                if parent >= .current or .predLive[block.firstPred + slot]
                {
                    work[size]     = parent >= .current ? NoRef : .phiArguments[phi.firstArgument + slot]
                    work[size + 1] = parent
                    size           += 2
                }
            }

            let id    = work[2]
            let place = .writePhi(work, size)
            .phis[link].written = place
            .setLeaf(phi.leaf, .replace[id])
            link = phi.next
        }
    }

    // Returns whether `from` leads to `block`. A block that is not written yet may.
    private mtd const isEdgeLive(block: *const Block, from: u32)->bool
    {
        for place in block.firstPred until block.firstPred + block.predCount where .preds[place] == from
        {
            return from >= .current or .predLive[place]
        }

        return false
    }

    // Writes a phi whose parents are blocks of the input. Returns its place, or zero when one value
    // stands for it.
    private mtd writePhi(work: [*] u32, size: u32)->u32
    {
        work[0] = (size << 16) | cast(u32, SpvOp.Phi)

        // The last parent is the end of the loop.
        let isLoop = work[size - 1] >= .current
        var same   = not isLoop
        for var at = 5_u32; at < size; at += 2
        {
            same = same and work[at] == work[3]
        }

        if same
        {
            .replace[work[2]] = work[3]
            return 0
        }

        for var at = 4_u32; at < size; at += 2
        {
            let parent = ref .blocks[work[at]]
            work[at] = parent.writtenBlock == NoBlock ? parent.label : .written[parent.writtenBlock].label
        }

        if not isLoop and .reuseValue(work, 0)
        {
            return 0
        }

        let place = .append(work, size)
        .places[work[2]] = place
        .phiPlaces.add(place)
        if not isLoop
        {
            .addValue(work, place, 0)
        }

        return place
    }

    // Replaces a selection by its results when both sides are short and only compute: the block
    // where they meet continues the block that selects. Returns whether it did.
    private mtd joinSelection(block: *Block)->bool
    {
        if .current == 0 or block.predCount != 2 or block.continueBlock != NoBlock
        {
            return false
        }

        let header = ref .blocks[block.dominator]
        if header.mergeBlock != .current or
           header.continueBlock != NoBlock or
           not .predLive[block.firstPred] or
           not .predLive[block.firstPred + 1]
        {
            return false
        }

        let words      = .output.storage()
        let headIndex  = header.writtenBlock
        let head       = ref .written[headIndex]
        let terminator = words + head.terminator
        if terminator[0] & 0xFFFF != cast(u32, SpvOp.BranchConditional) or .written.count > headIndex + 3
        {
            return false
        }

        // Every other block written since is a side.
        var work = 0_u32
        for side in headIndex + 1 until cast(u32, .written.count)
        {
            let written = ref .written[side]
            if written.fixed or
               written.merge != written.terminator or
               words[written.terminator] & 0xFFFF != cast(u32, SpvOp.Branch) or
               words[written.terminator + 1] != block.label
            {
                return false
            }

            work += written.work
        }

        // The predecessor that the condition leads to when it is true.
        let first      = ref .blocks[.preds[block.firstPred]]
        let firstLabel = first.writtenBlock == headIndex ? block.label : .written[first.writtenBlock].label
        let trueSlot   = terminator[2] == firstLabel ? 0_u32 : 1_u32
        let condition  = terminator[1]
        if not .canSelect(block, work)
        {
            return false
        }

        // Move the instructions of the sides after those of the header.
        var end = head.merge
        for side in headIndex + 1 until cast(u32, .written.count)
        {
            let written = ref .written[side]
            var at      = written.first + 2
            while at < written.terminator
            {
                let count = words[at] >> 16
                .places[words[at + resultWord(words[at] & 0xFFFF)]] = end
                Memory.copyOverlapping(words + end, words + at, count * #sizeof(u32))
                if traitsOf(words + end) & .Pure
                {
                    // The scope of the side is closed.
                    .addValue(words + end, end, 0)
                }

                end += count
                at  += count
            }
        }

        head.work += work
        .output.resize(end)
        .written.resize(headIndex + 1)
        .epochs = .written[headIndex].epochs
        .newSideEffect()
        .writeSelections(block, condition, trueSlot)
        return true
    }

    // Returns whether selections can replace the phis of a block after `work` speculated instructions.
    private mtd const canSelect(block: *const Block, work: u32)->bool
    {
        var needed = false
        let words  = .input.storage()
        for var at = block.first; words[at] & 0xFFFF == cast(u32, SpvOp.Phi); at += words[at] >> 16
        {
            if .types.get(words[at + 1]).kind > .Vector
            {
                return false
            }

            needed = true
        }

        var link = block.firstPhi
        while link
        {
            let phi = ref .phis[link]
            if .phiArguments[phi.firstArgument] != .phiArguments[phi.firstArgument + 1]
            {
                if .types.get(.leaves[phi.leaf].type).kind > .Vector
                {
                    return false
                }

                needed = true
            }

            link = phi.next
        }

        // What nothing selects is not used at all.
        return not needed or work <= MaxSpeculated
    }

    private mtd writeSelections(block: *Block, condition: Ref, trueSlot: u32)
    {
        let words = .input.storage()
        while words[block.first] & 0xFFFF == cast(u32, SpvOp.Phi)
        {
            let phi = words + block.first
            block.first += phi[0] >> 16

            let isFirst = .places[.replace[phi[4]]] == .preds[block.firstPred]
            let first   = .mapped(isFirst ? phi[3] : phi[5])
            let second  = .mapped(isFirst ? phi[5] : phi[3])
            let value   = .select(phi[1], condition, trueSlot ? second : first, trueSlot ? first : second)
            .setReplacement(phi[2], value)
        }

        var link = block.firstPhi
        while link
        {
            let phi       = ref .phis[link]
            let arguments = .phiArguments.storage() + phi.firstArgument
            let leaf      = phi.leaf
            let next      = phi.next
            let value     = .select(.leaves[leaf].type,
                                    condition,
                                    arguments[trueSlot],
                                    arguments[1 - trueSlot])
            .setLeaf(leaf, value)
            link = next
        }
    }

    private mtd select(type: TypeId, condition, whenTrue, whenFalse: Ref)->Ref
    {
        if whenTrue == whenFalse
        {
            return whenTrue
        }

        return .emit(.Select, type, [condition, whenTrue, whenFalse])
    }

    // Terminators.

    private mtd rewriteTerminator(block: *Block)
    {
        let words      = .input.storage()
        let terminator = words + block.terminator
        let count      = terminator[0] >> 16
        let written    = .written.backPtr()
        written.epochs = .epochs
        written.last   = .current
        written.merge  = cast(u32, .output.count)

        switch cast(SpvOp, terminator[0] & 0xFFFF)
        {
        case .Branch:
            .writeMerge(block)
            .followEdge(block, terminator[1])
            .writeTerminator(.Branch, [terminator[1]])

        case .BranchConditional:
            var condition = .mapped(terminator[1])
            var whenTrue  = terminator[2]
            var whenFalse = terminator[3]
            if .definingOp(condition) == .LogicalNot
            {
                condition = .definition(condition)[3]
                whenTrue  = terminator[3]
                whenFalse = terminator[2]
            }

            let known = .constantIndex(condition)

            // The end of a loop stays, even when it never loops: `continue` statements can meet there.
            let loops = .places[terminator[2]] <= .current or .places[terminator[3]] <= .current
            if (known == Swag.U32.Max or loops) and terminator[2] != terminator[3]
            {
                .writeMerge(block)
                .followEdge(block, terminator[2])
                .followEdge(block, terminator[3])
                .writeTerminator(.BranchConditional, [condition, whenTrue, whenFalse])
                break
            }

            let target = known ? whenTrue : whenFalse
            if block.continueBlock != NoBlock
            {
                .writeMerge(block)
            }

            .followEdge(block, target)
            .writeTerminator(.Branch, [target])

        case .Switch:
            let selector = .mapped(terminator[1])
            let known    = .constantIndex(selector)
            .writeMerge(block)
            if known == Swag.U32.Max
            {
                let work = .workWords(count)
                Memory.copy(work, terminator, count * #sizeof(u32))
                work[1] = selector
                for var at = 2_u32; at < count; at += 2
                {
                    .followEdge(block, terminator[at])
                }

                .writeTerminatorWords(work, count)
                break
            }

            // The construct stays, since its blocks can break out of it.
            var target = terminator[2]
            for var at = 3_u32; at < count; at += 2
            {
                if terminator[at] == known
                {
                    target = terminator[at + 1]
                    break
                }
            }

            .followEdge(block, target)
            .writeTerminator(.Switch, [selector, target])

        default:
            let work = .workWords(count)
            Memory.copy(work, terminator, count * #sizeof(u32))
            visitOperands(terminator, #code(operand) { work[operand] = .mapped(terminator[operand]); })

            .writeTerminatorWords(work, count)
        }
    }

    private mtd writeMerge(block: *const Block)
    {
        if block.merge != block.terminator
        {
            discard .append(.input.storage() + block.merge, block.terminator - block.merge)
        }
    }

    private mtd writeTerminator(op: SpvOp, operands: [..] const u32)
    {
        let work = .workWords(cast(u32, 1 + operands.count))
        work[0] = (cast(u32, 1 + operands.count) << 16) | cast(u32, op)
        Memory.copy(work + 1, operands.buffer, operands.count * #sizeof(u32))
        .writeTerminatorWords(work, cast(u32, 1 + operands.count))
    }

    private mtd writeTerminatorWords(words: [*] const u32, count: u32)
    {
        let written = .written.backPtr()
        written.terminator = .append(words, count)
        written.end        = cast(u32, .output.count)
    }

    private mtd followEdge(block: *const Block, label: Ref)
    {
        let target = .places[label]
        for edge in block.firstEdge until block.firstEdge + block.edgeCount where .edges[edge] == target
        {
            .predLive[.edgeSlots[edge]] = true
        }
    }

    // Gives the phis of the next blocks the values the leaves have at the end of this one.
    private mtd leaveBlock(block: *const Block)
    {
        for edge in block.firstEdge until block.firstEdge + block.edgeCount where .predLive[.edgeSlots[edge]]
        {
            let target = ref .blocks[.edges[edge]]
            let slot   = .edgeSlots[edge] - target.firstPred
            let isLoop = .edges[edge] <= .current
            if isLoop
            {
                .closeLoop(target, .written[block.writtenBlock].label)
            }

            var link = target.firstPhi
            while link
            {
                let phi   = ref .phis[link]
                let value = .leafValue(phi.leaf)
                .phiArguments[phi.firstArgument + slot] = value
                if isLoop and phi.written
                {
                    // The value of the loop comes last.
                    let words = .output.storage() + phi.written
                    words[(words[0] >> 16) - 2] = value
                }

                link = phi.next
            }
        }
    }

    // Tells the phis of a loop header which block ends the loop.
    private mtd closeLoop(header: *const Block, last: Ref)
    {
        let words = .output.storage()
        var place = .written[header.writtenBlock].first + 2
        while words[place] & 0xFFFF == cast(u32, SpvOp.Phi)
        {
            place += words[place] >> 16
            words[place - 1] = last
        }
    }

    // Returns the value of a leaf. One that was never written holds anything.
    mtd leafValue(leaf: u32)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        let value = .leaves[leaf].value
        return value == NoRef ? .constants.undefined(.leaves[leaf].type) : value
    }

    // Writing.

    // Returns room for an instruction of `count` words, or for the longer one it can become.
    #[Swag.Inline]
    mtd workWords(count: u32)->[*] u32
        where ends .work
    {
        const Longest = 16_u32
        if .work.count < Math.max(count, Longest)
        {
            .work.resize(Math.max(count, Longest))
        }

        return .work.storage()
    }

    // Appends words to the output and returns their place.
    #[Swag.Inline]
    mtd append(words: [*] const u32, count: u32)->u32
        where ends .output
    {
        let place = cast(u32, .output.count)
        let copy  = .output.emplaceAddress(count)
        for index in count
        {
            copy[index] = words[index]
        }

        return place
    }

    mtd append(words: [..] const u32)->u32
        where ends .output => .append(words.buffer, cast(u32, words.count))

    // Makes `value` stand for `id`.
    //
    // An access to a resource must keep its `NonUniform` decoration, so the id stays as a copy when only it has one.
    mtd setReplacement(id, value: Ref)
        where ends .output
    {
        if .flags[id] & .NonUniform and not (isLocal(value) and .flags[value] & .NonUniform)
        {
            .places[id] = .append([(4_u32 << 16) | cast(u32, SpvOp.CopyObject), .typeOf(value), id, value])
            return
        }

        .replace[id] = value
    }

    // Values.

    private mtd resetValues()
    {
        var bits = 6_u32
        while (1_u64 << bits) < .input.count / 4
        {
            bits += 1
        }

        .values.clear()
        .valueShift = 32 - bits
        .valueHeads.resize(1_u64 << bits)
        Memory.clear(.valueHeads.storage(), .valueHeads.count * #sizeof(u32))
    }

    // Returns the hash of an instruction without its result.
    #[Swag.Inline]
    private mtd const hashValue(words: [*] const u32, epoch: u32)->u32
    {
        const Factor = 0x9E3779B1_u32
        #[Swag.Safety(.Overflow, false)]
        {
            var hash = (words[0] ^ epoch) * Factor
            hash = (hash ^ (hash >> 15) ^ words[1]) * Factor
            let count = words[0] >> 16
            if count == 5 and traitsOf(words) & .Commutative
            {
                hash ^= (words[3] * Factor) + (words[4] * Factor)
                return hash * Factor
            }

            for index in 3_u32 until count
            {
                hash = (hash ^ (hash >> 15) ^ words[index]) * Factor
            }

            return hash
        }
    }

    // Finds an equal instruction that dominates this one and makes it stand for the result.
    private mtd reuseValue(words: [*] const u32, epoch: u32)->bool
    {
        const Decorated: IdFlags = .NoContraction | .NonUniform
        let hash = .hashValue(words, epoch)
        var link = .valueHeads[hash >> .valueShift]
        while link
        {
            let entry = ref .values[link - 1]
            if entry.hash == hash and
               entry.epoch == epoch and
               entry.place and
               .isSame(words, .output.storage() + entry.place) and
               (.flags[words[2]] & Decorated) == (.flags[entry.value] & Decorated)
            {
                .replace[words[2]] = entry.value
                return true
            }

            link = entry.next
        }

        return false
    }

    private mtd const isSame(a, b: [*] const u32)->bool
    {
        if a[0] != b[0] or a[1] != b[1]
        {
            return false
        }

        let count = a[0] >> 16
        if count == 5 and a[3] == b[4] and a[4] == b[3] and traitsOf(a) & .Commutative
        {
            return true
        }

        for index in 3_u32 until count where a[index] != b[index]
        {
            return false
        }

        return true
    }

    // Remembers the instruction at `place` of the output.
    private mtd addValue(words: [*] const u32, place, epoch: u32)
    {
        .addEntry({hash: .hashValue(words, epoch), place: place, value: words[2], epoch: epoch})
    }

    private mtd addEntry(entry: ValueEntry)
    {
        let head = ref .valueHeads[entry.hash >> .valueShift]
        .values.add(entry)
        .values.backPtr().next = deref head
        deref head = cast(u32, .values.count)
    }

    #[Swag.Inline]
    private func hashRead(pointer: Ref, epoch: u32)->u32
    {
        #[Swag.Safety(.Overflow, false)]
        {
            let hash = (pointer ^ (epoch << 7)) * 0x9E3779B1_u32
            return (hash ^ (hash >> 15)) * 0x85EBCA6B_u32
        }
    }

    // Returns what a read of `pointer` gave before in the same state of the memory, or [[NoRef]].
    private mtd const findRead(pointer: Ref, epoch: u32, flags: IdFlags)->Ref
    {
        let hash = hashRead(pointer, epoch)
        var link = .valueHeads[hash >> .valueShift]
        while link
        {
            let entry = ref .values[link - 1]
            if entry.hash == hash and entry.epoch == epoch and entry.pointer == pointer
            {
                let known: IdFlags = isLocal(entry.value) ? .flags[entry.value] : cast(IdFlags, 0_u8)
                if flags & .NonUniform == known & .NonUniform
                {
                    return entry.value
                }
            }

            link = entry.next
        }

        return NoRef
    }

    private mtd addRead(pointer: Ref, epoch: u32, value: Ref)
    {
        .addEntry({hash: hashRead(pointer, epoch), pointer: pointer, value: value, epoch: epoch})
    }

    // Instructions.

    private mtd rewriteInstruction(words: [*] const u32)
    {
        let count = words[0] >> 16
        switch cast(SpvOp, words[0] & 0xFFFF)
        {
        case .Load:
            .rewriteLoad(words)
            return

        case .Store:
            .rewriteStore(words)
            return

        case .AccessChain, .InBoundsAccessChain:
            if .flags[words[2]] & .Chain and not .variables[.info[.mapped(words[3])]].inMemory
            {
                return
            }

        case .Nop, .Line, .NoLine, .Name:
            return

        default:
            break
        }

        let work = .workWords(count)
        for index in count
        {
            work[index] = words[index]
        }

        visitOperands(words, #code(operand) { work[operand] = .mapped(words[operand]); })
        discard .commit(work)
    }

    // Writes the instruction whose words start at `work`, unless something simpler gives its result.
    // Returns the value of the result.
    mtd commit(work: [*] u32)->Ref
        where ends .output
        where ends .values
        where ends any FunctionIr.decorations
    {
        let result = resultWord(work[0] & 0xFFFF)
        let traits = traitsOf(work)
        if not (traits & .Removable)
        {
            .writeEffect(work, result)
            return result ? work[result] : NoRef
        }

        let id = work[result]
        if traits & .Pure
        {
            let value = .simplify(work)
            if value != NoRef
            {
                .setReplacement(id, value)
                return value
            }

            if .reuseValue(work, 0)
            {
                return .replace[id]
            }
        }
        else if traits & .BlockPure
        {
            .restoreSampledImage(work)
            if .reuseValue(work, .blockEpoch)
            {
                return .replace[id]
            }
        }

        let place = .append(work, work[0] >> 16)
        .places[id] = place
        let written = .written.backPtr()
        let now     = traitsOf(work)
        if not (now & .Free)
        {
            written.work += 1
        }

        if not (now & .Cheap) or .flags[id] & .NonUniform
        {
            written.fixed = written.fixed or not (now & .Pure)
            written.work  += 4
        }

        if now & .Guarded and not .isDefined(work)
        {
            written.fixed = true
        }

        if now & (.Pure | .BlockPure)
        {
            .addValue(work, place, now & .Pure ? 0_u32 : .blockEpoch)
        }

        if work[0] & 0xFFFF == cast(u32, SpvOp.SampledImage)
        {
            .flags[id] |= .SampledImage
        }

        return id
    }

    // Writes an instruction that must run, and forgets what it can change.
    private mtd writeEffect(work: [*] u32, result: u32)
    {
        let place = .append(work, work[0] >> 16)
        if result
        {
            .places[work[result]] = place
        }

        .written.backPtr().fixed = true
        switch cast(SpvOp, work[0] & 0xFFFF)
        {
        case .ImageWrite: .invalidate(.Buffer)
        case .EmitVertex, .EndPrimitive, .ReadClockKHR: .newSideEffect()
        default: .invalidate(.Unknown)
        }
    }

    // Creates an instruction with a result and returns its value.
    mtd emit(op: SpvOp, type: TypeId, operands: [..] const u32)->Ref
    {
        var words: [16] u32
        Swag.assert(operands.count <= 13)
        words[0] = (cast(u32, 3 + operands.count) << 16) | cast(u32, op)
        words[1] = type
        words[2] = .newId()
        for operand, index in operands
        {
            words[3 + index] = operand
        }

        return .commit(ref words[0])
    }

    // An image and its sampler combine in the block that uses them. A call copied between the two
    // leaves them in different blocks.
    private mtd restoreSampledImage(work: [*] u32)
    {
        let image = work[3]
        if work[0] >> 16 < 4 or not isLocal(image) or not (.flags[image] & .SampledImage)
        {
            return
        }

        if .places[image] >= .written.back().first
        {
            return
        }

        let words = .definition(image)
        let copy  = .emit(.SampledImage, words[1], [words[3], words[4]])
        if .flags[image] & .NonUniform and not (.flags[copy] & .NonUniform)
        {
            .flags[copy] |= .NonUniform
            .code.decorations.add({target: copy, kind: SpvDecoration.NonUniform})
        }

        .replace[image] = copy
        work[3]         = copy
    }

    // Memory.

    // Returns the memory a pointer reaches.
    private mtd const groupOf(pointer: Ref)->MemoryGroup
    {
        var base = pointer
        while isLocal(base)
        {
            if .flags[base] & .Variable
            {
                return .Function
            }

            let words = .definition(base)
            let op    = cast(SpvOp, words[0] & 0xFFFF)
            if op != .AccessChain and op != .InBoundsAccessChain and op != .CopyObject
            {
                return groupOfStorage(.types.get(.typeOf(base)).storage)
            }

            base = words[3]
        }

        return isGlobal(base) ? .globalTraits[refIndex(base)].group : .Unknown
    }

    // Returns whether a pointer reaches a variable that nothing reads.
    private mtd const isUnreadVariable(pointer: Ref)->bool
    {
        var base = pointer
        while isLocal(base) and not (.flags[base] & .Variable)
        {
            if .definingOp(base) != .AccessChain
            {
                return false
            }

            base = .definition(base)[3]
        }

        return isLocal(base) and not .variables[.info[base]].read
    }

    private mtd rewriteLoad(words: [*] const u32)
    {
        let id      = words[2]
        let pointer = .mapped(words[3])
        var path: LeafPath
        if .reachLeaves(pointer, ref path)
        {
            .setReplacement(id, .loadLeaves(pointer, ref path))
            return
        }

        let group = .groupOf(pointer)
        let count = words[0] >> 16
        if group == .Unknown or (count > 4 and words[4] & 1 != 0)
        {
            let work = .workWords(count)
            Memory.copy(work, words, count * #sizeof(u32))
            work[3]     = pointer
            .places[id] = .append(work, count)
            .written.backPtr().fixed = true
            return
        }

        let epoch = group == .ReadOnly ? 1_u32 : .epochs[cast(u32, group)]
        let known = .findRead(pointer, epoch, .flags[id])
        if known != NoRef
        {
            .setReplacement(id, known)
            return
        }

        if not (.flags[id] & .Whole) and .types.get(words[1]).kind == .Struct and count == 4
        {
            .replace[id] = .loadMembers(pointer, words[1])
            return
        }

        let work = .workWords(count)
        Memory.copy(work, words, count * #sizeof(u32))
        work[3]     = pointer
        .places[id] = .append(work, count)
        .addRead(pointer, epoch, id)
        let written = .written.backPtr()
        written.fixed = true
    }

    // Reads the members of a struct one by one, since only some of them are used.
    private mtd loadMembers(pointer: Ref, type: TypeId)->Ref
    {
        let kind = .types.get(type)
        if kind.kind != .Struct or kind.length > 32
        {
            let id = .newId()
            .flags[id] |= .Whole
            let words: [4] u32 = [(4_u32 << 16) | cast(u32, SpvOp.Load), type, id, pointer]
            .rewriteLoad(words)
            return .replace[id]
        }

        var members: [32] Ref
        let storage = .types.get(.typeOf(pointer)).storage
        let count   = kind.length
        for index in count
        {
            let memberType = .types.member(type, index).type
            let place      = .emit(.AccessChain,
                                   .types.pointer(storage, memberType),
                                   [pointer, .constants.s32Constant(cast(s32, index))])
            members[index] = .loadMembers(place, memberType)
        }

        return .compose(type, ref members[0], count)
    }

    // Returns the composite of `count` values.
    mtd compose(type: TypeId, parts: [*] const Ref, count: u32)->Ref
    {
        var words: [3 + 64] u32
        words[0] = ((3 + count) << 16) | cast(u32, SpvOp.CompositeConstruct)
        words[1] = type
        words[2] = .newId()
        for index in count
        {
            words[3 + index] = parts[index]
        }

        return .commit(ref words[0])
    }

    private mtd rewriteStore(words: [*] const u32)
    {
        let pointer = .mapped(words[1])
        let value   = .mapped(words[2])
        var path: LeafPath
        if .reachLeaves(pointer, ref path)
        {
            .storePath(pointer, ref path, value)
            return
        }

        if .isUnreadVariable(pointer)
        {
            return
        }

        let group = .groupOf(pointer)
        let count = words[0] >> 16
        let work  = .workWords(count)
        Memory.copy(work, words, count * #sizeof(u32))
        work[1] = pointer
        work[2] = value
        discard .append(work, count)
        .written.backPtr().fixed = true
        .invalidate(group)
        if group < .ReadOnly and count == 3
        {
            .addRead(pointer, .epochs[cast(u32, group)], value)
        }
    }

    // Returns the value of the part of a variable that a pointer reaches.
    private mtd loadLeaves(pointer: Ref, path: *const LeafPath)->Ref
    {
        var next  = path.first
        var value = .composeLeaves(path.type, ref next)
        if not (.flags[pointer] & .Chain)
        {
            return value
        }

        // The indices inside of the leaf.
        let place = .info[pointer]
        let count = .input[place] >> 16
        var type  = path.type
        for at in path.rest until count
        {
            value = .extractComponent(value, type, .mapped(.input[place + at]))
            type  = .partType(type, .constantIndex(.mapped(.input[place + at])))
        }

        return value
    }

    // Returns the type of element `index` of a composite.
    private mtd const partType(type: TypeId, index: u32)->TypeId
    {
        let kind = .types.get(type)
        return kind.kind == .Struct ? .types.member(type, index).type : kind.element
    }

    // Returns element `index` of a composite.
    private mtd extractComponent(value: Ref, type: TypeId, index: Ref)->Ref
    {
        let known   = .constantIndex(index)
        let element = .partType(type, known)
        if known != Swag.U32.Max
        {
            return .emit(.CompositeExtract, element, [value, known])
        }

        return .emit(.VectorExtractDynamic, element, [value, index])
    }

    // Returns the value of type `type` made of the leaves from `next` on.
    private mtd composeLeaves(type: TypeId, next: *u32)->Ref
    {
        let kind = .types.get(type)
        if .leaves[deref next].type == type
        {
            deref next += 1
            return .leafValue(deref next - 1)
        }

        var parts: [64] Ref
        let count   = kind.length
        let isArray = kind.kind == .Array
        let element = kind.element
        for index in count
        {
            parts[index] = .composeLeaves(isArray ? element : .types.member(type, index).type, next)
        }

        return .compose(type, ref parts[0], count)
    }

    private mtd storePath(pointer: Ref, path: *const LeafPath, value: Ref)
    {
        let place = .flags[pointer] & .Chain ? .info[pointer] : 0_u32
        let count = place ? .input[place] >> 16 : 0
        if not place or path.rest == count
        {
            .storeLeaves(path.first, path.type, value)
            return
        }

        // Replace one column or one component of the leaf, or one component of a column.
        let leaf  = .leafValue(path.first)
        let index = .mapped(.input[place + path.rest])
        if path.rest + 1 == count
        {
            .setLeaf(path.first, .insertComponent(leaf, path.type, index, value))
            return
        }

        let column     = .extractComponent(leaf, path.type, index)
        let columnType = .types.get(path.type).element
        let changed    = .insertComponent(column, columnType, .mapped(.input[place + path.rest + 1]), value)
        .setLeaf(path.first, .insertComponent(leaf, path.type, index, changed))
    }

    private mtd insertComponent(value: Ref, type: TypeId, index, component: Ref)->Ref
    {
        let known = .constantIndex(index)
        if known != Swag.U32.Max
        {
            return .emit(.CompositeInsert, type, [component, value, known])
        }

        return .emit(.VectorInsertDynamic, type, [value, component, index])
    }

    // Writes `value` to the leaves from `first` on.
    private mtd storeLeaves(first: u32, type: TypeId, value: Ref)
    {
        let kind = .types.get(type)
        if .leaves[first].type == type
        {
            .setLeaf(first, value)
            return
        }

        let isArray = kind.kind == .Array
        let element = kind.element
        var leaf    = first
        for index in kind.length
        {
            let partType = isArray ? element : .types.member(type, index).type
            .storeLeaves(leaf, partType, .emit(.CompositeExtract, partType, [value, index]))
            leaf += .leafCount(partType)
        }
    }

    // Global variables.

    // Finds which memory each global variable is, and those that nothing writes.
    mtd describeGlobals()
        where ends .globalTraits
    {
        .globalTraits.clear()
        .globalTraits.resize(.module.globals.count)
        for variable, index in .module.globals where variable.kind == .Variable
        {
            var group = groupOfStorage(variable.storage)
            if variable.storage == .StorageBuffer
            {
                let access = .blockAccess(variable.type)
                if access & (.Coherent | .Volatile)
                {
                    group = .Unknown
                }
                else if access & .ReadOnly
                {
                    group = .ReadOnly
                }
            }

            .globalTraits[index].group = group
        }

        for decoration in .module.decorations where isGlobal(decoration.target)
        {
            let traits = ref .globalTraits[refIndex(decoration.target)]
            switch decoration.kind
            {
            case .Coherent, .Volatile:
                traits.group = .Unknown

            case .NonWritable:
                if traits.group == .Buffer
                {
                    traits.group = .ReadOnly
                }

            case .BuiltIn:
                if decoration.operand == cast(u32, SpvBuiltIn.HelperInvocation)
                {
                    traits.group = .Unknown
                }

            default:
                break
            }
        }
    }

    // Returns the qualifiers of the members of a block: `ReadOnly` when all have it, the others when one does.
    private mtd const blockAccess(type: TypeId)->MemberFlags
    {
        var block = .types.get(type)
        while block.kind == .Array or block.kind == .RuntimeArray
        {
            block = .types.get(block.element)
        }

        if block.kind != .Struct
        {
            return cast(MemberFlags, 0_u16)
        }

        var shared: MemberFlags = .ReadOnly
        var found:  MemberFlags = cast(MemberFlags, 0_u16)
        for index in block.length
        {
            let flags = .types.members[block.first + index].flags
            shared &= flags
            found  |= flags
        }

        return shared | (found & (.Coherent | .Volatile))
    }
}

// Returns the memory of a storage class when nothing else is known of the variable.
private func groupOfStorage(storage: SpvStorage)->MemoryGroup
{
    switch storage
    {
    case .Input, .Uniform, .PushConstant, .UniformConstant: return .ReadOnly
    case .Function:      return .Function
    case .Private:       return .Private
    case .Output:        return .Output
    case .Workgroup, .TaskPayloadWorkgroupEXT: return .Shared
    case .StorageBuffer: return .Buffer
    default:             return .Unknown
    }
}
