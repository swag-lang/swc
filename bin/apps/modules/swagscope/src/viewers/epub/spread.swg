#global internal
#global namespace Viewers.Epub

using Core

// One logical page or a physical left/right pair in a planned fixed-layout spread.
struct PlannedSpread
{
    left:      u64 = Swag.U64.Max
    right:     u64 = Swag.U64.Max
    single:    u64 = Swag.U64.Max
    singleSide: PageSpreadSide = .Auto
    centered:  bool
}

private func spreadSide(side: PageSpreadSide, firstSide: PageSpreadSide)->PageSpreadSide =>
    side == .Auto ? firstSide : side

// Converts package and spine hints into physical pairs without changing logical spine order.
func planSpreads(chapters: [..] const Chapter, direction: PageProgressionDirection,
                 preference: RenditionSpread, landscapeViewport: bool)->Array!{PlannedSpread}
{
    var spreadsAllowed: bool
    switch preference
    {
    case .None:      spreadsAllowed = false
    case .Landscape: spreadsAllowed = landscapeViewport
    case .Portrait:  spreadsAllowed = not landscapeViewport
    case .Auto:      spreadsAllowed = landscapeViewport
    }
    let firstSide = direction == .RightToLeft ? PageSpreadSide.Left : PageSpreadSide.Right
    let secondSide = firstSide == .Left ? PageSpreadSide.Right : PageSpreadSide.Left

    var result: Array!{PlannedSpread}
    var pending = Swag.U64.Max
    var pendingSide = PageSpreadSide.Auto
    for chapter, index in chapters
    {
        let side = chapter.pageSpreadSide
        if not spreadsAllowed or chapter.renditionLayout != .PrePaginated or side == .Center
        {
            if pending != Swag.U64.Max
            {
                result.add(PlannedSpread{single: pending, singleSide: spreadSide(pendingSide, firstSide)})
                pending = Swag.U64.Max
                pendingSide = .Auto
            }

            result.add(PlannedSpread{single: index, singleSide: side})
            continue
        }

        if pending != Swag.U64.Max
        {
            if (pendingSide == .Auto or pendingSide == firstSide) and
               (side == .Auto or side == secondSide)
            {
                var pair: PlannedSpread
                if firstSide == .Left
                {
                    pair.left = pending
                    pair.right = index
                }
                else
                {
                    pair.left = index
                    pair.right = pending
                }

                result.add(#move pair)
                pending = Swag.U64.Max
                pendingSide = .Auto
                continue
            }

            result.add(PlannedSpread{single: pending, singleSide: spreadSide(pendingSide, firstSide)})
            pending = Swag.U64.Max
            pendingSide = .Auto
        }

        if side == .Auto or side == firstSide
        {
            pending = index
            pendingSide = side
        }
        else
        {
            result.add(PlannedSpread{single: index, singleSide: side})
        }
    }

    if pending != Swag.U64.Max
    {
        result.add(PlannedSpread{single: pending, singleSide: spreadSide(pendingSide, firstSide)})
    }

    return result
}
