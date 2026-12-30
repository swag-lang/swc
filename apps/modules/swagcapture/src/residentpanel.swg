using Core, Pixel, Gui

// The capture window and the transient menu share the same controls.
enum ResidentPanelPlacement
{
    Centered      // The movable window, centered before the user first moves it.
    AtPointer     // The menu of the notification-area icon.
}

struct ResidentPanel
{
    using wnd: Wnd

    late main:      *MainWnd
    late menu:      *MenuCtrl
    placement:      ResidentPanelPlacement
    anchor:         Math.Point
    listSize:       Math.Point
    pictureChoices: maybe *ComboBox
    watch:          maybe *Gui.Timer
    floating:       bool     // Whether the panel owns its surface.
    wasActive:      bool     // Whether the detached menu has had desktop focus.
    armed:          bool     // Whether the detached menu has claimed pointer input.
    otherCaptures:  bool
}

impl IWnd for ResidentPanel
{
    mtd impl onTimerEvent(_: *TimerEvent)
    {
        if .menu.isModalEnded()
        {
            .choose(.menu.modalResult())
            return
        }

        if .placement == .AtPointer and PopupMenuSurface.shouldDismiss(me, .menu, ref .wasActive, ref .armed)
        {
            .close()
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind == .Pressed and evt.key == .Escape
        {
            if .otherCaptures
            {
                .choose(BackToCaptures)
            }
            else if .placement == .AtPointer
            {
                .close()
            }

            evt.accepted = true
            return
        }

        .menu.handleKeyboard(evt)
        if .menu.isModalEnded()
        {
            .choose(.menu.modalResult())
        }
    }

    mtd impl onSysCommandEvent(evt: *SysCommandEvent)
    {
        evt.accepted = evt.kind == .Close
        if evt.accepted
        {
            if .placement == .AtPointer
            {
                .close()
            }
            else
            {
                .main.postCommandEvent(ActionGlobal.Exit)
            }
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        if .main.residentPanel == me
        {
            .main.residentPanel = null
        }
    }
}

impl ResidentPanel
{
    const WatchPeriod: Time.Duration = 30_ms
    const MoreCaptures               = "capture.hub.moreCaptures"
    const BackToCaptures             = "capture.hub.backToCaptures"
    const ClipboardPreviewId         = "capture.hub.clipboardPreview"
    const ClipboardPreviewWidth      = 120_s32
    const ClipboardPreviewHeight     = 56_s32

    #[Swag.Discardable]
    func open(main: *MainWnd, placement: ResidentPanelPlacement)->maybe *ResidentPanel
    {
        let pointer = Input.mousePosition()
        var surface: maybe *Surface
        if placement == .AtPointer
        {
            main.closeResidentNotice()
            surface = PopupMenuSurface.create(main.app(), pointer)
        }
        else
        {
            let point = main.hubBounds.isEmpty() ? pointer : main.hubBounds.topLeft()
            surface = catch main.app().createSurface(cast(s32, point.x),
                                                     cast(s32, point.y),
                                                     300,
                                                     300,
                                                     .SmallCaption | .CloseButton)
            {
                return null
            }
        }

        if not surface
        {
            return null
        }

        main.residentPanel?.close()
        let result = create(surface.wnd, main, placement, placement == .Centered and main.hubOtherCaptures)
        result.floating = true
        if placement == .AtPointer
        {
            result.place(pointer)
        }
        else
        {
            surface.minSize = {}
            surface.setTitle(ProductName)
            surface.setView(result)
            result.place(pointer)
            surface.show()
            surface.bringToFront()
            #static if #os == Swag.TargetOs.Windows
            {
                if surface.win32Handle()
                {
                    discard Win32.SetForegroundWindow(surface.win32Handle())
                }
            }

            result.setFocus()
        }

        result.watch = result.addTimer(WatchPeriod)
        return result
    }

    func create(parent: *Wnd, main: *MainWnd, placement: ResidentPanelPlacement, otherCaptures = false)->*ResidentPanel
        where result from nothing
        where ends parent.children
    {
        with let result = Wnd.create!{ResidentPanel}(parent)
        {
            .dockStyle       = .Center
            .backgroundStyle = .Window
            .focusPolicy     = .Click
            .main            = main
            .placement       = placement
            .otherCaptures   = otherCaptures
        }

        result.fill()
        main.residentPanel = result
        return result
    }

    mtd close()
        where ends any Application
    {
        .stopTimer(ref .watch)
        if .placement == .Centered and .floating
        {
            .main.hubBounds        = .surface!.position
            .main.hubOtherCaptures = .otherCaptures
        }

        if .main.residentPanel == me
        {
            .main.residentPanel = null
        }

        if .floating
        {
            .surface?.destroy()
        }
        else
        {
            .destroy()
        }
    }

    // Dispatches after the input event. Options and a failed tray registration keep the window.
    mtd choose(id: maybe WndId)
        where ends any Application
        where ends any MainWnd
        where ends id
    {
        if id == MoreCaptures or id == BackToCaptures
        {
            .otherCaptures = id == MoreCaptures
            .rebuild()
            return
        }

        let main = .main
        if .placement == .AtPointer
        {
            .close()
        }
        else if not id or id == ActionOptions.Options or id == ActionGlobal.Minimize
        {
            .rebuild()
        }

        if id
        {
            main.postCommandEvent(id)
        }
    }

    private mtd fill()
    {
        .menu = Wnd.create!{MenuCtrl}(me)
        .pictureChoices = null
        if .main.clipboardPreview.isValid() and not g_Recorder
        {
            .addClipboardPreview()
        }

        if g_Recorder
        {
            .addRecordingItems()
        }
        else if .otherCaptures
        {
            .addOtherCaptures()
        }
        else
        {
            .addHubItems()
        }

        with .menu
        {
            if not me.otherCaptures or g_Recorder
            {
                if me.placement == .Centered
                {
                    .addItem(ActionOptions.Options)
                    .addSeparator()
                    .addItem(ActionGlobal.Minimize)
                }
                else
                {
                    .addItem(ActionGlobal.ShowHub)
                    .addSeparator()
                }
            }
            else
            {
                .addSeparator()
            }

            .addItem(ActionGlobal.Exit)

            .owner     = me.main
            .dockStyle = .Center
            .padding   = 10
            .setFramePainting(true)
            .updateState()
            .computeLayoutPopup()
        }

        .listSize = {.menu.position.width, .menu.position.height}
    }

    private mtd addClipboardPreview()
    {
        let image    = .main.clipboardPreview
        with let row = StackLayoutCtrl.create(.menu, .Center)
        {
            .backgroundStyle = .Transparent
            .spacing         = .themeMetrics().menuPopup_SpaceLines
        }

        let preview = ImageRect.create(row, {width: image.width, height: image.height}, ClipboardPreviewId)
        preview.setImage(image)
        Label.create(row, appStrings().ui_HubLastCopied, flags: .SecondaryText)
        .menu.addWidget(row, fullWidth: true).disabled = true
        .menu.addSeparator()
    }

    private mtd rebuild()
    {
        .menu.destroy()
        .armed = false
        .fill()
        .applyLayout()
        .setFocus()
        if .floating
        {
            if .placement == .Centered
            {
                .main.hubBounds = .surface!.position
            }

            .place(.anchor)
        }
    }

    private mtd addRecordingItems()
    {
        with .menu
        {
            .addItem(ActionCapture.RecordVideo)
            .addItem(ActionCapture.CancelRecording)
            .addSeparator()
            .addItem(ActionGlobal.ShowEditor)
        }
    }

    private mtd addHubItems()
    {
        let texts = appStrings()
        with .menu
        {
            .addLabel(texts.ui_MenuCapture)
            .addItem(ActionCapture.Area)
            .addItem(ActionCapture.FullScreen)
            .addItem(ActionCapture.ActiveWnd)
            if me.placement == .Centered and ClipboardSurvivesExit
            {
                .addItem(ActionCapture.CopyAreaAndQuit)
            }

            .addItem(texts.ui_HubMoreCaptures, MoreCaptures, me.theme().icon(.More))
            .addSeparator()
            .addItem(ActionCapture.RecordVideo)
            .addSeparator()
        }

        .addPictureChoices()
        .menu.addLabel(texts.ui_MenuCaptureSetup)
        .main.addDelayChoices(.menu, includeCursor: true)

        with .menu
        {
            .addSeparator()
            .addItem(ActionGlobal.ShowEditor)
            .addItem(ActionGlobal.ShowLibrary)
        }
    }

    private mtd addOtherCaptures()
    {
        let texts   = appStrings()
        let screens = .main.monitors.count > 1 ? .main.monitors.count : 0
        with .menu
        {
            .addItem(texts.ui_HubBackToCaptures, BackToCaptures, me.theme().icon(.ChevronLeft))
            .addLabel(texts.ui_MenuCapture)
            .addItem(ActionCapture.LastArea)
            for index in screens
            {
                .addItem(ActionCapture.screenId(index))
            }
        }

        .addPictureChoices()

        with .menu
        {
            .addSeparator()
            .addLabel(texts.ui_HubRecord)
            .addItem(ActionCapture.RecordScreen)
            .addItem(ActionCapture.RecordActiveWindow)
            .addItem(ActionCapture.Record)
            for index in screens
            {
                .addItem(ActionCapture.recordScreenId(index))
            }
        }
    }

    const PictureChoiceCommands = [ActionCapture.ToClipboard, ActionCapture.ToInPlace, ActionCapture.ToEditor]

    // A radio row changes the destination without closing the hub. The same commands are
    // available from the editor's lens and command menu.
    private mtd addPictureChoices()
    {
        let texts   = appStrings()
        let main    = .main
        let metrics = .themeMetrics()
        let labels  = [texts.prop_PictureClipboard, texts.prop_PictureInPlace, texts.ui_SectionEditor]
        .menu.addLabel(texts.ui_AfterPictureCapture)

        with let choices = ComboBox.create(.menu, flags: .Segmented)
        {
            .focusPolicy    = .None
            .segmentContent = .GlyphsAndWords
            for id, index in PictureChoiceCommands
            {
                var icon = main.sendComputeCommandStateEvent(id).icon
                icon.sizeX, icon.sizeY = metrics.menuPopup_IconSize
                discard .addItem(labels[index], icon: icon)
            }

            .sigChanged += func|main|(_, index) { main.sendCommandEvent(PictureChoiceCommands[index]) }
        }

        .pictureChoices = choices
        .updatePictureChoices()
        .menu.addWidget(choices, fullWidth: true)
    }

    mtd updatePictureChoices()
    {
        if let choices = .pictureChoices
        {
            for id, index in PictureChoiceCommands where ActionCapture.destination(id).value == .main.captureOptions.pictureDestination
            {
                choices.setSelectedIndex(cast(u32, index), notify: false)
            }
        }
    }

    // Stands the same home centered on the monitor or beside `pointer`.
    // The list uses logical units; the surface and its anchor use physical screen pixels.
    mtd place(pointer: Math.Point)
    {
        .anchor = pointer
        if .placement == .AtPointer
        {
            PopupMenuSurface.show(me, .menu, {pointer.x, pointer.y, 0, 0}, .AtPoint, pointer)
            return
        }

        let surface = unwrap .surface
        let shadow  = surface.shadowMargin()
        let caption = surface.flags.has(.SmallCaption) ? .themeMetrics().wnd_SmallCaptionCY : 0
        let width   = (.listSize.x + 2 * shadow) * surface.dpiScale
        let height  = (.listSize.y + 2 * shadow + caption) * surface.dpiScale

        let area   = Env.monitorForPoint(pointer).physicalWorkArea
        let corner = .main.hubBounds.isEmpty() ? Math.Point{area.horzCenter() - width * 0.5, area.vertCenter() - height * 0.5} :
                     .main.hubBounds.topLeft()

        surface.setPosition({corner.x, corner.y, width, height})
        surface.constrainPositionToScreen()
    }
}
