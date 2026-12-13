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

    const ZoomPresets = ["scope.image.zoom25", "scope.image.zoom50", "scope.image.zoom100", "scope.image.zoom200"]
    const ZoomLevels  = [25_u32, 50, 100, 200]
    const Transforms  = [RotateLeft, RotateRight, MirrorHorizontal, MirrorVertical, Reset, Copy]
}

impl IActionUI for PictureCommands
{
    mtd impl accept(cxt: ActionContext)->bool => cxt.id == .Fit or Slice.contains(.Transforms, cxt.id) or Slice.contains(.ZoomPresets, cxt.id)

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
            evt.checked = panel.imageView.isFitted
            evt.updatedFields.add(.Checked)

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
