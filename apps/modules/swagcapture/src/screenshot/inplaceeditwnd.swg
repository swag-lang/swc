using Core, Pixel

// The tool the in-place editor draws with.
enum InPlaceEditMode
{
    Select
    Rect
    Circle
    Line
    Arrow
    Text
    Callout
    Step
    Draw
    Marker
    Pixelate
}

// One tool of the bar of the in-place editor: the mode it selects, its glyph and tooltip.
struct InPlaceEditTool
{
    mode: InPlaceEditMode
    icon: CaptureIcons
    tip:  string
}

// Returns the tools of the bar of the in-place editor, in the order the bar shows them.
func inPlaceEditTools()->[11] InPlaceEditTool
{
    let texts = appStrings()
    return [InPlaceEditTool{.Select, .Select, texts.act_Select},
            InPlaceEditTool{.Rect, .Rect, texts.tip_InpRect},
            InPlaceEditTool{.Circle, .Circle, texts.tip_InpCircle},
            InPlaceEditTool{.Line, .Line, texts.tip_InpLine},
            InPlaceEditTool{.Arrow, .Arrow, texts.tip_InpArrow},
            InPlaceEditTool{.Text, .Text, texts.tip_InpText},
            InPlaceEditTool{.Callout, .Callout, texts.act_Callout},
            InPlaceEditTool{.Step, .Step, texts.act_Step},
            InPlaceEditTool{.Draw, .Draw, texts.tip_InpDraw},
            InPlaceEditTool{.Marker, .Highlight, texts.tip_InpMarker},
            InPlaceEditTool{.Pixelate, .Pixelate, texts.tip_InpPixelate}]
}

// The editor shown over a fresh capture, where the zone is annotated before it leaves the screen.
//
// The desktop stays dimmed and the zone stands in full light, its edges still movable. The kind
// menu joins the size reading in a chip above the zone. One bar hangs under the zone. For a
// picture, the tools as glyphs, the colour, a save icon, and the most recent destination as the
// primary action with a menu for the other destinations. For an animation, the options of the
// recording, the sound out of reach, and Record. The keys are at the foot.
struct InPlaceEditWnd
{
    using wnd: Wnd

    late
    {
        editWnd:  *EditWnd
        bar:      *MiniBar
        hintLine: *HintLine
        hintArea: *CaptureHints
    }

    capture:           maybe *Capture
    clipboard:         CaptureClipboardResult
    lens:              maybe *Lens.View
    recordingControls: RecordingControls
    kindButton:        maybe *IconButton
    linkButton:        maybe *IconButton
    late source:       *MainWnd     // The application window the capture was started from.
    late newMain:      *MainWnd
    editMode:          InPlaceEditMode = .Arrow
    pictureMode:       InPlaceEditMode = .Arrow     // Tool to restore after recording options.
    editColor:         Color           = Argb.Red
    editColorHilight:  Color           = Argb.Yellow
    captureScale:      f32             = 1     // DPI scale of the monitor the capture sits on
    barRoom:           Math.Rectangle          // Captured monitor in overlay-local logical units.
    kindButtonWidth:   f32     // Stable width for the three translated kind names.
}

// Returns the DPI scale of the monitor the captured area sits on.
//
// The capture holds that monitor's physical pixels, so every measurement expressed in
// image pixels — the stroke of an annotation, the size of its text — has to follow this
// scale to keep its intended weight against the content it annotates.
func captureMonitorScale(capture: *Capture, main: *MainWnd)->f32
{
    let cx = cast(f32, g_DesktopX) - capture.backImagePos.x + cast(f32, capture.width) * 0.5
    let cy = cast(f32, g_DesktopY) - capture.backImagePos.y + cast(f32, capture.height) * 0.5
    for monitor in main.monitors where monitor.physicalBounds.contains(cx, cy)
    {
        return Math.max(monitor.scaleFactor, 1.0)
    }

    return 1.0
}

