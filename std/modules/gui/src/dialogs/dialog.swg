#global public

using Core, Pixel

// Owns a modal floating sheet: a title, a body and a row of actions on one surface.
//
// A dialog is the floating sheet of the charter. It stands over its owner on the floating
// corner and shadow ([[Gui.SurfaceFlags.Sheet]]), with no caption band and no close cross: its
// title is the first line of the body ([[Gui.Dialog.setTitle]]), the content follows in one
// column ([[Gui.Dialog.createContentView]]), and the actions end the body at the bottom right,
// the primary one rightmost ([[Gui.Dialog.addButton]]). An optional quiet control takes the room
// left beside the actions. Every measure comes from
// the `dialog_` group of [[Gui.ThemeMetrics]].
struct Dialog
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        // Runs before a result closes the dialog; returning false keeps the dialog open.
        validateResult: maybe func||(*Dialog, WndId)->bool

        readonly
        {
            #[Swag.View]
            late buttonBar: *StackLayoutCtrl        // Row of actions at the foot of the body, the primary one rightmost.
            buttons:        Array!{*PushButton}     // Buttons in insertion order.
            #[Swag.View]
            parentSurface:  maybe *Surface          // Surface that owns the modal dialog.
            title:          RichString              // Title set as the first line of the body, or empty for none.
            failure:        bool                    // Whether the title reports a failure.
            titleMark:      ThemeIcons              // Status glyph before the title, when present.
            hasTitleMark:   bool                    // Whether the title has a status glyph.
            #[Swag.View]
            leadingControl: maybe *Wnd              // Quiet control holding the bottom-left slot of the actions.
        }
    }

    #[Swag.View]
    internal contentView: maybe *Wnd     // Body created by [[Gui.Dialog.createContentView]].
}

impl IWnd for Dialog
{
    mtd impl onSysCommandEvent(evt: *SysCommandEvent)
    {
        if evt.kind == .Close
        {
            .closeWithResult(BtnCancel)
        }

        evt.accepted = true
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let pad     = metrics.dialog_Padding

        // The title is the first line of the body. The status glyph's visible mark is centered
        // in its icon cell, so placing that cell on the capitals' optical center levels the two.
        if not .title.text.isEmpty()
        {
            let font    = .titleFont()
            let centerY = pad + Math.ceil(font.height) * 0.5
            var x       = pad
            if .hasTitleMark
            {
                var icon = .theme().icon(.titleMark, metrics.dialog_MarkSize)
                switch .titleMark
                {
                case .Critical: icon.color = colors.critical
                case .Warning:  icon.color = colors.caution
                default:        icon.color = colors.arc
                }

                icon.paint(painter, x, centerY - icon.sizeY * 0.5)
                x += icon.sizeX + metrics.dialog_BtnPadding
            }

            // Cut with an ellipsis rather than run past the inset: a translated title is longer.
            var sf: RichStringFormat
            sf.font          = .theme().createDefaultFontFamily(metrics.dialog_TitleFontSize)
            sf.fontStyle     = .Bold
            sf.horzAlignment = .Left
            sf.vertAlignment = .Top
            sf.flags         = .Ellipsis
            sf.palette[0]    = colors.text
            sf.palette[1]    = colors.softText
            let line = Math.Rectangle{
                x,
                font.opticalLineTop(centerY),
                .position.width - pad - x,
                Math.ceil(font.height)}
            painter.drawRichString(line, ref .title, sf)
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .ThemeChanged or evt.kind == .LanguageChanged
        {
            .updateInset()
        }

        evt.accepted = false
    }
}

impl Dialog
{
    const BtnYes    = "gui.dialog.btnYes"
    const BtnNo     = "gui.dialog.btnNo"
    const BtnOk     = "gui.dialog.btnOk"
    const BtnCancel = "gui.dialog.btnCancel"

    // Creates and centers a dialog owned by `from`, titled `title`.
    //
    // `width` and `height` are where the box starts; a box that fits itself to its content —
    // [[Gui.Dialog.fitHeightToContent]] — replaces the height.
    #[Swag.Discardable]
    func create(from: *Surface, width = 512, height = 300, title: maybe string = null, flags = SurfaceFlags.None)->*Dialog
        where result keeps from
        where ends from
    {
        let dlg = Wnd.create!{Dialog}()
        let srf = dlg.createSurface(from, 0, 0, width, height, flags)
        dlg.setTitle(title orelse "")
        srf.center(from)
        return dlg
    }

