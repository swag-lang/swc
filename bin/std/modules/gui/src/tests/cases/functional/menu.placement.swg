#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// Window clearance wins over content alignment, while the opener keeps its exact position.
// The same placement contract holds for narrow icons, wide text and both opening directions.
#test
{
    for width in [44_f32, 120_f32, 220_f32]
    {
        for edge in [0, 1, 2]
        {
            for up in [false, true]
            {
                var host: Testing.HeadlessHost
                host.setup(540, 300, 1.5)
                let x      = edge == 0 ? 0_f32 : (edge == 1 ? 160_f32 : 540 - width)
                let button = IconButton.createQuiet(ref host.root)
                if width > 44
                {
                    button.setQuietText("Projects")
                }
                else
                {
                    button.setIcon(host.theme.icon(.Folder, 16))
                }

                button.setArrowPosition(up ? .RightUpward : .RightDownward)
                button.setPosition({x, up ? 258 : 6, width, 34})
                let original = button.surfaceRect()
                let popup    = MenuCtrl.createPopup(ref host.root)
                popup.addItem("Illustrations", "open", host.theme.icon(.Folder, 16))
                popup.addItem("Documents", "documents", host.theme.icon(.Folder, 16))
                let verifyIconCenter = width == 44 and edge == 1
                var checked: bool
                host.app.sigFrame += func|host = ref host, popup, button, original, up, verifyIconCenter, checked = ref checked|(_)
                {
                    if deref checked
                    {
                        return
                    }

                    let body   = popup.localToSurface(popup.getPopupBodyRect())
                    let gap    = popup.themeMetrics().menuPopup_AnchorGap
                    let margin = popup.themeMetrics().menuPopup_WindowMargin
                    Swag.require(button.surfaceRect() == original)
                    Swag.require(body.x >= margin and body.right() <= host.root.position.width - margin)
                    Swag.require(body.y >= margin and body.bottom() <= host.root.position.height - margin)
                    Swag.require(Math.abs((up ? original.y - body.bottom() : body.y - original.bottom()) - gap) < 0.01)
                    if verifyIconCenter
                    {
                        // Icon-only popups center on their opener; Wnd.move rounds the
                        // popup position to whole logical units, allowing a half-unit residual.
                        Swag.require(Math.abs(body.horzCenter() - original.horzCenter()) <= 0.5)
                    }

                    deref checked = true
                    popup.setEndModal(null)
                }

                discard popup.doModal(button, autoDestroy: true)
                Swag.require(checked)
            }
        }
    }
}

// A button inset into a floating bar must not pull the popup into that bar's border.
#test
{
    var host: Testing.HeadlessHost
    host.setup(540, 300)
    let bar = FloatingPanel.create(ref host.root, {120, 230, 180, 44})
    bar.padding = 4
    let button = IconButton.createQuiet(bar)
    button.setQuietText("Options")
    button.setArrowPosition(.RightUpward)
    button.setPosition({4, 4, 100, 36})
    let popup = MenuCtrl.createPopup(ref host.root)
    popup.addItem("First choice", "first")
    popup.addItem("Second choice", "second")
    host.app.sigFrame += func|popup, bar|(_)
    {
        let body = popup.localToSurface(popup.getPopupBodyRect())
        Swag.require(Math.abs(bar.surfaceRect().y - body.bottom() - popup.themeMetrics().menuPopup_AnchorGap) < 0.01)
        popup.setEndModal(null)
    }

    discard popup.doModal(button, autoDestroy: true)
}

// A popup menu keeps fractional measured rows when Wnd commits its rounded frame size.
#test
{
    for scale in [1.0_f32, 1.25_f32, 1.5_f32, 1.75_f32, 2.0_f32]
    {
        var host: Testing.HeadlessHost
        host.setup(360, 220, scale)

        for count in 8
        {
            host.theme.metrics.menuPopup_ItemHeight = 30.1 + cast(f32, count) * 0.1
            var caption = String.from("A caption measured at a fractional width")
            for index in count
            {
                caption += index % 2 == 0 ? "!" : "?"
            }

            let popup = MenuCtrl.createPopup(ref host.root)
            popup.addItem(caption.toString(), "open")

            var checked: bool
            host.app.sigFrame += func|popup, checked = ref checked|(_)
            {
                if deref checked
                {
                    return
                }

                let item      = unwrap popup.items[0]
                let body      = popup.getPopupBodyRect()
                let metrics   = popup.themeMetrics()
                let textWidth = body.width - popup.padding.x - popup.padding.z - metrics.menuPopup_IconMargin - metrics.menuPopup_IconSize
                Swag.require(item.pos + item.size <= body.bottom() - popup.padding.w)
                Swag.require(item.name.boundRect.width <= textWidth)
                deref checked = true
                popup.setEndModal(null)
            }

            discard popup.doModal({40, 40})
            Swag.require(checked)
            host.app.sigFrame.clear()
            popup.destroy()
            host.pump()
        }
    }
}