impl InPlaceEditWnd
{
    // Builds the in-place editor of `capture` over the grabbed area.
    func create(capture: *Capture, main: *MainWnd, parent: *Wnd)->*InPlaceEditWnd
    {
        with let frame = createMainFrame(main, parent, capture)
        {
            .captureScale = captureMonitorScale(capture, main)
            let center = Math.Point{cast(f32, g_DesktopX) - capture.backImagePos.x + capture.width * 0.5,
                                    cast(f32, g_DesktopY) - capture.backImagePos.y + capture.height * 0.5}
            for monitor in main.monitors where monitor.physicalBounds.contains(center)
            {
                .barRoom = monitor.physicalBounds
                .barRoom.offset(-g_DesktopX, -g_DesktopY)
                .barRoom *= .editWnd.editView.zoom
                break
            }

            .source = main
            .createBar()
            .createHintLine()
            .setupCapture(capture)
            .app().registerFrameEvent(frame)
        }

        return frame
    }

    // Builds the in-place editor over the grabbed area: a second main window in in-place mode that
    // edits `capture` where it was taken.
    func createMainFrame(main: *MainWnd, parent: *Wnd, capture: *Capture)->*InPlaceEditWnd
        where result from nothing
        where ends any Wnd
        where ends parent.children
    {
        with let newMain = Wnd.create!{MainWnd}(main.parent, {})
        {
            .registerAction!{InPlaceRecordingActions}()
            .registerAction!{InPlaceDocumentActions}()
            .registerActions()
            .registerShortcuts()
            .inPlaceEdit = true

            // Its commands and its context menu show the icons of the application.
            .icons.setup(main.app().renderer, captureIcons())
        }

        with let frame = Wnd.create!{InPlaceEditWnd}(parent)
        {
            .owner   = newMain
            .capture = capture
            .newMain = newMain
            .registerAction!{ActionInPlace}()
            .registerAction!{ActionRecording}()

            .editWnd           = EditWnd.create(newMain, frame)
            .editWnd.dockStyle = .Center
            newMain.editWnd    = .editWnd

            with let view = frame.editWnd.editView
            {
                .dockStyle  = .Center
                .viewMargin = 0
                .setCapture(capture)

                // The capture is in physical desktop pixels and the view draws in logical
                // units; the in-place mode shows the image exactly one texel per device
                // pixel, aligned with the desktop underneath, and holds that zoom.
                .setInPlaceEdit(parent.deviceScale())
                .setFocus()
            }
        }

        return frame
    }

    mtd createInPlaceLens()
    {
        with .lens = Lens.View.create(me)
        {
            .addCommands(func()->string => appStrings().ui_MenuCapture, ActionInPlace.OutputIds)
            .addHelp(func(id)->string => commandHelp(id))
            .addSource(.Action, func|editor = me|(results) { editor.describeInPlaceTools(results) })
        }
    }

    mtd describeInPlaceTools(results: *Lens.Results)
    {
        if g_CaptureMedia != .Picture
        {
            describeRecordingOptions(results, me, g_CaptureMedia, ref .source.captureOptions)
        }

        let kinds = results.addSection(appStrings().ui_MenuCapture)
        for kind in KindMedia
        {
            let option = Format.toString("kind: %", Reflection.enumName(CaptureMedia, ref kind, fullyQualified: false))
            let title  = kindName(kind)
            let icon   = kindIcon(.source, .theme(), kind)
            .addInPlaceChoice(kinds, results, ActionInPlace.Kind, option, title, icon, kind == g_CaptureMedia)
        }

        if g_CaptureMedia == .Picture
        {
            let tools = results.addSection(appStrings().lens_Tools)
            for tool in inPlaceEditTools()
            {
                let mode   = tool.mode
                let option = Format.toString("tool: %", Reflection.enumName(InPlaceEditMode, ref mode, fullyQualified: false))
                .addInPlaceChoice(tools, results, ActionInPlace.Tool, option, tool.tip, .source.icon(tool.icon), mode == .editMode)
            }
        }
    }

