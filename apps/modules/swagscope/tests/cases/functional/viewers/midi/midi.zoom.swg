#global private

using Core, Gui, Viewers

internal func midiZoomFixturePath()->String => scopeTestFixturePath("mid/sample.mid")

#test
{
    var document = expect Midi.loadDocument(midiZoomFixturePath())
    var host: Testing.HeadlessHost
    host.setup(900, 600)

    let roll = Midi.RollView.create(ref host.root, #move document)
    host.root.applyLayout()
    roll.refreshLayout()
    let fittedRowHeight = roll.rowHeight
    Swag.require(roll.pitchLabel(60) == "C4")
    Swag.require(roll.pitchZoom == 1 and roll.scroll.scrollSize.y <= roll.clientRect().height + 1)

    var zoomIn = KeyEvent{kind: .Pressed, key: .OemPlus, modifiers: .Control | .Shift}
    roll.sendEvent(ref zoomIn)
    Swag.require(roll.pitchZoom == 1.25 and roll.rowHeight > fittedRowHeight)
    Swag.require(roll.scroll.scrollSize.y > roll.clientRect().height)

    // A wheel notch scales the pitch by an eighth, as it scales the timeline.
    host.mouseWheel(roll.surfaceRect().center(), 120, .Control | .Shift)
    Swag.require(Math.isEqualEpsilon(roll.pitchZoom, 1.25 * 1.12, 0.0001))
    var pageDown = KeyEvent{kind: .Pressed, key: .PageDown}
    roll.sendEvent(ref pageDown)
    let pageDownPosition = roll.scroll.scrollPosition().y
    Swag.require(pageDown.accepted and pageDownPosition > 0)
    var pageUp = KeyEvent{kind: .Pressed, key: .PageUp}
    roll.sendEvent(ref pageUp)
    Swag.require(pageUp.accepted and roll.scroll.scrollPosition().y == 0)

    roll.applyPitchZoom(0)
    Swag.require(roll.pitchZoom == 0.5)
    roll.zoomToFit()
    Swag.require(roll.pitchZoom == 1 and roll.scroll.scrollPosition().y == 0)
}

#test
{
    let previousSettings = Midi.g_ViewerSettings
    defer Midi.g_ViewerSettings = previousSettings
    Midi.g_ViewerSettings = {}
    var host: Testing.HeadlessHost
    host.setup(800, 520)
    defer discard catch host.app.setLanguage(ReferenceLanguage)

    var session = openTestViewer(Midi.viewerPlugin(), ref host.root, midiZoomFixturePath())
    let viewer  = assume cast(*Midi.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref viewer.load)
    Swag.require(viewer.roll.pitchLabel(60) == "C4" and viewer.roll.keyboardWidth == 72)
    Swag.require(viewer.zoomLabel.toolTip == Midi.texts().ui_ZoomMenu)

    viewer.setPitchLabelMode(.MidiNumber)
    Swag.require(viewer.roll.pitchLabelMode == .MidiNumber and viewer.roll.pitchLabel(60) == "60")
    Swag.require(Midi.g_ViewerSettings.pitchLabelMode == .MidiNumber)
    host.activateOptionRowWhenShown(Midi.texts().ui_ByPitch)
    viewer.showOptions()
    Swag.require(viewer.roll.mode == .Pitches)
    host.activateOptionRowWhenShown(Midi.texts().ui_KeyboardWidth)
    host.thenActivateOptionRow(Midi.texts().ui_KeyboardCompact)
    viewer.showOptions()
    Swag.require(viewer.roll.keyboardWidth == 56)
    viewer.setKeyboardWidthMode(2)
    Swag.require(viewer.roll.keyboardWidth == 112 and Midi.g_ViewerSettings.keyboardWidthMode == 2)
    host.activateOptionRowWhenShown(Midi.texts().ui_ScaleHighlight)
    host.thenActivateOptionRow(Midi.texts().ui_On)
    viewer.showOptions()
    Swag.require(viewer.roll.scaleHighlight and Midi.g_ViewerSettings.scaleHighlight)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    var options: OptionSheet.Page
    viewer.describeOptions(ref options)
    Swag.require(options.rows[3].kind == .Choice and options.rows[3].checked)
    Swag.require(options.rows[4].value == "Nombres MIDI" and
                 options.rows[5].value == "Large" and
                 options.rows[6].value == "Activée")
    Swag.require(viewer.zoomLabel.toolTip == Midi.texts().ui_ZoomMenu)
    expect host.app.setLanguage(ReferenceLanguage)
}

// A score too long to fit even at the smallest zoom stays fitted when a zoom-out step at that
// limit changes nothing, so the roll keeps following the window instead of freezing its scale.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "MThd"))
    bytes.add([0_u8, 0, 0, 6, 0, 0, 0, 1, 1, 0xE0])
    bytes.add(cast([..] const u8, "MTrk"))
    bytes.add([0_u8, 0, 0, 15])
    bytes.add([0_u8, 0x90, 60, 100])
    bytes.add([0x81_u8, 0x80, 0x80, 0x00, 0x80, 60, 0])
    bytes.add([0_u8, 0xFF, 0x2F, 0])
    let fileName = Gui.Testing.tempFilePath("scope-midi-long-", ".mid")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())
    var document = expect Midi.loadDocument(fileName)

    var host: Testing.HeadlessHost
    host.setup(900, 600)
    let roll = Midi.RollView.create(ref host.root, #move document)
    host.root.applyLayout()
    roll.refreshLayout()
    Swag.require(roll.fit and not roll.canZoomOut())
    let smallest = roll.zoom

    roll.zoomOut()
    Swag.require(roll.fit and roll.zoom == smallest)
    host.mouseWheel(roll.surfaceRect().center(), -120, .Control)
    Swag.require(roll.fit and roll.zoom == smallest)

    // A key step and a wheel notch scale the timeline as the picture and PDF views scale theirs.
    roll.zoomIn()
    Swag.require(not roll.fit and Math.isEqualEpsilon(roll.zoom, smallest * 1.25, 0.0001))
    host.mouseWheel(roll.surfaceRect().center(), 120, .Control)
    Swag.require(Math.isEqualEpsilon(roll.zoom, smallest * 1.25 * 1.12, 0.0001))
}