    // Returns the control the box opens the keyboard on, or `null` to take the reading order.
    //
    // A box with something to fill in opens on that, and its default action still answers Enter,
    // because a field hands the key on rather than consuming it. Anything the reader would *act*
    // on with a key is passed over, whatever it is and wherever it reads: a push button presses,
    // a check box or a toggle flips a preference, a radio button selects. Those all say so with
    // [[Gui.WndFlags.ActivatesOnKey]], so nothing here has to know one kind of button from another.
    //
    // A box made only of them is a question, and it opens on the action it names as its default
    // rather than on whichever control reads first — which is how a confirmation defaulting to
    // `No` would have answered `Yes`, and how one carrying a `Do not ask again` option opened on
    // the option instead of on the question. Tab still reaches everything; this is only where the
    // keyboard starts.
    mtd keyboardEntry()->maybe *Wnd
    {
        for stop in FocusOrder.collect(.surface!.wnd).stops where not stop.wndFlags.has(.ActivatesOnKey)
        {
            return stop
        }

        return .surface.defaultButton
    }

    // Returns the button Escape stands for, or `null` when the box offers no way out other than answering it.
    //
    // A Cancel is the way out whenever the box has one; a No stands for it only in a box without one.
    mtd const cancelButton()->maybe *PushButton
    {
        for btn in .buttons where btn.id == BtnCancel
        {
            return btn
        }

        for btn in .buttons where btn.id == BtnNo
        {
            return btn
        }

        return null
    }

    // Creates and attaches the native surface used by this dialog.
    //
    // A dialog is a floating sheet ([[Gui.SurfaceFlags.Sheet]]) with its outline: no strip and no
    // close cross, whatever caption flags `flags` carries. A box is dismissed by its own actions
    // and by Escape. `width` and `height` are those of the visible box; the surface adds the
    // margin its shadow falls in around it.
    mtd createSurface(from: *Surface, x, y: s32, width = 512, height = 300, flags = SurfaceFlags.None)->*Surface
        where .parentSurface keeps from
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        Swag.assert(from != null)
        .parentSurface = from

        let caption = SurfaceFlags.CloseButton |
                      SurfaceFlags.MinimizeButton |
                      SurfaceFlags.MaximizeButton |
                      SurfaceFlags.LargeCaption |
                      SurfaceFlags.SmallCaption
        let surfaceFlags = SurfaceFlags.Sheet | SurfaceFlags.ToolWindow | SurfaceFlags.Border | (flags & ~caption)
        let srf = expect from.app.createSurface(x, y, width, height, surfaceFlags, me)

        srf.wnd.view.backgroundStyle = .Dialog

        // The actions end the body on its own ground: no band and no rule, one gap above them.
        let metrics = .themeMetrics()
        with me.buttonBar = Wnd.create!{StackLayoutCtrl}(srf.wnd.view,
                                                         "",
                                                         Math.Rectangle{0, 0, 0, metrics.control_DialogHeight})
        {
            .spacing         = metrics.dialog_BtnPadding
            .mode            = .HorizontalEnd
            .dockStyle       = .Bottom
            .arrowNavigation = true

            // A focused button paints its ring outside its own rectangle. The dialog surface
            // still clips at its edge, and its inset leaves room for the ring; the action row
            // must not cut it off at the primary button's trailing edge.
            .wndFlags ^= .ClipChildren
        }

        .updateInset()
        return srf
    }

    // Returns the window the body of the dialog is laid out in, which is the dialog itself.
    mtd view()->*Wnd => .surface!.wnd.view

    // Names the box: the literal `title` is set as the first line of its body and on its surface.
    //
    // A title that reports a situation is a sentence; one that names the command the box carries
    // out repeats that command's label. `failure` leads the title with a critical glyph.
    mtd setTitle(title: string, failure = false)
        where ends .title
    {
        .title.set(title)
        .titleChanged(failure)
    }

    // Names the box with a sentence written in inline markup, as [[Gui.Dialog.setTitle]] does
    // with literal text.
    //
    // `<span class="p1">` gives a referenced name the theme's soft text ink. The native window
    // title takes the text without its styling. See [[Pixel.RichString.setMarkup]] for the
    // markup, and pass a referenced name through [[Pixel.RichString.escape]].
    mtd setTitleMarkup(markup: string, failure = false)
        where ends .title
    {
        .title.setMarkup(markup)
        .titleChanged(failure)
    }

    private mtd titleChanged(failure: bool)
    {
        .failure      = failure
        .hasTitleMark = false
        if failure
        {
            .setTitleMark(.Critical)
        }

        .surface?.setTitle(.title.text)
        .updateInset()
        .invalidate()
    }

