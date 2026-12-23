#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Instructions a function called from several places can have and still be copied to its callers. A
// call costs its arguments, the variables that carry them and a jump: small functions are cheaper
// without it. Larger ones stay shared, since copies of copies make a traced shader explode.
private const SmallFunction = 64_u32
private const TinyFunction  = 8_u32     // For [[OptimizationLevel.Size]].

// Where [[Optimizer.readInput]] is in the caller.
private struct CallSite
{
    label:         Ref     // The block being copied.
    tail:          Ref     // The block that holds the instructions being copied, after a call opened others.
    continueLabel: Ref     // Of the innermost loop header read.
    mergeLabel:    Ref
    continueEnd:   Ref     // The block that ends the continue construct being copied, or [[NoRef]].
}

impl Optimizer
{
    // Copies the words of the function to `input`, with the bodies of the callees worth it in place of
    // their calls.
    //
    // The ids of a copied body are shifted past those of the caller. Its parameters become copies of
    // the arguments and the result of the call a copy of the returned value.
    mtd readInput()
    {
        let words = .code.code.words.storage()
        let count = cast(u32, .code.code.words.count)
        .input.clear()
        if not .code.calls.count
        {
            .copyWords(words, count)
            return
        }

        var site: CallSite
        var from = 0_u32
        for var at = 0_u32; at < count; at += words[at] >> 16
        {
            switch cast(SpvOp, words[at] & 0xFFFF)
            {
            case .Label:
                site.label = words[at + 1]
                site.tail  = site.label
                if site.label == site.continueLabel and site.continueEnd == NoRef
                {
                    site.continueEnd = site.mergeLabel
                }
                else if site.label == site.continueEnd
                {
                    site.continueEnd = NoRef
                }

            case .LoopMerge:
                site.mergeLabel    = words[at + 1]
                site.continueLabel = words[at + 2]

            case .Branch, .BranchConditional, .Switch:

                // The phis that name the block mean the one that now ends with its branch.
                .replace[site.label] = site.tail

            case .FunctionCall:
                if not .shouldInline(words + at, ref site)
                {
                    break
                }

                .copyWords(words + from, at - from)
                .inlineCall(words + at, ref site)
                from = at + (words[at] >> 16)

            default:
                break
            }
        }

        .copyWords(words + from, count - from)
    }