    private mtd addInPlaceChoice(section: *Lens.Section, results: *Lens.Results, id: WndId, option, title: string, icon: Icon, checked: bool)
    {
        var match = Lens.match(results.folded, title)
        if match.matched
        {
            with let row = section.addEntry(title, #move match)
            {
                .id      = id
                .target  = me
                .glyph   = icon
                .checked = checked
                .arguments.add(option)
            }
        }
    }

    // The one bar under the zone.
    mtd createBar()
        where ends any EditView.children
    {
        .bar = MiniBar.create(.editWnd.editView)
        .createKindButton()
        .fillBar()
    }

    // Keeps the selected kind beside the size chip, above the captured zone.
    mtd createKindButton()
    {
        let metrics     = .themeMetrics()
        let main        = .source
        var width       = 0_f32
        with let button = IconButton.createQuiet(.editWnd.editView, menu: true)
        {
            .setIcon(kindIcon(main, .theme(), g_CaptureMedia))
            .setIconSize(metrics.menuPopup_IconSize, metrics.menuPopup_IconSize)

            for media in KindMedia
            {
                .setQuietText(kindName(media))
                width = Math.max(width, .position.width)
            }

            .setQuietText(kindName(g_CaptureMedia))
            .resize(width, metrics.quiet_Height)
            .sigPressed += func|editor = me|(_) { editor.sendCommandEvent(ActionInPlace.Kind) }
        }

        .kindButton      = button
        .kindButtonWidth = width
        .editWnd.editView.inPlaceKindButton = button
        .updateKindButton()
    }

    // Keeps the label and glyph in step with the selected kind without changing the chip width.
    mtd updateKindButton()
    {
        let metrics     = .themeMetrics()
        let width       = .kindButtonWidth
        let main        = .source
        with let button = unwrap .kindButton
        {
            .setIcon(kindIcon(main, .theme(), g_CaptureMedia))
            .setIconSize(metrics.menuPopup_IconSize, metrics.menuPopup_IconSize)
            .setQuietText(kindName(g_CaptureMedia))
            .resize(width, metrics.quiet_Height)
        }
    }

    // Fills the bar for what the zone becomes: for a picture, the tools, the
    // colour, the save icon and the destination controls; for an animation, the options of the recording,
    // the sound and Record; and the faint cross that leaves without keeping anything.
    mtd fillBar()
    {
        let texts   = appStrings()
        let metrics = .themeMetrics()
        let size    = metrics.menuPopup_IconSize
        .bar.clear()
        .updateLinkButton()

        if g_CaptureMedia != .Picture
        {
            .fillRecordingBar()
            return
        }

        let main = .source
        for tool in inPlaceEditTools()
        {
            with let button = .bar.addButton(main.icon(tool.icon, size), toolTip: tool.tip, flags: .Radio)
            {
                .userData   = enumToUserData(tool.mode)
                .sigPressed += func|editor = me|(btn)
                {
                    let mode = enumFromUserData!{InPlaceEditMode}(btn.userData)
                    editor.sendCommand!{InPlaceToolOptions}(ActionInPlace.Tool, {tool: mode})
                }
            }
        }

        .bar.addSeparator()
        with let swatch = .bar.addButton({}, toolTip: texts.ui_PropColor, flags: .Popup)
        {
            .setArrowPosition(.None)
            .iconPainter = func|editor = me|(btn, bc, pos, _)
            {
                let radius = btn.themeMetrics().menuPopup_IconSize * 0.5
                bc.painter.setParams(.Antialiased)
                bc.painter.fillCircle(pos.horzCenter(), pos.vertCenter(), radius, editor.toolColor())
                bc.painter.drawCircle(pos.horzCenter(), pos.vertCenter(), radius, btn.themeColors().strongLine, 1)
            }

            .sigPopupRequested += func|editor = me|(btn)
            {
                let popover = ColorPopover.open(assume cast(*IconButton, btn), appStrings().ui_PropColor, editor.toolColor(), ref editor.newMain.recentColors)
                popover.sigColorChanged += func|editor, btn|(pop)
                {
                    editor.sendCommand!{InPlaceColorOptions}(ActionInPlace.Color, {argb: cast(u32, pop.color.argb)})
                    btn.invalidate()
                }
            }
        }

        .bar.addSeparator()
        .bar.addButton(.theme().icon(.SaveAs, size), "capture.inPlace.saveButton", texts.tip_InpSave).sigPressed += func|editor = me|(_) { editor.sendCommandEvent(ActionInPlace.Save) }

        let output       = .sendComputeCommandStateEvent(main.inPlaceOutputCommand())
        with let primary = PushButton.create(.bar, output.name, {0, 0, 0, metrics.miniBar_ButtonSize}, "capture.inPlace.outputButton", form: .Strong)
        {
            .fitWidthToLabel()
            .sigPressed += func|editor = me|(_) { editor.runPrimaryOutput() }
        }

        .bar.addItem(primary)
        with let options = .bar.addButton(.theme().icon(.ChevronDown, size), "capture.inPlace.outputMenuButton", texts.act_InpDestinations)
        {
            .sigPressed += func|editor = me|(button) { editor.showOutputMenu(button) }
        }

        .bar.addButton(.theme().icon(.WndClose, size), toolTip: texts.tip_InpClose).sigPressed += func|editor = me|(_) { editor.sendCommandEvent(ActionInPlace.Cancel) }
        .updateEditMode()
    }

    private mtd runPrimaryOutput() => .sendCommandEvent(.source.inPlaceOutputCommand())

    private mtd showOutputMenu(button: *IconButton)
    {
        let menu = MenuCtrl.createPopup(me)
        for id in ActionInPlace.PictureOutputs where id != ActionInPlace.CopyAndQuit
        {
            menu.addItem(id)
        }

        if .canCopyAndQuit()
        {
            menu.addSeparator()
            menu.addItem(ActionInPlace.CopyAndQuit)
        }

        discard menu.doModal(button, autoDestroy: true)
    }

    // Opens the kind list from the control beside the size chip.
    mtd showKindMenu(button: *IconButton)
    {
        let main      = .source
        with let menu = MenuCtrl.createPopup(me)
        {
            for media in KindMedia
            {
                let option = Format.toString("kind: %", Reflection.enumName(CaptureMedia, ref media, fullyQualified: false))
                let item   = .addItem(kindName(media), ActionInPlace.Kind, kindIcon(main, .theme(), media), checked: media == g_CaptureMedia)
                item.setArguments([option.toString()])
            }
        }

        discard menu.doModal(button, autoDestroy: true)
    }

    // The bar of a zone waiting to be recorded: the cursor and the countdown, the sound out of
    // reach and why, Record, and the cross.
    mtd fillRecordingBar()
    {
        .recordingControls = {}
        let texts   = appStrings()
        let metrics = .themeMetrics()
        let options = ref .source.captureOptions

        with let cursor = createRecordOption(.bar, .source.icon(.Select), texts.ui_AimCursor, options.captureCursor)
        {
            bindRecordingToggle(cursor, me, "cursor")
        }

        .recordingControls.cursor = cursor
        .bar.addItem(cursor)

        with let countdown = createRecordOption(.bar, .theme().icon(.HourGlass), texts.ui_AimCountdown, options.recordCountdown)
        {
            bindRecordingToggle(countdown, me, "countdown")
        }

        .recordingControls.countdown = countdown
        .bar.addItem(countdown)

        if g_CaptureMedia == .Animation
        {
            with let rate = createRecordOption(.bar, .theme().icon(.PlaybackSpeed), Format.toString(texts.ui_AimRate, options.recordRate.framesPerSecond()), false, toggle: false)
            {
                .toolTip    = texts.tip_AimRate
                .sigPressed += func|editor = me|(_)
                {
                    let option = recordingOption("rate", editor.source.captureOptions.recordRate.next())
                    editor.sendCommandEvent(ActionRecording.Configure, [option.toString()])
                }
            }

            .recordingControls.rate = rate
            .bar.addItem(rate)
        }

        .bar.addSeparator()
        if g_CaptureMedia == .Animation
        {
            .bar.addItem(createRecordOption(.bar, .theme().icon(.Volume), texts.ui_AimNoSound, false, enabled: false))
        }
        else
        {
            .recordingControls.quality = createQualityOption(.bar, me, options)
            .bar.addItem(.recordingControls.quality)
            #static if #os == Swag.TargetOs.Windows
            {
                with let microphone = createRecordOption(.bar, .theme().icon(.AudioTracks), texts.ui_AimMicrophone, options.recordMicrophone)
                {
                    bindRecordingToggle(microphone, me, "microphone")
                }

                .recordingControls.microphone = microphone
                .bar.addItem(microphone)

                with let system = createRecordOption(.bar, .theme().icon(.Volume), texts.ui_AimSystemSound, options.recordSystemSound)
                {
                    bindRecordingToggle(system, me, "systemSound")
                }

                .recordingControls.systemSound = system
                .bar.addItem(system)
            }
            else
            {
                .bar.addItem(createRecordOption(.bar, .theme().icon(.Volume), texts.ui_AimSoundUnavailable, false, enabled: false))
            }
        }

        let record = createRecordButton(.bar)
        record.sigPressed += func|editor = me|(_) { editor.sendCommandEvent(ActionInPlace.Record) }
        .bar.addItem(record)
        .bar.addButton(.theme().icon(.WndClose, metrics.menuPopup_IconSize), toolTip: texts.tip_InpClose).sigPressed += func|editor = me|(_) { editor.sendCommandEvent(ActionInPlace.Cancel) }
    }

    // Changes the capture kind and its controls. A recording hides the picture draft without
    // changing its annotations.
    mtd setMedia(media: CaptureMedia)
        where ends any EditView
        where ends any MainWnd
    {
        if media == g_CaptureMedia
        {
            return
        }

        if media == .Video
        {
            // Leave the frozen picture draft before offering video controls. The recording
            // preparation then shows the actual desktop inside the chosen frame.
            g_CaptureMedia = .Video
            exitWithResult(true)
            return
        }

        .editWnd.editView.endTextEdit()
        if let capture = .capture
        {
            capture.stopDrag(.editWnd.editView)
            capture.selection.clear()
            capture.hotForm     = Swag.U64.Max
            capture.drawSelRect = false
        }

        let previous = g_CaptureMedia
        g_CaptureMedia = media
        if media != .Picture
        {
            if previous == .Picture
            {
                .pictureMode = .editMode
            }

            .editMode = .Select
        }
        else
        {
            .editMode = .pictureMode
        }

        .fillBar()
        .updateKindButton()
        .configureMainWindowEditMode()
        .hintArea.destroy()
        .createHintLine()
        .placeBar()
        .editWnd.editView.invalidate()
    }

    // Puts the cursor in the zone or takes it out, as the capture option says from now on.
    mtd applyRecordingOptions(arguments: [..] const string)
    {
        let options = ref .source.captureOptions
        let cursor  = options.captureCursor
        if not applyRecordingOptions(options, g_CaptureMedia, arguments)
        {
            return
        }

        if options.captureCursor != cursor and .recordingControls.cursor
        {
            .setCursorShown(options.captureCursor, .recordingControls.cursor)
        }

        .recordingControls.sync(options)
    }

    mtd setCursorShown(shown: bool, chip: *IconButton)
    {
        .source.captureOptions.captureCursor = shown
        chip.setChecked(shown)

        let capture = unwrap .capture
        setCursorIn(ref capture.backImg, shown)
        capture.backgroundChanged()
        .editWnd.editView.invalidate()
    }

    // Starts the recording of the zone, where it now stands.
    mtd record()
    {
        exitWithResult(true)
    }

    // The keys of the editor at the foot of the screen, on the dimmed desktop.
    mtd createHintLine()
        where ends any EditView
        where ends any MainWnd
    {
        let texts = appStrings()
        .hintArea = CaptureHints.create(.editWnd.editView, .source)
        with .hintLine = .hintArea.line
        {
            if g_CaptureMedia != .Picture
            {
                if me.capture and not me.capture.forms.isEmpty()
                {
                    .setReading(texts.ui_AimPictureDraft)
                }

                .addHint(strings().key_Enter, texts.hint_Record)
            }
            else
            {
                let output = me.sendComputeCommandStateEvent(me.source.inPlaceOutputCommand())
                .addHint(strings().key_Enter, output.name)
                .addHint(Input.formatKeyShortcut(.Control, .S), texts.hint_Save)
            }

            .addHint(strings().key_Escape, texts.hint_Cancel)
        }
    }

    // Returns the color the current tool draws with: the marker keeps a highlight color of its own.
    mtd toolColor()->Color => .editMode == .Marker ? .editColorHilight : .editColor

    mtd setupCapture(capture: *Capture)
        where capture keeps me
        where ends any ThemeStyleRef
    {
        capture.gizmo.sigHasChanged = func|editor = me|() { editor.placeBar() }
        .updateEditMode()
        .placeBar()
    }

    mtd const canCopyAndQuit()->bool
        => .source.canCopyAndQuitInPlace() and g_CaptureMedia == .Picture

    // Copies the zone with what is drawn on it, then closes the overlay after a successful copy.
    mtd copy(quitAfterCopy = false)
    {
        let capture = unwrap .capture
        capture.cropToGrab()
        if not .source.copyScreenshot(capture.toImage())
        {
            MessageDlg.error(unwrap .surface, appStrings().msg_FailedCopyCapture)
            return
        }

        .clipboard = quitAfterCopy ? .CopiedAndQuit : .Copied
        .source.rememberInPlaceOutput(quitAfterCopy ? ActionInPlace.CopyAndQuit : ActionInPlace.Copy)

        exitWithResult(false)
    }

    // Opens the zone with what is drawn on it in the editor.
    mtd toEditor()
    {
        .capture!.cropToGrab()
        exitWithResult(true)
    }

    // Saves the zone as an image file, and closes; a cancelled file box keeps the editor open.
    mtd save()
    {
        let fileName = .newMain.getSaveAsImageName()
        if fileName.isEmpty()
        {
            return
        }

        .capture!.cropToGrab()
        .source.startImageWrite(.capture, fileName)
        exitWithResult(false)
    }

    // Pins the zone with what is drawn on it on the screen, where it was taken, and closes.
    mtd pin()
    {
        // The zone may have been moved or resized since it was selected: the pin takes its
        // place and size now, as the image it shows does.
        let capture = unwrap .capture
        let zone    = capture.zoneScreenRect()
        capture.cropToGrab()
        let image = capture.toImage()
        if image.isValid() and PinnedCapture.open(image, zone)
        {
            .source.rememberInPlaceOutput(ActionInPlace.Pin)
            .source.confirm(appStrings().msg_Pinned)
        }
        else
        {
            MessageDlg.error(unwrap .surface, appStrings().msg_FailedPinCapture)
        }

        exitWithResult(false)
    }

    func exitWithResult(grabDone: bool)
    {
        g_Exit     = true
        g_GrabDone = grabDone
    }

    mtd setToolColor(color: Color)
    {
        if .editMode == .Marker
        {
            .editColorHilight = color
        }
        else
        {
            .editColor = color
        }

        .updateEditMode()
        .bar.invalidate()
    }

    mtd updateEditMode()
    {
        for item in .bar.items
        {
            if item.wnd is IconButton as button where button.flags.has(.Radio)
            {
                button.setChecked(enumFromUserData!{InPlaceEditMode}(button.userData) == .editMode)
            }
        }

        .configureMainWindowEditMode()
    }

    // Sets the tool models of the in-place editor to sizes that read the same on the monitor that
    // was grabbed, whatever its density.
    mtd configureMainWindowEditMode()
    {
        // Lengths in image pixels, authored against a 100% capture and scaled to the density
        // of the monitor grabbed: a denser monitor packs more pixels into the same content, so
        // a fixed stroke would come out thinner and thinner against what it annotates.
        // `ArrowEndSize` stays out of it — a cap size is a multiple of the pen width, which
        // already carries the scale.
        let k = .captureScale

        let borderSize     = 8 * k
        let markerSize     = 30 * k
        let textSize       = 40 * k
        let textBold       = 2 * k
        let textBorderSize = 3 * k
        const ArrowEndSize = 5

        with me.newMain
        {
            switch me.editMode
            {
            case .Select:
                .editMode = .Selection

            case .Draw:
                .editMode = .Draw
                .mdlFormDraw.borderSize  = borderSize
                .mdlFormDraw.borderColor = me.editColor

            case .Line:
                .editMode = .Line
                .mdlFormLine.borderSize  = borderSize
                .mdlFormLine.borderColor = me.editColor

            case .Circle:
                .editMode = .Shape
                .mdlFormShape.kind        = .Ellipse
                .mdlFormShape.borderSize  = borderSize
                .mdlFormShape.borderColor = me.editColor
                .mdlFormShape.backColor   = 0

            case .Rect:
                .editMode = .Shape
                .mdlFormShape.kind        = .RoundRectangle
                .mdlFormShape.borderSize  = borderSize
                .mdlFormShape.borderColor = me.editColor
                .mdlFormShape.backColor   = 0

            case .Arrow:
                .editMode = .Arrow
                .mdlFormArrow.borderSize  = borderSize
                .mdlFormArrow.endSize     = ArrowEndSize
                .mdlFormArrow.endCap      = .ArrowAnchor
                .mdlFormArrow.borderColor = me.editColor

            case .Text:
                .editMode               = .Text
                .mdlFormText.fontSize   = textSize
                .mdlFormText.borderSize = textBorderSize
                .mdlFormText.text       = "A"
                .mdlFormText.boldSize   = textBold
                .mdlFormText.backColor  = me.editColor

            case .Callout:
                .editMode = .Callout
                .mdlFormCallout.fontSize   = textSize * 0.6
                .mdlFormCallout.backColor  = me.editColor
                .mdlFormCallout.borderSize = 0

            case .Step:
                .editMode = .Step
                .mdlFormStep.backColor = me.editColor

            case .Marker:
                .editMode = .Draw
                .mdlFormDraw.borderSize  = markerSize
                .mdlFormDraw.borderColor = me.editColorHilight.withAlpha(160)

            // What must not leave the screen is hidden before the copy: a password, a name.
            case .Pixelate:
                .editMode = .Image
                .mdlFormImage.kind        = .Pixelate
                .mdlFormImage.borderSize  = 0
                .mdlFormImage.paintShadow = false
            }
        }
    }

    // Hangs the bar under the zone, or above it, or inside its foot when the screen has room on
    // neither side. The bar is a child of the edit view, so it takes the very rectangle the view
    // draws the capture into: one conversion, and the bar cannot drift away from the zone.
    mtd placeBar()
        where ends any ThemeStyleRef
    {
        // Once the zone is taken, the view lets its capture go while the overlay is still being
        // torn down: a recording runs frames before that, and there is nothing left to place.
        let view = .editWnd.editView
        if not view.capture
        {
            return
        }

        .hintArea.placeAt(view.capture.zoneScreenRect().center())
        var room = .barRoom
        room.intersect(view.clientRect())
        .placeKindButton()
        .bar.showNear(view.getCaptureRect(), below: true, room: room)
    }

    // Aligns the kind button with the size reading in the same chip above the captured zone.
    mtd placeKindButton()
        where ends any ThemeStyleRef
    {
        let view     = .editWnd.editView
        let metrics  = .themeMetrics()
        let sizeChip = view.inPlaceSizeChip(view.getCaptureRect())
        let chip     = sizeChip.rect
        let height   = Math.min(chip.height, metrics.quiet_Height)
        let button   = unwrap .kindButton
        button.setPosition(Math.Rectangle{chip.x + sizeChip.pad * 0.5,
                                          chip.y + (chip.height - height) * 0.5,
                                          .kindButtonWidth, height})
        if let link = .linkButton
        {
            var x = chip.right() + metrics.menuPopup_IconTextMargin
            var y = chip.y + (chip.height - link.position.height) * 0.5
            if x + link.position.width > view.clientRect().right()
            {
                x = Math.max(view.clientRect().x, chip.right() - link.position.width)
                y = chip.y - link.position.height - metrics.menuPopup_IconTextMargin
            }

            link.move(x, y)
        }
    }

    mtd followTarget(follow: bool)
        where ends any IconButton.name
    {
        g_CaptureAnchored = follow
        if let link = .linkButton
        {
            link.setChecked(follow)
            link.setText(captureTargetLabel())
        }
    }

    // The source belongs beside the dimensions; recording options keep their own compact bar.
    mtd updateLinkButton()
    {
        if not .linkButton and g_CaptureWindow.nativeWindow
        {
            with .linkButton = createRecordOption(.editWnd.editView, .theme().icon(.Link), captureTargetLabel(), g_CaptureAnchored)
            {
                .toolTip = Format.toString("%\n%", g_CaptureWindow.title, appStrings().tip_AimAnchored)
                .resize(.position.width, .themeMetrics().quiet_Height)
                .sigCheckedChanged += func|editor = me|(_)
                {
                    editor.sendCommand!{InPlaceTargetOptions}(ActionInPlace.FollowTarget, {follow: editor.linkButton!.isChecked})
                }
            }
        }

        if let link = .linkButton
        {
            link.show(g_CaptureMedia != .Picture and g_CaptureWindow.nativeWindow != 0)
        }
    }
}

// Preparation of a recording permits zone geometry only, including through keyboard commands.
struct InPlaceRecordingActions {}

impl IActionUI for InPlaceRecordingActions
{
    mtd impl accept(cxt: ActionContext)->bool
    {
        return mainWndOf(cxt).inPlaceEdit and g_CaptureMedia != .Picture
    }

