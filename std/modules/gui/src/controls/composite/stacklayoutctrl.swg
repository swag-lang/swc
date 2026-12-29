#global #[Swag.StrictSafety]
#global public

using Core

// Selects the direction and distribution policy of a stack layout.
enum StackLayoutMode
{
    Top                  // Stacks vertically from top to bottom.
    Bottom               // Stacks vertically from bottom to top.
    Left                 // Stacks horizontally from left to right.
    Right                // Stacks horizontally from right to left.
    HorizontalCenter     // Centers a left-to-right stack horizontally.
    Center               // Centers a left-to-right stack on both axes.
    VerticalCenter       // Centers a top-to-bottom stack vertically.
    HorizontalFit        // Divides horizontal space evenly between children.
    VerticalFit          // Divides vertical space evenly between children.
    HorizontalEnd        // Aligns a left-to-right stack to the trailing edge.
}

// Arranges visible children as a one-dimensional stack.
struct StackLayoutCtrl
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        mode:         StackLayoutMode = Top     // Direction and distribution policy.
        spacing:      f32 = 5     // Gap between adjacent children.
        fitToContent: bool        // Whether the control resizes along the stacking axis to its content.
    }
}

impl IWnd for StackLayoutCtrl
{
    mtd impl onLayout()
    {
        .computeLayout()
    }

    mtd impl onResizeEvent(evt: *ResizeEvent)
    {
        .computeLayout()
        .wnd.IWnd.onResizeEvent(evt)
    }

    // Reports the room the stacked children need, spacing, margins and padding included.
    //
    // This is what lets a docked band be as tall as what it holds instead of carrying a
    // height written by hand: give the stack no size on its stacking axis and the layout
    // pass asks it here. A distributing mode fills whatever it is given, so it answers
    // for its content all the same and the container decides.
    mtd impl measureContent(available: Math.Point)->Math.Point
    {
        let padding    = .padding
        let horizontal = .isHorizontal()

        var childAvailable: Math.Point
        if horizontal
        {
            childAvailable.y = Math.max(available.y - padding.y - padding.w, 0)
        }
        else
        {
            childAvailable.x = Math.max(available.x - padding.x - padding.z, 0)
        }

        var main, cross: f32
        var count:       u64
        for c in .children
        {
            if not c.isLocallyVisible()
            {
                continue
            }

            let margin = c.layoutMargin()
            let hint   = c.measure(childAvailable)
            main  += .preferredMain(hint) + .mainMargin(margin)
            cross = Math.max(cross, .preferredCross(hint) + .crossMargin(margin))
            count += 1
        }

        if not count
        {
            return {}
        }

        main += cast(f32, (count - 1)) * .spacing

        var result: #returntype
        if horizontal
        {
            result.x = main + padding.x + padding.z
            result.y = cross + padding.y + padding.w
        }
        else
        {
            result.x = cross + padding.x + padding.z
            result.y = main + padding.y + padding.w
        }

        return result
    }
}

private impl StackLayoutCtrl
{
    mtd isHorizontal()->bool
    {
        switch .mode
        {
        case .Left, .Right, .HorizontalEnd, .HorizontalCenter, .Center, .HorizontalFit: return true
        case .Top, .Bottom, .VerticalCenter, .VerticalFit: break
        }

        return false
    }

    mtd isReverse()->bool => .mode == .Bottom or .mode == .Right

    mtd isCenteringMain()->bool => .mode == .HorizontalCenter or .mode == .Center or .mode == .VerticalCenter

    mtd isEndingMain()->bool => .mode == .HorizontalEnd

    mtd isFitMain()->bool => .mode == .HorizontalFit or .mode == .VerticalFit

    mtd mainFromPoint(pt: Math.Point)->f32 => .isHorizontal() ? pt.x : pt.y

    mtd crossFromPoint(pt: Math.Point)->f32 => .isHorizontal() ? pt.y : pt.x

    mtd mainFromRect(rect: Math.Rectangle)->f32 => .isHorizontal() ? rect.width : rect.height

    mtd crossFromRect(rect: Math.Rectangle)->f32 => .isHorizontal() ? rect.height : rect.width

    mtd mainMargin(margin: Math.Vector4)->f32 => .isHorizontal() ? margin.x + margin.z : margin.y + margin.w

    mtd crossMargin(margin: Math.Vector4)->f32 => .isHorizontal() ? margin.y + margin.w : margin.x + margin.z

    mtd startMargin(margin: Math.Vector4)->f32 => .isHorizontal() ? margin.x : margin.y

    mtd endMargin(margin: Math.Vector4)->f32 => .isHorizontal() ? margin.z : margin.w

    mtd crossStartMargin(margin: Math.Vector4)->f32 => .isHorizontal() ? margin.y : margin.x

    mtd crossEndMargin(margin: Math.Vector4)->f32 => .isHorizontal() ? margin.w : margin.z

    mtd mainPolicy(wnd: *Wnd)->SizePolicy => .isHorizontal() ? wnd.layoutSpec.policyX : wnd.layoutSpec.policyY