    #[Swag.Inline]
    private mtd copyWords(words: [*] const u32, count: u32)
    {
        Memory.copy(.input.emplaceAddress(count), words, count * #sizeof(u32))
    }

    // Returns whether the body of a callee replaces its call.
    private mtd const shouldInline(call: [*] const u32, site: *const CallSite)->bool
    {
        let summary = ref .summaries[.calleeOf(call)]
        if summary.returns == .Never or summary.returns == .Nested
        {
            return false
        }

        // Nothing can leave a continue construct.
        if summary.terminates and site.continueEnd != NoRef
        {
            return false
        }

        if summary.sites > 1 and summary.size > (.level == .Size ? TinyFunction : SmallFunction)
        {
            return false
        }

        // A loop header is one block: the instructions before its merge cannot be split.
        var next = call
        while not summary.simple
        {
            next += next[0] >> 16
            switch cast(SpvOp, next[0] & 0xFFFF)
            {
            case .LoopMerge: return false

            case .SelectionMerge, .Branch, .BranchConditional, .Switch, .Return,
                 .ReturnValue, .Unreachable, .Kill, .TerminateInvocation, .EmitMeshTasksEXT:
                return true

            default: break
            }
        }

        return true
    }

    // Copies the body of a callee.
    private mtd inlineCall(call: [*] const u32, site: *CallSite)
    {
        let function = .calleeOf(call)
        let summary  = ref .summaries[function]
        let callee   = ref .module.functions[function]
        let base     = .code.idCount
        .code.idCount += callee.idCount
        .addIds(callee.idCount)

        for parameter, index in callee.parameters
        {
            // What a pointer reaches must be known before the blocks are rewritten.
            let type = .types.parameter(callee.type, cast(u32, index))
            if .types.get(type).kind == .Pointer
            {
                .replace[base + parameter] = .mapped(call[4 + index])
            }

            .appendInput(.CopyObject, [type, base + parameter, call[4 + index]])
        }

        for decoration in callee.decorations where .replace[base + decoration.target] == base + decoration.target
        {
            .code.decorations.add({
                target: base + decoration.target,
                kind: decoration.kind,
                operand: decoration.operand,
                hasOperand: decoration.hasOperand})
        }

        for name in callee.names where .replace[base + name.id] == base + name.id
        {
            .code.names.add({id: base + name.id, name: name.name})
        }

        for capability in callee.capabilities
        {
            .code.capabilities.addOnce(capability)
        }

        .inlineVariables(callee, base)

        let words = callee.code.words.storage()
        let count = cast(u32, callee.code.words.count)
        let entry = base + words[1]
        if summary.returns == .Single
        {
            // The first label and the return disappear: the body continues the block of the call.
            const LabelWords = 2_u32
            let returnWords = call[1] == TypeVoid ? 1_u32 : 2_u32
            .copyRenamed(words + LabelWords, count - LabelWords - returnWords, base)
            .replace[entry] = site.tail
            if not summary.simple
            {
                site.tail = base + summary.returnLabel
            }

            if returnWords == 2
            {
                .appendInput(.CopyObject, [call[1], call[2], shifted(words[count - 1], base)])
            }

            return
        }

        .inlineSeveralReturns(call, words, count, base, site)
    }

    // Copies a body with several returns in a switch of one case, which each return breaks from.
    private mtd inlineSeveralReturns(call, words: [*] const u32, count, base: u32, site: *CallSite)
    {
        let merge = .newId()
        let entry = base + words[1]
        .appendInput(.SelectionMerge, [merge, 0])
        .appendInput(.Switch, [.constants.u32Constant(0), entry])

        .targets.clear()
        var label = entry
        var from  = 0_u32
        for var at = 0_u32; at < count; at += words[at] >> 16
        {
            switch cast(SpvOp, words[at] & 0xFFFF)
            {
            case .Label:
                label = base + words[at + 1]

            case .Return, .ReturnValue:
                .copyRenamed(words + from, at - from, base)
                .appendInput(.Branch, [merge])
                from = at + (words[at] >> 16)
                if from - at == 2
                {
                    .targets.add(shifted(words[at + 1], base))
                    .targets.add(label)
                }

            default:
                break
            }
        }

        .copyRenamed(words + from, count - from, base)
        .appendInput(.Label, [merge])
        site.tail = merge
        if .targets.count
        {
            let phi = .input.emplaceAddress(cast(u32, 3 + .targets.count))
            phi[0] = (cast(u32, 3 + .targets.count) << 16) | cast(u32, SpvOp.Phi)
            phi[1] = call[1]
            phi[2] = call[2]
            Memory.copy(phi + 3, .targets.storage(), .targets.count * #sizeof(u32))
        }
    }

    private mtd appendInput(op: SpvOp, operands: [..] const u32)
    {
        let at = .input.emplaceAddress(cast(u32, 1 + operands.count))
        at[0] = (cast(u32, 1 + operands.count) << 16) | cast(u32, op)
        Memory.copy(at + 1, operands.buffer, operands.count * #sizeof(u32))
    }

    // Adds the variables of a callee. A call initializes them each time it runs.
    private mtd inlineVariables(callee: *const FunctionIr, base: u32)
    {
        let words = callee.variables.words.storage()
        for var at = 0_u32; at < callee.variables.words.count; at += words[at] >> 16
        {
            let id = base + words[at + 2]
            .code.variables.add(.Variable, words[at + 1], id, words[at + 3])
            if words[at] >> 16 > 4
            {
                .appendInput(.Store, [id, words[at + 4]])
            }
        }
    }

    // Appends `count` words of a callee with its ids shifted by `base`.
    private mtd copyRenamed(words: [*] const u32, count, base: u32)
    {
        let first = cast(u32, .input.count)
        .copyWords(words, count)
        let copy = .input.storage() + first
        for var at = 0_u32; at < count; at += copy[at] >> 16
        {
            let instruction = copy + at
            let result      = resultWord(instruction[0] & 0xFFFF)
            if result
            {
                instruction[result] += base
            }

            visitOperands(instruction, #code(place) {
                instruction[place] = shifted(instruction[place], base)
            })

            if instruction[0] & 0xFFFF == cast(u32, SpvOp.Switch)
            {
                shiftSwitch(instruction, base)
            }
        }
    }
}

// Returns the id of a callee in its caller.
#[Swag.Inline]
private func shifted(id: Ref, base: u32)->Ref => isLocal(id) ? id + base : id

// Shifts the labels of the cases of an `OpSwitch`, each after its literal.
private func shiftSwitch(instruction: [*] u32, base: u32)
{
    for var at = 4_u32; at < instruction[0] >> 16; at += 2
    {
        instruction[at] += base
    }
}