    mtd impl update(_: ActionContext, evt: *CommandStateEvent)->bool
    {
        evt.disabled      = true
        evt.updatedFields |= .Disabled
        return true
    }

    mtd impl execute(_: ActionContext)->bool => true
}

// The families of commands that need what the in-place editor does not have: a document of its
// own, a recent strip, a library, the panels of the main window.
const InPlaceUnavailableFamilies: [..] const string = [
    ActionCapture.CommandPrefix,
    ActionCaptureDelay.CommandPrefix,
    ActionFile.CommandPrefix,
    ActionFlatten.CommandPrefix,
    ActionGlobal.CommandPrefix,
    ActionImage.CommandPrefix,
    ActionMenus.CommandPrefix,
    ActionOptions.CommandPrefix,
    ActionRecentSize.CommandPrefix,
    ActionView.CommandPrefix]

// Keeps those commands away from the zone, whichever shortcut asks for them. Saving writes the
// zone and closes, and quitting only leaves the editor.
struct InPlaceDocumentActions {}

impl IActionUI for InPlaceDocumentActions
{
    mtd impl accept(cxt: ActionContext)->bool
    {
        if not mainWndOf(cxt).inPlaceEdit
        {
            return false
        }

        for family in InPlaceUnavailableFamilies where acceptsCommandFamily(cxt.id, family)
        {
            return true
        }

        return false
    }

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        if cxt.id == ActionFile.SaveAsImage or cxt.id == ActionGlobal.Exit
        {
            return false
        }

