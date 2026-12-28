#global internal
#global namespace Viewers.Picture

using Core, Gui

private const ImageNode = Accessibility.NodeId{.Graphic, 0}

// The array positions are the stable virtual action keys. The Lens owns the names, shortcuts,
// applicability and callbacks, including the changing play/pause label.
private const ImageCommands: [23] string = [
    "scope.image.tipFit",
    "scope.image.zoomIn",
    "scope.image.zoomOut",
    "scope.viewer.zoomReset",
    "scope.image.panLeft",
    "scope.image.panRight",
    "scope.image.panUp",
    "scope.image.panDown",
    "scope.image.rotateCounterClockwise",
    "scope.image.rotateClockwise",
    "scope.image.mirrorHorizontal",
    "scope.image.mirrorVertical",
    "scope.image.resetTransform",
    "scope.image.previousPage",
    "scope.image.nextPage",
    "scope.image.playPause",
    "scope.image.copyImage",
    PictureCommands.Histogram,
    PictureCommands.Clipping,
    PictureCommands.FitWidth,
    PictureCommands.FitHeight,
    PictureCommands.Smooth,
    PictureCommands.PixelGrid]

impl Panel
{
    mtd describePanActions(entries: *Viewer.LensEntries)
    {
        let local = texts()
        const directions: [4] struct {delta: Math.Point, id: WndId, key: Input.Key, icon: ThemeIcons} = [
            {{-1, 0}, "scope.image.panLeft",  .Left,  .ChevronLeft},
            {{1, 0},  "scope.image.panRight", .Right, .ChevronRight},
            {{0, -1}, "scope.image.panUp",    .Up,    .ChevronUp},
            {{0, 1},  "scope.image.panDown",  .Down,  .ChevronDown}]
        let titles = [local.ui_PanLeft, local.ui_PanRight, local.ui_PanUp, local.ui_PanDown]
        for title, index in titles
        {
            let direction = directions[index]
            let delta     = direction.delta
            entries.add(title,
                        direction.icon,
                        func|view = me, delta|() { view.panPicture(delta) },
                        disabled: .picturePanTarget(delta) == .imageView.panOffset,
                        defaultKey: {modifiers: .Shift, key: direction.key},
                        bindId: direction.id)
        }
    }
}

private impl Panel
{
    mtd imageCommandResults()->Lens.Results
    {
        var result: #returntype
        var entries = Viewer.LensEntries.create(ref result, texts().ui_Image, .theme())
        .describeLens(ref entries)
        return result
    }

    mtd imageCommandControl(id: string)->maybe *Wnd
    {
        switch id
        {
        case "scope.image.previousPage": return .frameSteps.previousButton
        case "scope.image.nextPage":     return .frameSteps.nextButton
        case "scope.image.playPause":    return .playButton
        }

        return null
    }
}

impl Accessibility.ISource for Panel
{
    mtd impl snapshot()->Array!{Accessibility.Node}
    {
        var result: #returntype
        let viewport = .imageView.paddedClientRect()
        let content  = .imageView.contentRect()
        if content.isEmpty()
        {
            return result
        }

        let name  = Path.fileName(.load.fileName) orelse texts().ui_Image
        var image = Accessibility.Node{id: ImageNode, parent: ImageNode, name: name, value: .details,
                                       bounds: .imageView.localToSurface(Math.Rectangle.intersect(viewport, content))}
        if .hasFocus()
        {
            image.state |= .Focused
        }

        if .isEnabled()
        {
            image.actions = .Focus
        }

        let movie = ref .imageView.movie
        if movie.frameCount > 1
        {
            if let frame = movie.frameInfo()
            {
                image.value = Format.toString("% × % px", frame.width, frame.height)
            }

            let label = movie.isAnimated() ? texts().ui_Frame : texts().ui_ItemPage
            image.value += Format.toString(" · % %", label, Viewer.pageText(cast(u64, movie.frameIndex), cast(u64, movie.frameCount)))
        }

        result.add(#move image)
        var commands = .imageCommandResults()
        for section in commands.sections where section
        {
            for ref command in section.entries
            {
                let index = Slice.findLinear(ImageCommands, command.bindId.toString())
                if index == Swag.U64.Max
                {
                    continue
                }

                var node = Accessibility.Node{id: {.Button, index}, parent: ImageNode, name: command.title,
                                              value: command.detail, state: .Offscreen}
                if let control = .imageCommandControl(command.bindId)
                {
                    if control.isVisible()
                    {
                        node.bounds = control.localToSurface(control.clientRect())
                        node.state  = .None
                    }
                }

                if command.checked
                {
                    node.state |= .Selected
                }

                if command.disabled or not .isEnabled()
                {
                    node.state |= .Unavailable
                }
                else if command.run
                {
                    node.actions = .Invoke
                }

                result.add(#move node)
            }
        }

        return result
    }

    mtd impl perform(id: Accessibility.NodeId, action: Accessibility.Action)->bool
    {
        if .isPendingDestroy or
           not .isVisible() or
           not .isEnabled() or
           .imageView.contentRect().isEmpty()
        {
            return false
        }

        if id == ImageNode and action == .Focus
        {
            .setFocus()
            return .hasFocus()
        }

        if id.role != .Button or id.address >= ImageCommands.count or action != .Invoke
        {
            return false
        }

        let binding  = ImageCommands[id.address]
        var commands = .imageCommandResults()
        for section in commands.sections where section
        {
            for ref command in section.entries where command.bindId == binding and not command.disabled
            {
                if let run = command.run
                {
                    run()
                    return true
                }
            }
        }

        return false
    }
}
