#global internal
#global namespace Viewers.Picture

using Core, Gui

struct ProbeMoveRequest
{
    #[CommandLine.ArgParams(help: "Pixels to the right, negative to the left, as the picture is shown.")]
    x: s32

    #[CommandLine.ArgParams(help: "Pixels down, negative up, as the picture is shown.")]
    y: s32
}

impl Panel
{
    // Returns the extent of the content as the view lays it out before its own rotation, or zero without content.
    mtd const probeSource()->Math.Point
    {
        let content = .imageView.contentRect()
        let scale   = .imageView.effectiveZoom()
        if content.isEmpty() or scale <= 0
        {
            return {}
        }

        let turned = .imageView.rotationQuarterTurns % 2 != 0
        return {(turned ? content.height : content.width) / scale, (turned ? content.width : content.height) / scale}
    }

    // Returns the size of the pixel grid the probe walks: the decoded samples, or the units of a drawing.
    mtd const probeExtent()->struct { width, height: s32 }
    {
        if let bitmap = .imageView.picture()
        {
            return {width: bitmap.width, height: bitmap.height}
        }

        let source = .probeSource()
        return {width: cast(s32, Math.round(source.x)), height: cast(s32, Math.round(source.y))}
    }

    // Moves the probe by whole pixels as the picture is shown, so rotation and mirroring turn the
    // step with the picture. The probe stops at the edges, and the view follows it. Without a
    // previous reading, the walk starts at the pixel in the middle of the viewport.
    mtd moveProbe(x, y: s32)
    {
        let extent = .probeExtent()
        if extent.width <= 0 or extent.height <= 0
        {
            return
        }

        var px, py: s32
        if .hasProbe
        {
            px = cast(s32, .probed.x)
            py = cast(s32, .probed.y)
        }
        else
        {
            let client = .imageView.paddedClientRect()
            let center = .imageView.pixelAt({client.horzCenter(), client.vertCenter()})
            px = center.inside ? center.x : extent.width / 2
            py = center.inside ? center.y : extent.height / 2
        }

        // Undo the rotation, then the mirror, to turn a step on screen into a step in the picture.
        var dx = x
        var dy = y
        for _ in .imageView.rotationQuarterTurns % 4
        {
            let step = dx
            dx = dy
            dy = -step
        }

        if .imageView.isMirrored
        {
            dx = -dx
        }

        px = Math.clamp(px + Math.clamp(dx, -extent.width, extent.width), 0, extent.width - 1)
        py = Math.clamp(py + Math.clamp(dy, -extent.height, extent.height), 0, extent.height - 1)
        .followProbe(px, py)
        .showProbeReading(.pixelReading(px, py))
    }

    // Pans just enough to bring the whole of a probed pixel inside the viewport.
    mtd followProbe(x, y: s32)
    {
        let extent  = .probeExtent()
        let source  = .probeSource()
        let content = .imageView.contentRect()
        if content.isEmpty()
        {
            return
        }

        let scale  = .imageView.effectiveZoom()
        let across = source.x / cast(f32, extent.width)
        let down   = source.y / cast(f32, extent.height)
        var dx     = (cast(f32, x) + 0.5) * across - source.x * 0.5
        var dy     = (cast(f32, y) + 0.5) * down - source.y * 0.5
        if .imageView.isMirrored
        {
            dx = -dx
        }

        for _ in .imageView.rotationQuarterTurns % 4
        {
            let value = dx
            dx = -dy
            dy = value
        }

        let half   = Math.max(across, down) * scale * 0.5
        let local  = Math.Point{content.horzCenter() + dx * scale, content.vertCenter() + dy * scale}
        let client = .imageView.paddedClientRect()
        var offset = .imageView.panOffset
        if local.x - half < client.x
        {
            offset.x += client.x - local.x + half
        }
        else if local.x + half > client.right()
        {
            offset.x -= local.x + half - client.right()
        }

        if local.y - half < client.y
        {
            offset.y += client.y - local.y + half
        }
        else if local.y + half > client.bottom()
        {
            offset.y -= local.y + half - client.bottom()
        }

        if offset != .imageView.panOffset
        {
            .imageView.setPanOffset(offset)
        }
    }

    mtd moveProbeBy(arguments: [..] const string)
    {
        var request: ProbeMoveRequest
        discard catch Commands.parse(ref request, arguments)
        {
            return
        }

        .moveProbe(request.x, request.y)
    }

    // Puts the coordinates of the probed pixel on the clipboard, with its color and opacity.
    mtd copyProbedReading()
    {
        if .hasProbe
        {
            Clipboard.setString(.pixelReading(cast(s32, .probed.x), cast(s32, .probed.y)))
        }
    }

    mtd describeProbe(entries: *Viewer.LensEntries)
        where entries keeps me
        where entries.invoke keeps me
        where entries.resolved.target keeps me
        where ends any Lens.Results.sections
        where ends any Lens.Section.entries
    {
        let local = texts()
        let empty = .probeExtent().width <= 0
        const steps: [4] struct {x, y: s32, id: WndId, key: Input.Key, icon: ThemeIcons} = [
            {-1, 0, "scope.image.probeLeft",  .Left,  .ChevronLeft},
            {1, 0,  "scope.image.probeRight", .Right, .ChevronRight},
            {0, -1, "scope.image.probeUp",    .Up,    .ChevronUp},
            {0, 1,  "scope.image.probeDown",  .Down,  .ChevronDown}]
        let titles = [local.ui_ProbeLeft, local.ui_ProbeRight, local.ui_ProbeUp, local.ui_ProbeDown]
        for title, index in titles
        {
            let step = steps[index]
            let x    = step.x
            let y    = step.y
            entries.add(title,
                        step.icon,
                        func|view = me, x, y|() { view.moveProbe(x, y) },
                        disabled: empty,
                        defaultKey: {modifiers: .Control, key: step.key},
                        bindId: step.id)
        }

        entries.addArgumentCommand(PictureCommands.MoveProbe,
                                   local.ui_MoveProbe,
                                   .ChevronRight,
                                   func|view = me|(arguments) { view.moveProbeBy(arguments) },
                                   disabled: empty,
                                   list: false,
                                   argumentHelp: "Use x: and y: with a number of pixels, as the picture is shown. Negative values go left and up.",
                                   argumentType: ProbeMoveRequest)
        entries.add(local.ui_CopyProbe,
                    .Copy,
                    func|view = me|() { view.copyProbedReading() },
                    disabled: not .hasProbe,
                    defaultKey: {modifiers: Input.KeyModifiers.Alt | .Shift, key: .C},
                    bindId: PictureCommands.CopyProbe)
    }
}