        evt.disabled      = true
        evt.updatedFields |= .Disabled
        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        switch cxt.id
        {
        case ActionFile.SaveAsImage:
            if mainWndOf(cxt).editWnd.parent is InPlaceEditWnd as editor
            {
                editor.save()
            }

        case ActionGlobal.Exit:
            InPlaceEditWnd.exitWithResult(false)
        }

        return true
    }
}

impl IWnd for InPlaceEditWnd
{
    mtd impl onSysCommandEvent(evt: *SysCommandEvent)
    {
        evt.accepted = evt.kind == .Close
        if evt.accepted
        {
            exitWithResult(false)
        }
    }

    mtd impl onFrameEvent(_: *FrameEvent)
    {
        // The host assigns the overlay its desktop-sized view after construction. Follow the
        // settled layout as well as gizmo changes; construction still has the default bounds.
        .placeBar()
    }

    // Enter runs the primary action, Ctrl+S saves, Escape leaves without keeping anything.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed
        {
            return
        }

        let recording = g_CaptureMedia != .Picture
        switch
        {
        case evt.key == .Space and evt.modifiers == .Control:               .sendCommandEvent(ActionInPlace.Lens)
        case evt.key == .Escape: .sendCommandEvent(ActionInPlace.Cancel)
        case evt.key == .Return and evt.modifiers == .None and recording:   .sendCommandEvent(ActionInPlace.Record)
        case evt.key == .Return and evt.modifiers == .None:                 .runPrimaryOutput()
        case evt.key == .S and evt.modifiers == .Control and not recording: .sendCommandEvent(ActionInPlace.Save)
        default: return
        }

        evt.accepted = true
    }
}

// The in-place editor works on the grabbed area of the desktop; these steps turn what it shows into
// an ordinary capture once the reader commits to it.
impl Capture
{
    // Crops the capture to the area the in-place editor shows, and makes it an ordinary capture.
    // Returns where the zone of an in-place capture stands on the screen, in physical pixels,
    // as it stands now: its selection may have been moved or resized since it was drawn.
    mtd const zoneScreenRect()->Math.Rectangle
        => desktopToScreenRect({-.backImagePos.x, -.backImagePos.y, cast(f32, .width), cast(f32, .height)})

    mtd cropToGrab()
    {
        .backImg.crop(Math.Rectangle{-.backImagePos.x, -.backImagePos.y, .width, .height})
        if .backImgOriginal.isValid()
        {
            .backImgOriginal = .backImg
        }

        .width, .widthOrg    = .backImg.width
        .height, .heightOrg  = .backImg.height
        .backImagePos        = {}
        .gizmo.sigHasChanged = null
        .inPlaceEdit         = false
        .backgroundChanged()
        .selection.clear()
    }
}