    mtd crossPolicy(wnd: *Wnd)->SizePolicy => .isHorizontal() ? wnd.layoutSpec.policyY : wnd.layoutSpec.policyX

    mtd mainWeight(wnd: *Wnd)->f32 => Math.max(.isHorizontal() ? wnd.layoutSpec.weightX : wnd.layoutSpec.weightY, 0)

    mtd canShrinkMain(wnd: *Wnd)->bool
    {
        let pol = .mainPolicy(wnd)
        return pol == SizePolicy.Expand
    }

    mtd setRectMain(rect: *Math.Rectangle, pos, size: f32)
    {
        if .isHorizontal()
        {
            rect.x     = pos
            rect.width = size
        }
        else
        {
            rect.y      = pos
            rect.height = size
        }
    }

    mtd setRectCross(rect: *Math.Rectangle, pos, size: f32)
    {
        if .isHorizontal()
        {
            rect.y      = pos
            rect.height = size
        }
        else
        {
            rect.x     = pos
            rect.width = size
        }
    }

    mtd preferredMain(hint: SizeHint)->f32  => .mainFromPoint(hint.preferred)
    mtd minimumMain(hint: SizeHint)->f32    => .mainFromPoint(hint.min)
    mtd maximumMain(hint: SizeHint)->f32    => .mainFromPoint(hint.max)
    mtd preferredCross(hint: SizeHint)->f32 => .crossFromPoint(hint.preferred)
    mtd minimumCross(hint: SizeHint)->f32   => .crossFromPoint(hint.min)
    mtd maximumCross(hint: SizeHint)->f32   => .crossFromPoint(hint.max)