    // Leads the title with a status glyph tinted by its semantic theme color.
    mtd setTitleMark(icon: ThemeIcons)
    {
        .titleMark    = icon
        .hasTitleMark = true
        .invalidate()
    }

    // Puts a quiet control in the bottom-left slot of the actions.
    //
    // The slot holds at most one thing that belongs to the actions without being one of them,
    // such as the type filter of a file dialog. Its initial width is its preferred width; it
    // shrinks to the room before the actions and takes their height.
    mtd setLeadingControl(control: *Wnd)
        where .leadingControl keeps control
        where ends .children
    {
        Swag.assert(.leadingControl == null, "a dialog has one leading control")

        // The control stands in a floating slot, which the layout places once the actions have
        // their row: the box can be fitted or resized after, and the control follows the row.
        with let slot = Wnd.create!{DialogLeadingSlot}(me, "", {})
        {
            .dialog         = me
            .dockStyle      = .Float
            .preferredWidth = control.position.width
        }

        control.setParent(slot)
        control.dockStyle = .None
        .leadingControl   = control
        .placeLeadingControl()
        .invalidate()
    }

    // Creates the body: the window the content of the box goes in, under its title and above its actions.
    //
    // The dialog owns the inset, once, around its title, its body and its actions, so the content
    // only states the spacing between its own pieces — one gap, `dialog_BtnPadding * 2`.
    mtd createContentView()->*Wnd
        where ends .children
    {
        Swag.assert(.contentView == null, "a dialog can only have one content view")

        let content = Wnd.create!{Wnd}(me)
        content.dockStyle       = .Center
        content.backgroundStyle = .Transparent
        .contentView            = content
        return content
    }

    // Returns the physical size a surface must take to really hand `logical` units to its content.
    //
    // A window is placed on whole physical pixels, and the tree inside it is laid out on whole
    // logical ones. A rectangle rounded by neither therefore comes back a fraction of a unit
    // smaller than it asked for — and a box fitted to the exact extent of its own content then
    // clips the very content it was fitted to. Rounding out costs at most one pixel and is what
    // makes a fitted box hold what it measured.
    internal mtd const physicalRoom(logical: f32)->f32 => Math.ceil(Math.ceil(logical) * .surface!.dpiScale)

    // Returns the room the box keeps above and below its content: the inset, the title, the actions, the outline and the shadow.
    internal mtd chromeHeight()->f32
    {
        let surface = unwrap .surface
        var result  = .padding.y + .padding.w
        result += .buttonBar.position.height + .buttonBar.margin.y
        result += 2 * .themeMetrics().wnd_BorderSize
        result += 2 * surface.shadowMargin()
        return result
    }

    // Returns the room the box keeps beside its content: the inset, the outline and the shadow.
    internal mtd chromeWidth()->f32
    {
        let surface = unwrap .surface
        return .padding.x + .padding.z + 2 * .themeMetrics().wnd_BorderSize + 2 * surface.shadowMargin()
    }

    // Gives the surface exactly the vertical room `contentHeight` needs.
    //
    // `contentHeight` is the content alone: the inset, the title, the actions, the outline and
    // the shadow are added here, so no dialog carries a stale allowance for them when one of the
    // shared measures changes.
    mtd fitHeightToContent(contentHeight: f32)
    {
        Swag.assert(contentHeight >= 0, "dialog content height cannot be negative")

        let surface = unwrap .surface
        var pos     = surface.position
        pos.height = .physicalRoom(contentHeight + .chromeHeight())
        surface.setPosition(pos)
        .applyLayout()
        .placeLeadingControl()
    }

    // Keeps the visible box at least `width` by `height` when the reader resizes it; zero leaves an axis free.
    mtd setMinSize(width, height: f32)
    {
        let surface = unwrap .surface
        let margin  = 2 * surface.shadowMargin()
        surface.minSize = {width > 0 ? width + margin : 0, height > 0 ? height + margin : 0}
    }

    // Runs the dialog modally and returns the accepted button identifier.
    //
    // The box opens ready for the keyboard: the focus goes where [[Gui.Dialog.keyboardEntry]] says,
    // unless the caller already placed it, so a dialog can be answered and dismissed without the
    // pointer.
    // Tab enters keyboard navigation and shows its focus ring.
    mtd doModal()->WndId => .runModal()

    internal mtd runModal(cb: maybe FrameCallback = null)->WndId
    {
        let surface = unwrap .surface
        .placeLeadingControl()
        surface.wnd.setInitialFocus(.keyboardEntry())
        surface.bringToFront()
        surface.show()
        if .parentSurface and .parentSurface.isTopMost()
        {
            surface.setTopMost()
        }

        return surface.app.doModalLoop(surface, cb, restoreTo: .parentSurface)
    }

