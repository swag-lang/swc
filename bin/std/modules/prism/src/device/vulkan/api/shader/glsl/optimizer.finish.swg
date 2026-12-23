#global internal
#global namespace Vulkan.Shader.Glsl

using Core

impl Optimizer
{
    // Writes what the function needs of `output` back to it, and describes the function to its callers.
    mtd finish(summary: *FunctionSummary)
    {
        let renamed = .reducePhis()
        .markLive()
        .joinBlocks()
        .describeReturns(summary)
        .writeCode(summary, renamed)
        .writeVariables()
        .keepDetails()
    }

    // Replaces each phi whose operands are one value and itself. Returns whether there was one.
    private mtd reducePhis()->bool
    {
        let words = .output.storage()
        for ref header in .written where .blocks[header.source].continueBlock != NoBlock
        {
            .openLoop(header)
        }

        var reduced = false
        var changed = true
        while changed
        {
            changed = false
            for place in .phiPlaces
            {
                let phi = words + place
                if .replace[phi[2]] != phi[2]
                {
                    continue
                }

                var value  = NoRef
                var unique = true
                for var at = 3_u32; at < phi[0] >> 16 and unique; at += 2
                {
                    let operand = .resolve(phi[at])
                    if operand != phi[2] and operand != value
                    {
                        unique = value == NoRef
                        value  = operand
                    }
                }

                if unique and value != NoRef
                {
                    .replace[phi[2]] = value
                    changed = true
                    reduced = true
                }
            }
        }

        return reduced
    }

    // Removes the operand of the end of a loop that nothing reaches from the phis of its header.
    private mtd openLoop(header: *const WrittenBlock)
    {
        let words = .output.storage()
        let block = ref .blocks[header.source]
        let last  = block.firstPred + block.predCount - 1
        let end   = .blocks[block.continueBlock].label
        if .preds[last] < header.source or .predLive[last]
        {
            return
        }

        var place = header.first + 2
        while words[place] & 0xFFFF == cast(u32, SpvOp.Phi)
        {
            let phi = words + place
            place += phi[0] >> 16
            words[place - 2] = phi[2]
            words[place - 1] = end
        }
    }

    // Liveness.