func pitchZoomAction(window: *ViewerWindow, id: string)->maybe *const Lens.Entry
{
    for section in window.lens.results.sections where section
    {
        for ref entry in section.entries where entry.bindId == id
        {
            return entry
        }
    }

    return null
}

// The lens, the score's keys and the wheel agree on the presentation and zoom limits.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, midiZoomFixturePath(), false)
    let viewer = assume cast(*Midi.Panel, window.currentView)
    completeViewerBackgroundLoad(ref host, ref viewer.load)
    let roll = viewer.roll
    expect host.app.setLanguage(ReferenceLanguage)
    defer expect host.app.setLanguage(ReferenceLanguage)

    const Actions = [
        {title: ">Zoom In Vertically", id: "scope.midi.zoomPitchIn",
         key: Input.Key.OemPlus, alternate: Input.Key.Add, undo: Input.Key.Subtract,
         zoom: 1.25_f32, limit: 8.0_f32, wheel: 120_s32},
        {title: ">Zoom Out Vertically", id: "scope.midi.zoomPitchOut",
         key: Input.Key.OemMinus, alternate: Input.Key.Subtract, undo: Input.Key.Add,
         zoom: 0.8_f32, limit: 0.5_f32, wheel: -120_s32}]

    Swag.require(roll.showsTrackLanes())
    for action in Actions
    {
        window.lens.open(action.title)
        Swag.require(pitchZoomAction(window, action.id)!.disabled)
        window.lens.close()
        roll.setFocus()
        host.keyPress(action.key, .CtrlShift)
        host.mouseWheel(roll.surfaceRect().center(), action.wheel, .CtrlShift)
        Swag.require(roll.pitchZoom == 1)
    }

    roll.setMode(.Pitches)
    roll.applyZoom(1)
    let timelineZoom = roll.zoom
    for action in Actions
    {
        roll.applyPitchZoom(1)
        window.lens.open(action.title)
        let entry = unwrap window.lens.chosenEntry()
        Swag.require(entry.bindId == action.id and not entry.disabled)
        Swag.require(entry.defaultKey.key == action.key and entry.defaultKey.modifiers == .CtrlShift)
        Swag.require(entry.alternateDefaultKey.key == action.alternate and entry.alternateDefaultKey.modifiers == .CtrlShift)
        window.lens.runChosen()
        Swag.require(Math.isEqualEpsilon(roll.pitchZoom, action.zoom, 0.0001) and roll.zoom == timelineZoom)
        roll.setFocus()
        host.keyPress(action.undo, .CtrlShift)
        Swag.require(Math.isEqualEpsilon(roll.pitchZoom, 1, 0.0001))

        roll.applyPitchZoom(action.limit)
        window.lens.open(action.title)
        Swag.require(pitchZoomAction(window, action.id)!.disabled)
        window.lens.close()
        roll.setFocus()
        host.keyPress(action.key, .CtrlShift)
        host.mouseWheel(roll.surfaceRect().center(), action.wheel, .CtrlShift)
        Swag.require(roll.pitchZoom == action.limit and roll.zoom == timelineZoom)
    }

    roll.applyPitchZoom(1)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    window.lens.open(">Réduire le zoom vertical")
    let entry = unwrap window.lens.chosenEntry()
    Swag.require(entry.bindId == "scope.midi.zoomPitchOut" and not entry.disabled)
    window.lens.runChosen()
    Swag.require(Math.isEqualEpsilon(roll.pitchZoom, 0.8, 0.0001))
}
