//! Format: VP9 reference syntax.
//! Role: Derives the entropy contexts of a block's references from the blocks above and to the left.
//
#global #[Swag.StrictSafety]
#global namespace Vp9
#global internal

#[Swag.Inline]
private func uses(block: *const BlockInfo, reference: s8)->bool
{
    return block.references[0] == reference or block.references[1] == reference
}

// The context of the choice between one and two references.
func compoundContext(above, left: maybe *const BlockInfo, fixedReference: s8)->u32
{
    if above and left
    {
        if above.isCompound() and left.isCompound()
        {
            return 4
        }

        if not above.isCompound() and not left.isCompound()
        {
            return cast(u32, (above.references[0] == fixedReference) != (left.references[0] == fixedReference))
        }

        let single = above.isCompound() ? left : above
        return 2 + cast(u32, single.references[0] == fixedReference or not single.isInter())
    }

    let edge = above orelse left
    if not edge
    {
        return 1
    }

    return edge.isCompound() ? 3 : cast(u32, edge.references[0] == fixedReference)
}

// The context of the varying reference of a compound block, held at `side`.
func compoundReferenceContext(above, left: maybe *const BlockInfo, state: *const FrameState, side: u32)->u32
{
    let second = state.variableReferences[1]

    #[Swag.Inline]
    func variable(block: *const BlockInfo, side: u32)->s8
    {
        return block.references[block.isCompound() ? side : 0]
    }

    if not above or not left
    {
        let edge = above orelse left
        if not edge or not edge.isInter()
        {
            return 2
        }

        return (edge.isCompound() ? 4_u32 : 3_u32) * cast(u32, variable(edge, side) != second)
    }

    if not above.isInter() and not left.isInter()
    {
        return 2
    }

    if not above.isInter() or not left.isInter()
    {
        return 1 + 2 * cast(u32, variable(above.isInter() ? above : left, side) != second)
    }

    let aboveReference = variable(above, side)
    let leftReference  = variable(left, side)
    if aboveReference == leftReference and aboveReference == second
    {
        return 0
    }

    if above.isCompound() and left.isCompound()
    {
        return aboveReference == leftReference ? 4 : 2
    }

    if not above.isCompound() and not left.isCompound()
    {
        let first = state.variableReferences[0]
        let fixedReference = state.fixedReference
        if (aboveReference == fixedReference and leftReference == first) or
           (leftReference == fixedReference and aboveReference == first)
        {
            return 4
        }

        return aboveReference == leftReference ? 3 : 1
    }

    let compound = above.isCompound() ? aboveReference : leftReference
    let single   = above.isCompound() ? leftReference : aboveReference
    if compound == second and single != second
    {
        return 1
    }

    return single == second and compound != second ? 2 : 4
}

// The context of the choice between the last reference and the two others.
func lastReferenceContext(above, left: maybe *const BlockInfo)->u32
{
    let aboveInter = above and above.isInter()
    let leftInter  = left and left.isInter()
    if not aboveInter and not leftInter
    {
        return 2
    }

    if not aboveInter or not leftInter
    {
        let edge = aboveInter ? unwrap above : unwrap left
        return edge.isCompound() ? 1 + cast(u32, uses(edge, LastReference)) : 4 * cast(u32, edge.references[0] == LastReference)
    }

    let aboveLast = uses(unwrap above, LastReference)
    let leftLast  = uses(unwrap left, LastReference)
    if above.isCompound() == left.isCompound()
    {
        return above.isCompound() ? 1 + cast(u32, aboveLast or leftLast) : 2 * cast(u32, aboveLast) + 2 * cast(u32, leftLast)
    }

    let compound = above.isCompound() ? aboveLast : leftLast
    let single   = above.isCompound() ? leftLast : aboveLast
    return cast(u32, compound) + (single ? 3_u32 : 0_u32)
}

// The context of the choice between the golden and the alternate reference.
func goldenReferenceContext(above, left: maybe *const BlockInfo)->u32
{
    if not above or not left
    {
        let edge = above orelse left
        if not edge or
           not edge.isInter() or
           (edge.references[0] == LastReference and not edge.isCompound())
        {
            return 2
        }

        return (edge.isCompound() ? 3_u32 : 4_u32) * cast(u32, uses(edge, GoldenReference))
    }

    if not above.isInter() and not left.isInter()
    {
        return 2
    }

    if not above.isInter() or not left.isInter()
    {
        let edge = above.isInter() ? above : left
        if edge.isCompound()
        {
            return 1 + 2 * cast(u32, uses(edge, GoldenReference))
        }

        return edge.references[0] == LastReference ? 3 : 4 * cast(u32, edge.references[0] == GoldenReference)
    }

    if above.isCompound() and left.isCompound()
    {
        let same = above.references[0] == left.references[0] and above.references[1] == left.references[1]
        return same ? 3 * cast(u32, uses(above, GoldenReference)) : 2
    }

    if above.isCompound() or left.isCompound()
    {
        let compound = cast(u32, uses(above.isCompound() ? above : left, GoldenReference))
        switch above.isCompound() ? left.references[0] : above.references[0]
        {
        case GoldenReference: return 3 + compound
        case AltReference:    return compound
        default: return 1 + 2 * compound
        }
    }

    let first  = above.references[0]
    let second = left.references[0]
    if first == LastReference and second == LastReference
    {
        return 3
    }

    if first == LastReference or second == LastReference
    {
        return 4 * cast(u32, (first == LastReference ? second : first) == GoldenReference)
    }

    return 2 * cast(u32, first == GoldenReference) + 2 * cast(u32, second == GoldenReference)
}