    // Marks the values that something needs.
    private mtd markLive()
    {
        .worklist.clear()
        let words = .output.storage()
        for ref block in .written
        {
            var at = block.first + 2
            while at < block.merge
            {
                let instruction = words + at
                at += instruction[0] >> 16
                if not (traitsOf(instruction) & .Removable)
                {
                    visitOperands(instruction, #code(place) { .markValue(instruction[place]); })
                }
            }

            let terminator = words + block.terminator
            switch cast(SpvOp, terminator[0] & 0xFFFF)
            {
            case .BranchConditional, .Switch, .ReturnValue: .markValue(terminator[1])
            case .EmitMeshTasksEXT: visitOperands(terminator, #code(place) { .markValue(terminator[place]); })
            default: break
            }
        }

        while .worklist.count
        {
            let instruction = words + .worklist.popBack()
            if instruction[0] & 0xFFFF == cast(u32, SpvOp.Phi)
            {
                for var at = 3_u32; at < instruction[0] >> 16; at += 2
                {
                    .markValue(instruction[at])
                }

                continue
            }

            visitOperands(instruction, #code(place) { .markValue(instruction[place]); })
        }
    }

    #[Swag.Inline]
    private mtd markValue(id: Ref)
    {
        if not isLocal(id)
        {
            return
        }

        let value = .resolve(id)
        if not isLocal(value) or .flags[value] & .Live
        {
            return
        }

        .flags[value] |= .Live
        if .places[value]
        {
            .worklist.add(.places[value])
        }
    }

    // Blocks.

    // Finds the constructs that are not needed and the blocks that only continue another one.
    private mtd joinBlocks()
    {
        for index in cast(u32, .written.count)
        {
            .places[.written[index].label] = index
            .written[index].head = index
        }

        for index in cast(u32, .written.count)
        {
            .countTargets(index)
        }

        .encloseBlocks()
        for index in cast(u32, .written.count)
        {
            .dropConstruct(index)
        }

        let words = .output.storage()
        for ref block in .written where block.merge != block.terminator and not block.dropped
        {
            .nameBlock(words[block.merge + 1])
            if words[block.merge] & 0xFFFF == cast(u32, SpvOp.LoopMerge)
            {
                .nameBlock(words[block.merge + 2])
                if .writtenAt(words[block.merge + 2]) == NoBlock
                {
                    // The end of the loop will be written, and leads back to its header.
                    block.predCount += 1
                }
            }
        }

        for index in cast(u32, .written.count)
        {
            .joinNext(index)
        }
    }

    // Returns the block that has a label, or [[NoBlock]] when it was not written.
    private mtd const writtenAt(label: Ref)->u32
    {
        let index = .places[label]
        return index < .written.count and .written[index].label == label ? index : NoBlock
    }

    private mtd nameBlock(label: Ref)
    {
        let index = .writtenAt(label)
        if index != NoBlock
        {
            .written[index].named = true
        }
    }

    private mtd countTargets(index: u32)
    {
        let terminator = .output.storage() + .written[index].terminator
        let count      = terminator[0] >> 16
        switch cast(SpvOp, terminator[0] & 0xFFFF)
        {
        case .Branch:
            .countTarget(index, terminator[1])

        case .BranchConditional:
            .countTarget(index, terminator[2])
            .countTarget(index, terminator[3])

        case .Switch:
            for var at = 2_u32; at < count; at += 2
            {
                .countTarget(index, terminator[at])
            }

        default:
            break
        }
    }

    private mtd countTarget(from: u32, label: Ref)
    {
        let target = ref .written[.places[label]]
        target.predCount += 1
        target.pred      = from
    }

    // Finds the innermost construct around each block.
    private mtd encloseBlocks()
    {
        .stack.clear()
        for index in cast(u32, .written.count)
        {
            let block = ref .written[index]
            while .stack.count and .mergeOf(.stack.back()) <= block.source
            {
                .stack.removeBack()
            }

            block.enclosing = .stack.count ? .stack.back() : NoBlock
            if block.merge != block.terminator
            {
                .stack.add(index)
            }
        }
    }

    // Returns the block of the input that ends the construct a written block heads.
    private mtd const mergeOf(index: u32)->u32 => .blocks[.written[index].last].mergeBlock

    // Returns whether a loop or a switch, which its blocks can break out of, has nothing to break
    // out of and can disappear.
    private mtd dropConstruct(index: u32)
    {
        let block      = ref .written[index]
        let words      = .output.storage()
        let terminator = words[block.terminator]
        if block.merge == block.terminator
        {
            return
        }

        if words[block.merge] & 0xFFFF == cast(u32, SpvOp.LoopMerge)
        {
            // The loop runs once when nothing reaches its end.
            if .writtenAt(words[block.merge + 2]) != NoBlock
            {
                return
            }
        }
        else if terminator != ((3_u32 << 16) | cast(u32, SpvOp.Switch))
        {
            return
        }

        let merge = .writtenAt(words[block.merge + 1])
        if merge != NoBlock
        {
            let target = ref .written[merge]
            if target.predCount > 1 or (.written[target.pred].enclosing != index and target.pred != index)
            {
                return
            }

            // A condition that chooses between leaving the construct and staying needs its merge.
            if words[.written[target.pred].terminator] & 0xFFFF == cast(u32, SpvOp.BranchConditional)
            {
                return
            }
        }

        block.dropped = true
    }

    // Joins the target of a branch to the block that ends with it when nothing else leads there.
    private mtd joinNext(index: u32)
    {
        let block = ref .written[index]
        let words = .output.storage() + block.terminator
        let op    = cast(SpvOp, words[0] & 0xFFFF)
        if op != .Branch and not (op == .Switch and block.dropped)
        {
            return
        }

        let next   = .places[words[op == .Branch ? 1 : 2]]
        let target = ref .written[next]
        if target.predCount != 1 or target.named or next <= index
        {
            return
        }

        // A merge instruction moves to the end of the joined blocks, where only a branch may follow.
        let head = ref .written[block.head]
        if head.carries or .hasMerge(index)
        {
            let last = .output.storage()[target.terminator] & 0xFFFF
            if .hasMerge(next) or (last != cast(u32, SpvOp.Branch) and last != cast(u32, SpvOp.BranchConditional))
            {
                return
            }

            head.carries = true
        }

        target.head = block.head
        block.next  = next
    }

    private mtd const hasMerge(index: u32)->bool
    {
        let block = ref .written[index]
        return block.merge != block.terminator and not block.dropped
    }

    // Describes how the function returns.
    private mtd describeReturns(summary: *FunctionSummary)
    {
        var count = 0_u32
        summary.returns    = .Never
        summary.terminates = false
        for index in cast(u32, .written.count)
        {
            let block = ref .written[index]
            switch cast(SpvOp, .output[block.terminator] & 0xFFFF)
            {
            case .Return, .ReturnValue:
                count += 1
                let isLast = count == 1 and block.head == .lastHead()
                summary.returnLabel = .written[block.head].label
                if .isBreakable(index)
                {
                    summary.returns = .Nested
                }
                else if summary.returns != .Nested
                {
                    summary.returns = isLast ? .Single : .Several
                }

            case .Kill, .TerminateInvocation, .EmitMeshTasksEXT:
                summary.terminates = true

            default:
                break
            }
        }
    }

    // Returns the last block that starts with a label.
    private mtd const lastHead()->u32
    {
        var index = cast(u32, .written.count) - 1
        while .written[index].head != index
        {
            index -= 1
        }

        return index
    }

    // Returns whether a block is inside of a loop or a switch.
    private mtd const isBreakable(index: u32)->bool
    {
        var header = .written[index].enclosing
        while header != NoBlock
        {
            let block = ref .written[header]
            if not block.dropped and
               (.output[block.merge] & 0xFFFF == cast(u32, SpvOp.LoopMerge) or
                .output[block.terminator] & 0xFFFF == cast(u32, SpvOp.Switch))
            {
                return true
            }

            header = block.enclosing
        }

        return false
    }

    // Writing.

    private mtd writeCode(summary: *FunctionSummary, renamed: bool)
    {
        let code = ref .code.code
        code.words.clear()
        code.words.reserve(.output.count + 16)
        .code.calls.clear()
        summary.size = 0

        let last  = .lastHead()
        var heads = 0_u32
        for index in last + 1 where .written[index].head == index
        {
            heads += 1

            // The blocks that nothing reaches come before the last one, which returns.
            if index == last and index
            {
                .writeMissing()
            }

            code.add(.Label, .written[index].label)
            var part  = index
            var merge = 0_u32
            for
            {
                let block = ref .written[part]
                summary.size += .writeInstructions(block, renamed)
                if .hasMerge(part)
                {
                    merge = block.merge
                }

                if not block.next
                {
                    .writeEnd(block, merge)
                    break
                }

                part = block.next
            }
        }

        if last == 0
        {
            .writeMissing()
        }

        summary.simple = heads == 1
    }

    // Writes the instructions of a block that something needs and returns their number.
    private mtd writeInstructions(block: *const WrittenBlock, renamed: bool)->u32
    {
        let words  = .output.storage()
        var result = 0_u32
        var at     = block.first + 2
        while at < block.merge
        {
            let source = words + at
            let op     = source[0] & 0xFFFF
            let count  = source[0] >> 16
            at += count
            if traitsOf(source) & .Removable
            {
                let id = source[resultWord(op)]
                if not (.flags[id] & .Live) or .replace[id] != id
                {
                    continue
                }
            }

            result += 1
            let target = .code.code.words.emplaceAddress(count)
            for index in count
            {
                target[index] = source[index]
            }

            if op == cast(u32, SpvOp.Phi)
            {
                .code.code.words.resize(.code.code.words.count - count + .writeParents(target, block))
            }
            else if renamed
            {
                visitOperands(source, #code(place) { target[place] = .resolve(source[place]); })
            }

            if op == cast(u32, SpvOp.FunctionCall)
            {
                .code.calls.addOnce(.calleeOf(source))
            }
        }

        return result
    }

    // Names the final parents of a phi of `block`. Returns its word count.
    private mtd writeParents(phi: [*] u32, block: *const WrittenBlock)->u32
    {
        let count = phi[0] >> 16
        var size  = 3_u32
        for var at = 3_u32; at < count; at += 2
        {
            let parent = .writtenAt(phi[at + 1])
            if parent != NoBlock
            {
                phi[size]     = .resolve(phi[at])
                phi[size + 1] = .written[.written[parent].head].label
                size          += 2
            }
            else if not block.dropped
            {
                // The end of a loop that never loops, which [[Optimizer.writeMissing]] writes.
                phi[size]     = .constants.undefined(phi[1])
                phi[size + 1] = phi[at + 1]
                size          += 2
            }
        }

        phi[0] = (size << 16) | cast(u32, SpvOp.Phi)
        return size
    }

    // Writes the merge instruction at `merge`, or none for zero, and the terminator of a block.
    private mtd writeEnd(block: *const WrittenBlock, merge: u32)
    {
        let words = .output.storage()
        if merge
        {
            .copyCode(words + merge)
        }

        let terminator = words + block.terminator
        if block.dropped and terminator[0] & 0xFFFF == cast(u32, SpvOp.Switch)
        {
            .code.code.add(.Branch, terminator[2])
            return
        }

        let target = .copyCode(terminator)
        switch cast(SpvOp, terminator[0] & 0xFFFF)
        {
        case .BranchConditional, .Switch, .ReturnValue: target[1] = .resolve(target[1])
        case .EmitMeshTasksEXT: visitOperands(terminator, #code(place) { target[place] = .resolve(terminator[place]); })
        default: break
        }
    }

    #[Swag.Discardable]
    private mtd copyCode(words: [*] const u32)->[*] u32
    {
        let count  = words[0] >> 16
        let target = .code.code.words.emplaceAddress(count)
        for index in count
        {
            target[index] = words[index]
        }

        return target
    }

    // Writes the blocks that a merge instruction names and that nothing reaches.
    private mtd writeMissing()
    {
        let words = .output.storage()
        for index in cast(u32, .written.count) where .hasMerge(index)
        {
            let block = ref .written[index]
            let merge = words + block.merge
            if .writtenAt(merge[1]) == NoBlock
            {
                .code.code.add(.Label, merge[1])
                .code.code.add(.Unreachable)
            }

            if merge[0] & 0xFFFF == cast(u32, SpvOp.LoopMerge) and .writtenAt(merge[2]) == NoBlock
            {
                .code.code.add(.Label, merge[2])
                .code.code.add(.Branch, .written[block.head].label)
            }
        }
    }

    // Keeps the variables that stay in memory and that something reaches.
    private mtd writeVariables()
    {
        let words = ref .code.variables.words
        words.clear()
        for variable in .variables where variable.inMemory and .flags[variable.id] & .Live
        {
            if variable.initializer != NoRef
            {
                .code.variables.add(.Variable,
                                    variable.pointerType,
                                    variable.id,
                                    cast(u32, SpvStorage.Function),
                                    variable.initializer)
            }
            else
            {
                .code.variables.add(.Variable, variable.pointerType, variable.id, cast(u32, SpvStorage.Function))
            }
        }
    }

    // Keeps the decorations and the names of what remains.
    private mtd keepDetails()
    {
        var kept = 0_u64
        for index in .code.decorations.count
        {
            let decoration = .code.decorations[index]
            if .remains(decoration.target)
            {
                .code.decorations[kept] = decoration
                kept += 1
            }
        }

        .code.decorations.resize(kept)
        kept = 0
        for index in .code.names.count
        {
            let name = .code.names[index]
            if .remains(name.id)
            {
                .code.names[kept] = name
                kept += 1
            }
        }

        .code.names.resize(kept)
    }

    #[Swag.Inline]
    private mtd const remains(id: Ref)->bool => not isLocal(id) or .flags[id] & (.Live | .Parameter) != 0
}
