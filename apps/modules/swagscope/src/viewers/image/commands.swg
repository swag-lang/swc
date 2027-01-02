#global internal
#global namespace Viewers.Picture

using Core, Gui

struct PictureCommands {}

impl PictureCommands
{
    const RotateLeft       = "scope.image.rotateCounterClockwise"
    const RotateRight      = "scope.image.rotateClockwise"
    const MirrorHorizontal = "scope.image.mirrorHorizontal"
    const MirrorVertical   = "scope.image.mirrorVertical"
    const Reset            = "scope.image.resetTransform"
    const Copy             = "scope.image.copyImage"
    const Fit              = "scope.image.tipFit"
    const FitWidth         = "scope.image.fitWidth"
    const FitHeight        = "scope.image.fitHeight"
    const SetZoom          = "scope.image.setZoom"
    const Smooth           = "scope.image.smoothScaling"
    const PixelGrid        = "scope.image.pixelGrid"

    const Histogram           = "scope.image.histogram"
    const Clipping            = "scope.image.showClipping"
    const SetChannel          = "scope.image.setChannel"
    const ConfigureInspection = "scope.image.configureInspection"
    const ReadHistogram       = "scope.image.readHistogram"
    const MoveProbe           = "scope.image.moveProbe"
    const CopyProbe           = "scope.image.copyProbe"

    const ZoomPresets = ["scope.image.zoom25", "scope.image.zoom50", "scope.image.zoom100", "scope.image.zoom200"]
    const ZoomLevels  = [25_u32, 50, 100, 200]
    const Fits        = [FitWidth, FitHeight]
    const Scaling     = [Smooth, PixelGrid]
    const Inspections = [Histogram, Clipping]
    const Transforms  = [RotateLeft, RotateRight, MirrorHorizontal, MirrorVertical, Reset, Copy]
}

impl IActionUI for PictureCommands
{
    mtd impl accept(cxt: ActionContext)->bool => cxt.id == .Fit or
                                                 Slice.contains(.Transforms, cxt.id) or
                                                 Slice.contains(.ZoomPresets, cxt.id) or
                                                 Slice.contains(.Fits, cxt.id) or
                                                 Slice.contains(.Scaling, cxt.id) or
                                                 Slice.contains(.Inspections, cxt.id)

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let panel  = assume cast(*Panel, cxt.wnd)
        let labels = texts()
        var glyph: ThemeIcons
        switch cxt.id
        {
        case .RotateLeft:
            evt.name = labels.ui_RotateCounterClockwise
            glyph    = .Undo

        case .RotateRight:
            evt.name = labels.ui_RotateClockwise
            glyph    = .Redo

        case .MirrorHorizontal:
            evt.name = labels.ui_MirrorHorizontal
            glyph    = .MirrorHorizontal

        case .MirrorVertical:
            evt.name = labels.ui_MirrorVertical
            glyph    = .MirrorVertical

        case .Reset:
            evt.name = labels.ui_ResetTransform
            glyph    = .Update

        case .Copy:
            evt.name = labels.ui_CopyImage
            glyph    = .Copy
            evt.updatedFields.add(.Hidden)
            evt.hidden = not panel.imageView.hasPicture()

        case .Fit:
            evt.name    = labels.ui_TipFit
            glyph       = .FitView
            evt.checked = panel.imageView.isFitted and panel.imageView.fit == .Whole
            evt.updatedFields.add(.Checked)

        case .FitWidth:
            evt.name    = labels.ui_FitWidth
            glyph       = .FitWidth
            evt.checked = panel.imageView.isFitted and panel.imageView.fit == .Width
            evt.updatedFields.add(.Checked)

        case .FitHeight:
            evt.name    = labels.ui_FitHeight
            glyph       = .FitView
            evt.checked = panel.imageView.isFitted and panel.imageView.fit == .Height
            evt.updatedFields.add(.Checked)

        case .Smooth:
            evt.name    = labels.ui_SmoothScaling
            glyph       = .Filter
            evt.checked = g_Inspection.smooth
            evt.updatedFields.add(.Checked)

        case .PixelGrid:
            evt.name    = labels.ui_PixelGrid
            glyph       = .Grid
            evt.checked = g_Inspection.pixelGrid
            evt.updatedFields.add(.Checked)

        case .Histogram:
            evt.name          = labels.ui_Histogram
            glyph             = .Histogram
            evt.checked       = g_Inspection.histogramOpen
            evt.disabled      = not panel.canAnalyze()
            evt.updatedFields |= .Checked | .Disabled

        case .Clipping:
            evt.name          = labels.ui_ShowClipping
            glyph             = .Warning
            evt.checked       = panel.analysis.markClipping
            evt.disabled      = not panel.canAnalyze()
            evt.updatedFields |= .Checked | .Disabled

        default:
            for id, index in ZoomPresets where id == cxt.id
            {
                let percent = ZoomLevels[index]
                evt.name          = Viewer.zoomText(percent)
                evt.checked       = panel.zoomPercent() == percent
                evt.updatedFields |= .Name | .Checked
                return true
            }
        }

        evt.updatedFields |= .Name | .Icon
        evt.icon = panel.theme().icon(glyph, themeRowIconSize(panel.themeMetrics()))
        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let panel = assume cast(*Panel, cxt.wnd)
        switch cxt.id
        {
        case .RotateLeft:
            panel.rotateCounterClockwise()

        case .RotateRight:
            panel.rotateClockwise()

        case .MirrorHorizontal:
            panel.mirrorHorizontally()

        case .MirrorVertical:
            panel.mirrorVertically()

        case .Reset:
            panel.resetTransform()

        case .Copy:
            panel.copyPicture()

        case .Fit:
            panel.imageView.zoomToFit()

        case .FitWidth:
            panel.imageView.zoomToFit(.Width)

        case .FitHeight:
            panel.imageView.zoomToFit(.Height)

        case .Smooth:
            g_Inspection.smooth = not g_Inspection.smooth
            panel.applySampling()

        case .PixelGrid:
            g_Inspection.pixelGrid = not g_Inspection.pixelGrid
            panel.applySampling()

        case .Histogram where panel.canAnalyze():
            panel.showHistogram(not g_Inspection.histogramOpen)

        case .Clipping where panel.canAnalyze():
            panel.setClippingMarks(not panel.analysis.markClipping)

        default:
            for id, index in ZoomPresets where id == cxt.id
            {
                let percent = ZoomLevels[index]
                if percent == 100
                {
                    panel.imageView.actualSize()
                }
                else
                {
                    panel.imageView.setZoom(cast(f32, percent) / 100)
                }

                break
            }
        }

        return true
    }
}
