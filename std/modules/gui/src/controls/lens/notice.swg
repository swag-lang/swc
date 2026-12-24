#global namespace Lens
#global internal

using Core, Pixel

impl View
{
    mtd updateNotice()
    {
        if .results.notice.text.isEmpty()
        {
            if let button = .noticeButton
            {
                if .focusedWindow() == button
                {
                    .input.setFocus()
                }

                button.hide()
            }

            return
        }

        if not .noticeButton
        {
            with .noticeButton = PushButton.create(me, "")
            {
                .dockStyle  = .Float
                .sigPressed += func|lens = me|(_)
                {
                    lens.runNotice()
                }

                .hookOnEvent = func|lens = me|(_, evt)->bool
                {
                    if evt is KeyEvent as key where key.kind == .Pressed and (key.key == .Tab or key.key == .Escape)
                    {
                        key.accepted = lens.handleKey(key.key, key.modifiers)
                        return key.accepted
                    }

                    return false
                }
            }
        }

        let button = .noticeButton
        button.setText(.results.notice.action)
        button.show()
        let font = .theme().createDefaultFont(.themeMetrics().defaultFontSize)
        .noticeTextWidth   = Math.ceil(Painter.measureString(.results.notice.text, font).width)
        .noticeActionWidth = button.measure({}).preferred.x
    }

    mtd focusNoticeAction()->bool
    {
        if let button = .noticeButton where button.isLocallyVisible()
        {
            if .focusedWindow() == button
            {
                .input.setFocus()
            }
            else
            {
                button.setFocus()
            }

            return true
        }

        return false
    }

    private mtd runNotice()
    {
        let notice = .results.notice
        catch
        {
            let outcome = try .runCommand(notice.command, [])
            if outcome.status == .Disabled or outcome.status == .Unavailable
            {
                .showResult(notice.action, outcome.reason.isEmpty() ? strings().lens_CommandUnavailable : outcome.reason, .Failure)
            }
        } as error
        {
            .showResult(notice.action, Errors.message(error), .Failure)
        }
    }

    private mtd noticeStacks(width: f32)->bool
    {
        let metrics = .themeMetrics()
        let room    = width - 2 * metrics.lens_TextInset
        let needed  = .noticeTextWidth + .noticeActionWidth + metrics.menuPopup_IconSize + metrics.iconText_Margin + metrics.hintLine_GroupGap
        return needed > room
    }

    mtd noticeHeight(width: f32)->f32
    {
        if .results.notice.text.isEmpty()
        {
            return 0
        }

        let metrics = .themeMetrics()
        let textRow = .noticeStacks(width) ? metrics.quiet_Height : 0
        return metrics.btnPush_Height + 2 * metrics.lens_RowInset + textRow + metrics.separator_HairlineSize
    }

    mtd placeNotice()
    {
        if let button = .noticeButton where button.isLocallyVisible()
        {
            let body    = .body()
            let metrics = .themeMetrics()
            let width   = Math.min(.noticeActionWidth, Math.max(body.width - 2 * metrics.lens_TextInset, 0))
            let bottom  = body.y + metrics.lens_InputHeight + .noticeHeight(body.width)
            button.setPosition({body.right() - metrics.lens_TextInset - width, bottom - metrics.lens_RowInset - metrics.btnPush_Height,
                                width, metrics.btnPush_Height})
        }
    }

    mtd paintNotice(painter: *Painter, body: Math.Rectangle)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        if .results.notice.text.isEmpty()
        {
            return
        }

        let theme   = .theme()
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let height  = .noticeHeight(body.width)
        let top     = body.y + metrics.lens_InputHeight + metrics.separator_HairlineSize
        let bottom  = top + height
        painter.fillRect({body.x, top, body.width, bottom - top}, colors.raised)
        painter.fillRect({body.x, bottom - metrics.separator_HairlineSize, body.width, metrics.separator_HairlineSize}, colors.line)

        let stacked = .noticeStacks(body.width)
        let centerY = top + metrics.lens_RowInset + (stacked ? metrics.quiet_Height : metrics.btnPush_Height) * 0.5
        let left    = body.x + metrics.lens_TextInset
        var icon    = theme.icon(.Warning, metrics.menuPopup_IconSize)
        icon.color = colors.caution
        icon.paint(painter, left, centerY - icon.sizeY * 0.5)
        let textX = left + icon.sizeX + metrics.iconText_Margin
        let limit = body.right() - metrics.lens_TextInset - (stacked ? 0 : .noticeActionWidth + metrics.hintLine_GroupGap)
        discard paintTextLine(painter, textX, centerY, .results.notice.text, .theme().createDefaultFont(.themeMetrics().defaultFontSize), colors.text, Math.max(limit - textX, 0))
    }
}