    mtd arrangeLinear()
    {
        let client         = .paddedClientRect()
        let availableMain  = .mainFromRect(client)
        let availableCross = .crossFromRect(client)

        var visible:  Array!{*Wnd}
        var hints:    Array!{SizeHint}
        var oldSizes: Array!{Math.Point}
        for c in .children
        {
            if not c.isLocallyVisible()
            {
                continue
            }

            visible.add(c)
            hints.add(c.measure(Math.Point{client.width, client.height}))
            oldSizes.add(Math.Point{c.position.width, c.position.height})
        }

        // A stack that fits its content and has nothing left to show shrinks to its padding, or
        // it would keep the room of the children it held before.
        if visible.isEmpty()
        {
            if .fitToContent
            {
                if .isHorizontal()
                {
                    .position.width  = .padding.x + .padding.z
                    .preferredSize.x = .position.width
                }
                else
                {
                    .position.height = .padding.y + .padding.w
                    .preferredSize.y = .position.height
                }
            }

            return
        }

        let count        = cast(f32, visible.count)
        let spacingTotal = cast(f32, (visible.count - 1)) * .spacing

        var totalPreferred = spacingTotal
        var totalMinimum   = spacingTotal
        var totalMargins   = 0_f32
        var totalWeight    = 0_f32
        var shrinkPool     = 0_f32
        for c, idx in visible
        {
            let margin     = c.layoutMargin()
            let marginMain = .mainMargin(margin)
            totalMargins   += marginMain
            totalPreferred += .preferredMain(hints[idx]) + marginMain
            totalMinimum   += .minimumMain(hints[idx]) + marginMain
            if .canShrinkMain(c)
            {
                shrinkPool += Math.max(.preferredMain(hints[idx]) - .minimumMain(hints[idx]), 0)
            }

            let pol = .mainPolicy(c)
            if pol == SizePolicy.Expand or .isFitMain()
            {
                var itemWeight = 1_f32
                if not .isFitMain()
                {
                    itemWeight = .mainWeight(c)
                }

                totalWeight += itemWeight
            }
        }

        var extra    = 0_f32
        var shortage = 0_f32
        if .isFitMain()
        {
            totalWeight    = count
            extra          = Math.max(availableMain - totalMinimum, 0)
            totalPreferred = totalMinimum
        }
        else if .fitToContent
        {
            shortage = 0
        }
        else if availableMain >= totalPreferred
        {
            extra = availableMain - totalPreferred
        }
        else
        {
            shortage = totalPreferred - availableMain
        }

        // A shared fit size is the water level: children clamped by a minimum or maximum leave
        // their unused space for the remaining children instead of making the row overflow or
        // leave a gap when the other children can still grow.
        var fitSize: f32
        if .isFitMain()
        {
            let availableForItems = Math.max(availableMain - spacingTotal - totalMargins, 0)
            var low  = 0_f32
            var high = availableForItems
            for iteration in 0 until 32
            {
                discard iteration
                let level = (low + high) * 0.5
                var used: f32
                for hint in hints
                {
                    used += Math.clamp(level, .minimumMain(hint), .maximumMain(hint))
                }

                if used < availableForItems
                {
                    low = level
                }
                else
                {
                    high = level
                }
            }

            fitSize = (low + high) * 0.5
        }

        var cursor: f32
        if .isReverse()
        {
            cursor = .isHorizontal() ? client.right() : client.bottom()
        }
        else if .isEndingMain()
        {
            cursor = client.x + Math.max(availableMain - totalPreferred, 0)
        }
        else if .isCenteringMain()
        {
            cursor = (.isHorizontal() ? client.x : client.y) + Math.max(availableMain - totalPreferred, 0) * 0.5
        }
        else
        {
            cursor = .isHorizontal() ? client.x : client.y
        }

        var contentEnd = 0_f32
        for idxLoop in visible.count
        {
            let idx    = idxLoop
            let c      = visible[idx]
            let hint   = hints[idx]
            let margin = c.layoutMargin()

            var mainSize = .preferredMain(hint)
            if .isFitMain()
            {
                mainSize = fitSize
            }
            else if extra > 0 and totalWeight > 0
            {
                let pol = .mainPolicy(c)
                if pol == SizePolicy.Expand
                {
                    let w = .mainWeight(c)
                    mainSize += extra * w / totalWeight
                }
            }
            else if shortage > 0 and shrinkPool > 0
            {
                if .canShrinkMain(c)
                {
                    let shrink = .preferredMain(hint) - .minimumMain(hint)
                    mainSize -= shortage * shrink / shrinkPool
                }
            }

            mainSize = Math.clamp(mainSize, .minimumMain(hint), .maximumMain(hint))

            var crossSize: f32
            let crossAvailable = Math.max(availableCross - .crossMargin(margin), 0)
            let polCross       = .crossPolicy(c)
            let align          = .isHorizontal() ? c.layoutSpec.alignY : c.layoutSpec.alignX
            if (not .isCenteringMain() and align == LayoutAlign.Stretch) or polCross == SizePolicy.Expand
            {
                crossSize = crossAvailable
            }
            else
            {
                crossSize = .preferredCross(hint)
            }

            crossSize = Math.clamp(crossSize, .minimumCross(hint), .maximumCross(hint))

            var mainPos: f32
            if .isReverse()
            {
                cursor  -= .endMargin(margin) + mainSize
                mainPos = cursor
                cursor  -= .startMargin(margin) + .spacing
            }
            else
            {
                mainPos = cursor + .startMargin(margin)
                cursor  += .startMargin(margin) + mainSize + .endMargin(margin) + .spacing
            }

            // Only [[StackLayoutMode.Center]] centers the axis it does not stack along; the two
            // one-axis modes are named for the axis they center and leave the other alone. Listed
            // here, `VerticalCenter` centered its children horizontally as well, and a stacked
            // heading and paragraph — each hugging its own text — then read on two different left
            // edges, which is what made the about box look set on nothing.
            let crossBase = .isHorizontal() ? client.y : client.x
            var crossPos  = crossBase + .crossStartMargin(margin)
            if .mode == .Center or align == LayoutAlign.Center
            {
                crossPos = crossBase + (availableCross - crossSize) * 0.5
            }
            else if align == LayoutAlign.End
            {
                crossPos = crossBase + availableCross - .crossEndMargin(margin) - crossSize
            }

            var rect: Math.Rectangle
            .setRectMain(ref rect, Math.round(mainPos), Math.round(mainSize))
            .setRectCross(ref rect, Math.round(crossPos), Math.round(crossSize))
            c.arrange(rect)
            c.applyLayout(oldSizes[idx])
            let actualMainSize = .mainFromRect(c.position)
            let mainDelta      = actualMainSize - mainSize
            if mainDelta != 0
            {
                if .isReverse()
                {
                    var pos = c.position
                    if .isHorizontal()
                    {
                        pos.x -= mainDelta
                    }
                    else
                    {
                        pos.y -= mainDelta
                    }

                    c.setPosition(pos, false)
                    cursor -= mainDelta
                }
                else
                {
                    cursor += mainDelta
                }
            }

            if .isHorizontal()
            {
                contentEnd = Math.max(contentEnd, c.position.right() + margin.z + .padding.z)
            }
            else
            {
                contentEnd = Math.max(contentEnd, c.position.bottom() + margin.w + .padding.w)
            }
        }

        if .fitToContent
        {
            if .isHorizontal()
            {
                .position.width  = contentEnd
                .preferredSize.x = contentEnd
            }
            else
            {
                .position.height = contentEnd
                .preferredSize.y = contentEnd
            }
        }
    }
}

impl StackLayoutCtrl
{
    // Creates an empty stack using `mode`.
    func create(parent: *Wnd, mode: StackLayoutMode = .Top, position: Math.Rectangle = {})->*StackLayoutCtrl
        where ends parent.children
        where result keeps parent
    {
        let res = Wnd.create!{StackLayoutCtrl}(parent, position)
        res.mode = mode
        return res
    }

    // Recomputes the arrangement of all visible children.
    mtd computeLayout()
    {
        .arrangeLinear()
    }

    // Recomputes the arrangement after a parent layout pass.
    mtd applyLayout()
    {
        .computeLayout()
    }

    // Recomputes the arrangement after a parent resize.
    mtd applyLayout(_: Math.Point)
    {
        .computeLayout()
    }
}
