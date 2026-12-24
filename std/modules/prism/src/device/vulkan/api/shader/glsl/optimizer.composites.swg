#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Simplification of the instructions that build and take composites apart.
//
// Each method receives an instruction whose operands are final. It returns the value that
// stands for the result, or [[NoRef]] after it left the instruction in its simplest form.
impl Optimizer
{
    // Rewrites an instruction in place as `op` with `operands`, for the same result.
    mtd become(work: [*] u32, op: SpvOp, operands: [..] const u32)
    {
        work[0] = (cast(u32, 3 + operands.count) << 16) | cast(u32, op)
        for operand, index in operands
        {
            work[3 + index] = operand
        }
    }

    // Removes `count` words before the word `at`.
    private func removeWords(work: [*] u32, at, count: u32)
    {
        let total = work[0] >> 16
        for index in at until total
        {
            work[index - count] = work[index]
        }

        work[0] -= count << 16
    }

    mtd simplifyExtract(work: [*] u32)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        const FirstIndex = 4_u32
        for
        {
            let source = work[3]
            let count  = work[0] >> 16
            if count == FirstIndex
            {
                return source
            }

            if isConstant(source)
            {
                let constant = .constants.get(source)
                switch constant.kind
                {
                case .Null:
                    return .constants.zero(work[1])

                case .Undefined:
                    return .constants.undefined(work[1])

                case .Composite, .SpecComposite:
                    if work[FirstIndex] >= constant.count
                    {
                        return NoRef
                    }

                    work[3] = .constants.part(source, work[FirstIndex])
                    removeWords(work, FirstIndex + 1, 1)
                    continue

                default:
                    return NoRef
                }
            }

            let words = .definition(source)
            switch cast(SpvOp, words[0] & 0xFFFF)
            {
            case .CompositeConstruct:
                var index = work[FirstIndex]
                let part  = .constructPart(words, ref index)
                work[3] = part
                if .types.get(words[1]).kind == .Vector and .types.get(.typeOf(part)).kind == .Vector
                {
                    work[FirstIndex] = index
                }
                else
                {
                    removeWords(work, FirstIndex + 1, 1)
                }

            case .CompositeInsert:
                const FirstInserted = 5_u32
                let inserted = (words[0] >> 16) - FirstInserted
                let taken    = count - FirstIndex
                var common   = 0_u32
                while common < inserted and
                      common < taken and
                      words[FirstInserted + common] == work[FirstIndex + common]
                {
                    common += 1
                }

                if common == inserted
                {
                    work[3] = words[3]
                    removeWords(work, FirstIndex + common, common)
                }
                else if common == taken
                {
                    return NoRef
                }
                else
                {
                    work[3] = words[4]
                }

            case .CompositeExtract:
                let outer = (words[0] >> 16) - FirstIndex
                if count + outer > MaxExtractWords
                {
                    return NoRef
                }

                var index = count
                while index > FirstIndex
                {
                    index -= 1
                    work[index + outer] = work[index]
                }

                for level in outer
                {
                    work[FirstIndex + level] = words[FirstIndex + level]
                }

                work[3] = words[3]
                work[0] += outer << 16

            case .VectorShuffle:
                const FirstLiteral = 5_u32
                let literal   = words[FirstLiteral + work[FirstIndex]]
                let firstRows = cast(u32, .types.get(.typeOf(words[3])).rows)
                if literal == Swag.U32.Max
                {
                    return .constants.undefined(work[1])
                }

                work[3] = literal < firstRows ? words[3] : words[4]
                work[FirstIndex] = literal < firstRows ? literal : literal - firstRows

            case .CopyLogical:
                return .extractCopied(work, words[3])

            default:
                return NoRef
            }
        }
    }

    // An extraction keeps the size of the buffer of [[Optimizer.emit]].
    private const MaxExtractWords = 16_u32

    // Returns the operand of `OpCompositeConstruct` that holds element `index`, which becomes the
    // place in this operand.
    private mtd const constructPart(construct: [*] const u32, index: *u32)->Ref
    {
        if .types.get(construct[1]).kind != .Vector
        {
            return construct[3 + deref index]
        }

        var at = 3_u32
        for
        {
            let rows = cast(u32, .types.get(.typeOf(construct[at])).rows)
            if deref index < rows
            {
                return construct[at]
            }

            deref index -= rows
            at += 1
        }
    }

    // Takes the member of a copy from its source. The two have the same members, whose types
    // differ when they are composites with a memory layout.
    private mtd extractCopied(work: [*] u32, source: Ref)->Ref
    {
        var type = .typeOf(source)
        for at in 4_u32 until work[0] >> 16
        {
            let kind = .types.get(type)
            type = kind.kind == .Struct ? .types.member(type, work[at]).type : kind.element
        }

        if type == work[1]
        {
            work[3] = source
            return .simplifyExtract(work)
        }

        var words: [MaxExtractWords] u32
        for at in work[0] >> 16
        {
            words[at] = work[at]
        }

        words[1] = type
        words[2] = .newId()
        words[3] = source
        return .emit(.CopyLogical, work[1], [.commit(words)])
    }

    mtd simplifyConstruct(work: [*] u32)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        const First = 3_u32
        let count = work[0] >> 16
        let type  = .types.get(work[1])

        // A composite of constants is a constant.
        var constants  = 0_u32
        var undefineds = 0_u32
        for at in First until count where isConstant(work[at])
        {
            switch .constants.get(work[at]).kind
            {
            case .Undefined:
                constants  += 1
                undefineds += 1

            case .Scalar, .Composite, .Null:
                constants += 1

            default:
                break
            }
        }

        if undefineds == count - First
        {
            return .constants.undefined(work[1])
        }

        if constants == count - First and (type.kind != .Vector or count - First == type.rows)
        {
            return .constants.composite(work[1], Swag.makeSlice(work + First, count - First))
        }

        if type.kind == .Vector
        {
            return .simplifyVector(work)
        }

        // The members of a value, in their order, are this value.
        var source = NoRef
        for at in First until count
        {
            let part = .definition(work[at])
            if part[0] != ((5_u32 << 16) | cast(u32, SpvOp.CompositeExtract)) or part[4] != at - First
            {
                return NoRef
            }

            if at == First
            {
                source = part[3]
            }
            else if part[3] != source
            {
                return NoRef
            }
        }

        return source != NoRef and .typeOf(source) == work[1] ? source : NoRef
    }

    // A vector whose components come from one or two others is a shuffle of them.
    private mtd simplifyVector(work: [*] u32)->Ref
    {
        const First = 3_u32
        let count = work[0] >> 16
        if count - First != .types.get(work[1]).rows
        {
            return NoRef
        }

        var sources: [2] Ref = [NoRef, NoRef]
        var indices: [4] u32
        var sizes:   [2] u32
        for at in First until count
        {
            let part = .definition(work[at])
            if part[0] != ((5_u32 << 16) | cast(u32, SpvOp.CompositeExtract))
            {
                return NoRef
            }

            let source = part[3]
            let which  = sources[0] == NoRef or sources[0] == source ? 0_u32 : 1_u32
            if sources[which] == NoRef
            {
                let type = .types.get(.typeOf(source))
                if type.kind != .Vector
                {
                    return NoRef
                }

                sources[which] = source
                sizes[which]   = type.rows
            }
            else if sources[which] != source
            {
                return NoRef
            }

            indices[at - First] = part[4] + (which ? sizes[0] : 0)
        }

        work[0] = ((count + 2) << 16) | cast(u32, SpvOp.VectorShuffle)
        work[3] = sources[0]
        work[4] = sources[1] == NoRef ? sources[0] : sources[1]
        for index in count - First
        {
            work[5 + index] = indices[index]
        }

        return .simplifyShuffle(work)
    }

    mtd simplifyShuffle(work: [*] u32)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        const First = 5_u32
        let count = work[0] >> 16
        let rows  = count - First
        for
        {
            let firstRows = cast(u32, .types.get(.typeOf(work[3])).rows)
            var identity  = .typeOf(work[3]) == work[1]
            var usesFirst, usesSecond = false
            for index in rows
            {
                let literal = work[First + index]
                identity = identity and literal == index
                if literal < firstRows
                {
                    usesFirst = true
                }
                else if literal != Swag.U32.Max
                {
                    usesSecond = true
                }
            }

            if identity
            {
                return work[3]
            }

            // Name one vector twice when the other is not used.
            if not usesFirst
            {
                if not usesSecond
                {
                    return .constants.undefined(work[1])
                }

                for index in rows where work[First + index] != Swag.U32.Max
                {
                    work[First + index] -= firstRows
                }

                work[3] = work[4]
                continue
            }

            if not usesSecond
            {
                work[4] = work[3]
            }

            if work[3] != work[4]
            {
                return .shuffleConstants(work, rows)
            }

            // One source: look through what built it.
            let words = .definition(work[3])
            switch cast(SpvOp, words[0] & 0xFFFF)
            {
            case .VectorShuffle:
                work[3] = words[3]
                work[4] = words[4]
                for index in rows where work[First + index] != Swag.U32.Max
                {
                    work[First + index] = words[First + work[First + index] % firstRows]
                }

            case .CompositeConstruct:
                if (words[0] >> 16) - 3 != firstRows
                {
                    return NoRef
                }

                var parts: [4] Ref
                for index in rows
                {
                    if work[First + index] == Swag.U32.Max
                    {
                        return NoRef
                    }

                    parts[index] = words[3 + work[First + index] % firstRows]
                }

                // The scalars of a construct of extractions would come back here.
                .become(work, .CompositeConstruct, parts[0 until rows])
                return .simplifyConstruct(work)

            default:
                return .shuffleConstants(work, rows)
            }
        }
    }

    private mtd shuffleConstants(work: [*] u32, rows: u32)->Ref
    {
        const First = 5_u32
        if not isConstant(work[3]) or not isConstant(work[4])
        {
            return NoRef
        }

        let element   = .types.get(work[1]).element
        let firstRows = cast(u32, .types.get(.typeOf(work[3])).rows)
        var parts: [4] Ref
        for index in rows
        {
            let literal = work[First + index]
            if literal == Swag.U32.Max
            {
                parts[index] = .constants.undefined(element)
            }
            else if literal < firstRows
            {
                parts[index] = .constantPart(work[3], literal)
            }
            else
            {
                parts[index] = .constantPart(work[4], literal - firstRows)
            }

            if parts[index] == NoRef
            {
                return NoRef
            }
        }

        return .constants.composite(work[1], parts[0 until rows])
    }

    // Returns component `index` of a constant vector, or [[NoRef]] when it is not known.
    mtd constantPart(vector: Ref, index: u32)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        let constant = .constants.get(vector)
        let element  = .types.get(constant.type).element
        switch constant.kind
        {
        case .Composite: return .constants.part(vector, index)
        case .Null:      return .constants.zero(element)
        case .Undefined: return .constants.undefined(element)
        default:         return NoRef
        }
    }

    mtd simplifyInsert(work: [*] u32)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        const FirstIndex = 5_u32
        let count = work[0] >> 16
        let type  = .types.get(work[1])

        // Writing back what was read changes nothing.
        let part = .definition(work[3])
        if part[0] & 0xFFFF == cast(u32, SpvOp.CompositeExtract) and
           part[3] == work[4] and
           (part[0] >> 16) + 1 == count
        {
            var same = true
            for index in FirstIndex until count
            {
                same = same and part[index - 1] == work[index]
            }

            if same
            {
                return work[4]
            }
        }

        if count != FirstIndex + 1 or (type.kind != .Vector and type.kind != .Matrix)
        {
            return NoRef
        }

        let size = type.kind == .Vector ? cast(u32, type.rows) : cast(u32, type.columns)
        if work[FirstIndex] >= size
        {
            return NoRef
        }

        // Follow the chain of the insertions this one completes.
        var parts: [4] Ref
        parts[work[FirstIndex]] = work[3]
        var found = 1_u32
        var base  = work[4]
        while found < size
        {
            let words = .definition(base)
            if words[0] != ((6_u32 << 16) | cast(u32, SpvOp.CompositeInsert))
            {
                break
            }

            if parts[words[FirstIndex]] == NoRef
            {
                parts[words[FirstIndex]] = words[3]
                found += 1
            }
            else if base == work[4] and words[FirstIndex] == work[FirstIndex]
            {
                // This insertion hides the previous one.
                work[4] = words[4]
            }

            base = words[4]
        }

        if found < size
        {
            let words = .definition(base)
            for index in size where parts[index] == NoRef
            {
                if words[0] & 0xFFFF == cast(u32, SpvOp.CompositeConstruct) and (words[0] >> 16) - 3 == size
                {
                    parts[index] = words[3 + index]
                }
                else if isConstant(base)
                {
                    parts[index] = .constantPart(base, index)
                }

                if parts[index] == NoRef
                {
                    return NoRef
                }
            }
        }

        .become(work, .CompositeConstruct, parts[0 until size])
        return .simplifyConstruct(work)
    }
}