    // Adds an action button and optionally makes it the default keyboard action.
    //
    // Pressing the button submits `id` through [[Gui.Dialog.closeWithResult]]. The default
    // button is the primary action: it takes the primary form and stands rightmost, the other
    // actions to its left in the order they were added, so the dismissing one, added last, stands
    // nearest the primary. A `BtnCancel` or `BtnNo` button also becomes the Escape action of the
    // surface, and a new default button demotes the previous one.
    #[Swag.Discardable]
    mtd addButton(str: string, id: WndId, isDefault: bool = false)->*PushButton
    {
        Swag.assert(str.count != 0, "dialog button text cannot be empty")
        if isDefault
        {
            for button in .buttons where button.form == .Default
            {
                button.setForm(.Normal)
            }
        }

        with let btn = PushButton.create(me.buttonBar, str, {}, id)
        {
            // One dominant action per box. Created `Strong`, every button of the bar was
            // filled and the bar said nothing about which one Enter would press.
            .setForm(isDefault ? .Default : .Normal)

            // The theme width stays the floor so short captions keep the familiar button
            // size, while a longer translated caption widens its button instead of clipping.
            .fitWidthToLabel(me.themeMetrics().btnPush_Width)

            .sigPressed += func|dlg = me|(btn) { dlg.closeWithResult(btn.id) }

            me.buttons.add(btn)
        }

        // The eye finishes a box at its bottom right, which is where the answer belongs.
        for button in .buttons where button.form == .Default
        {
            button.bringToFront()
        }

        let srf = unwrap .surface
        if isDefault
        {
            srf.defaultButton = btn
        }

        if id == BtnCancel or id == BtnNo
        {
            srf.cancelButton = .cancelButton()
        }

        .buttonBar.computeLayout()
        .invalidate()
        return btn
    }

    // Validates and submits a modal result, returning whether the dialog was allowed to close.
    #[Swag.Discardable]
    mtd closeWithResult(result: maybe WndId)->bool
        where me keeps result
    {
        let safeResult = result orelse ""
        let validator  = .validateResult
        if validator and not validator(me, safeResult)
        {
            return false
        }

        .app().exitModal(safeResult)
        return true
    }
}

private impl Dialog
{
    // Returns the air between two pieces of one body.
    mtd bodyGap()->f32 => .themeMetrics().dialog_BtnPadding * 2

    // Returns the face the title is set in.
    mtd titleFont()->*Font => .theme().createDefaultFont(.themeMetrics().dialog_TitleFontSize, .Bold)

    // Keeps the inset around the body, the room of the title above it and the gap above the actions.
    mtd updateInset()
    {
        let metrics = .themeMetrics()
        let pad     = metrics.dialog_Padding
        var top     = pad
        if not .title.text.isEmpty()
        {
            top += Math.ceil(.titleFont().height) + .bodyGap()
        }

        .padding = Math.Vector4{pad, top, pad, pad}

        .buttonBar.margin.y        = .bodyGap()
        .buttonBar.position.height = metrics.control_DialogHeight
    }

    // Stands the leading control at the bottom left, on the row of the actions.
    mtd placeLeadingControl()
    {
        let control = .leadingControl
        if not control
        {
            return
        }

        let bar  = .buttonBar.position
        let slot = assume cast(*DialogLeadingSlot, unwrap control.parent)
        var end  = bar.right()
        for button in .buttons where button.isLocallyVisible()
        {
            end = Math.min(end, bar.x + button.position.x - .themeMetrics().dialog_BtnPadding)
        }

        let width = Math.min(slot.preferredWidth, Math.max(end - .padding.x, 0))
        slot.setPosition(Math.Rectangle{.padding.x, bar.y, width, bar.height}, false)
        control.setPosition(Math.Rectangle{0, 0, width, bar.height})
    }
}

// Holds the leading control of a dialog on the row of its actions.
//
// It floats, so its parent places it after the docked actions have their row, at every layout.
struct DialogLeadingSlot
{
    public using wnd: Wnd     // Embedded window behavior and presentation.

    #[Swag.View]
    late dialog:    *Dialog     // Dialog whose action row the slot stands on.
    preferredWidth: f32         // Width restored when the actions leave enough room.
}

impl IWnd for DialogLeadingSlot
{
    mtd impl onLayout()
    {
        .dialog.placeLeadingControl()
    }
}
