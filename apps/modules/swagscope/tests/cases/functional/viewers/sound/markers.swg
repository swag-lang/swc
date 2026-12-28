#global private

using Core, Gui, Audio, Viewers

internal struct TestMarker
{
    frame: u32
    label: string
}

// A sampler loop, with its last frame as the format states it.
internal struct TestLoop
{
    start, last: u32
    mode:        u32
}

func addU32(bytes: *Array!{u8}, value: u32)
{
    for index in 4
    {
        bytes.add(Math.byteAt(value, index))
    }
}

func addChunk(bytes: *Array!{u8}, kind: string, content: [..] const u8)
{
    bytes.add(cast([..] const u8, kind))
    addU32(bytes, cast(u32, content.count))
    bytes.add(content)
    if content.count & 1
    {
        bytes.add(0)
    }
}

// Adds a cue list with its labels, and a sampler chunk, to a WAVE file.
internal func markedWav(wav: Array!{u8}, markers: [..] const TestMarker, loops: [..] const TestLoop)->Array!{u8}
{
    var result = wav
    if result.count & 1
    {
        result.add(0)
    }

    if markers.count
    {
        var cues, list: Array!{u8}
        addU32(ref cues, cast(u32, markers.count))
        list.add(cast([..] const u8, "adtl"))
        for marker, index in markers
        {
            let id = cast(u32, index + 1)
            for field in [id, 0_u32, 0x6174_6164, 0, 0, marker.frame]
            {
                addU32(ref cues, field)
            }

            if marker.label.count
            {
                var label: Array!{u8}
                addU32(ref label, id)
                label.add(cast([..] const u8, marker.label))
                label.add(0)
                addChunk(ref list, "labl", label.toSlice())
            }
        }

        addChunk(ref result, "cue ", cues.toSlice())
        addChunk(ref result, "LIST", list.toSlice())
    }

    if loops.count
    {
        var sampler: Array!{u8}
        sampler.resize(28)
        addU32(ref sampler, cast(u32, loops.count))
        addU32(ref sampler, 0)
        for loop, index in loops
        {
            for field in [cast(u32, index + 1), loop.mode, loop.start, loop.last, 0, 0]
            {
                addU32(ref sampler, field)
            }
        }

        addChunk(ref result, "smpl", sampler.toSlice())
    }

    let size = cast(u32, result.count - 8)
    for index in 4
    {
        result[4 + index] = Math.byteAt(size, index)
    }

    return result
}

// Four seconds of silence at 8 kHz.
func quietWav()->Array!{u8}
{
    var samples: Array!{s16}
    samples.resize(32_000)
    return pcm16Wav(samples.toSlice())
}

func openMarkedWindow(host: *Testing.HeadlessHost, fileName: string)->struct { window: *ViewerWindow, sound: *Sound.Panel }
{
    let window = framedViewerWindow(host, fileName, false)
    let sound  = expect cast(*Sound.Panel, window.currentView)
    waitForSoundOpen(host, sound)
    window.viewerFocusTarget()?.setFocus()
    return {window, sound}
}

func readMarkers(view: *Sound.Panel)->Sound.MarkersReport
{
    var catalog: Commands.Catalog
    expect view.registerViewCommands(ref catalog, "Sound")
    var report: Sound.MarkersReport
    expect catalog.run("scope.sound", Sound.SoundCommands.ReadMarkers, [], func|result = ref report|(value) fail
    {
        deref result = try cast(Sound.MarkersReport, value)
    })
    return report
}

func clickWave(host: *Testing.HeadlessHost, wave: *Sound.WaveformView, position: Math.Point)
{
    let corner = wave.surfaceRect()
    var point  = Math.Point{corner.x + position.x, corner.y + position.y}
    wave.surface!.surfaceToScreen(ref point)
    host.click(point)
}

// Returns whether the wave offers the row of the loops or of the labels.
func hasMarkRows(sound: *Sound.Panel)->bool
{
    let rows = sound.waveform.markRowsHeight(sound.waveform.clientRect().height)
    return rows.loops > 0 or rows.labels > 0
}

// The markers of a file are reached by key, by the lens and by their label, each on its exact frame.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let fileName = Gui.Testing.tempFilePath("scope-sound-markers-", ".wav")
    defer discard catch File.delete(fileName)
    const Marks: [4] TestMarker = [{20_001, "Chorus"}, {4_003, "Verse"}, {12_345, ""}, {40_000, "Outside"}]
    let wav = markedWav(quietWav(), Marks, [])
    expect File.writeAllBytes(fileName, wav.toSlice())

    var host: Testing.HeadlessHost
    let {window, sound} = openMarkedWindow(ref host, fileName)
    expect host.app.setLanguage(ReferenceLanguage)
    const Frames = [4_003_u64, 12_345, 20_001]
    Swag.require(sound.landmarks.count == 3 and sound.marks.loops.isEmpty())
    Swag.require(sound.landmarks[0].label == "Verse" and sound.landmarks[2].label == "Chorus")
    Swag.require(sound.landmarks[1].source == .Embedded and sound.landmarks[1].id == 3)
    Swag.require(sound.marks.hasOmitted and not sound.marks.isDamaged)
    sound.refreshDetails()
    Swag.require(Utf8.contains(sound.details.toString(), "3 markers · some markers left out"), sound.details)

    for frame in Frames
    {
        host.keyPress(.PageDown)
        Swag.require(sound.voice!.playbackSampleFrame() == frame and not sound.playing)
    }

    host.keyPress(.PageDown)     // Nothing ahead.
    Swag.require(sound.playbackFrame() == Frames[2])
    for frame in reversed([Frames[0], Frames[1]])
    {
        host.keyPress(.PageUp)
        Swag.require(sound.playbackFrame() == frame)
    }

    // A tool names a marker by the number that the lens uses.
    sound.sendCommandEvent(Sound.SoundCommands.GoToLandmark, "position: 3")
    Swag.require(sound.playbackFrame() == Frames[2])
    window.lens.open("Verse")
    window.lens.runChosen()
    Swag.require(sound.playbackFrame() == Frames[0])

    // The label under the bars goes to its marker. A marker without a name only has its line.
    host.settleAnimations(window, 4)
    discard host.render(ref host.surfaceWnd)
    Swag.require(sound.waveform.labels.count == 2 and sound.waveform.labels[1].landmark == 2)
    let label = sound.waveform.labels[1].area
    clickWave(ref host, sound.waveform, label.center())
    Swag.require(sound.playbackFrame() == Frames[2])

    let report = readMarkers(sound)
    Swag.require(report.ready and
                 report.hasOmitted and
                 report.sampleRate == 8_000 and
                 report.frameCount == 32_000)
    Swag.require(report.markers.count == 3 and report.loops.isEmpty() and not report.loopEnd)
    for frame, index in Frames
    {
        Swag.require(report.markers[index].index == index + 1 and report.markers[index].frame == frame)
    }
}

// A loop of the file repeats its exact frames until it is stopped, whatever starts it.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let fileName = Gui.Testing.tempFilePath("scope-sound-loops-", ".wav")
    defer discard catch File.delete(fileName)
    const Loops: [4] TestLoop = [{8_001, 8_999, 0}, {16_000, 31_999, 1}, {20_000, 20_099, 0}, {30_000, 33_000, 0}]
    let wav = markedWav(quietWav(), [], Loops)
    expect File.writeAllBytes(fileName, wav.toSlice())

    var host: Testing.HeadlessHost
    let {window, sound} = openMarkedWindow(ref host, fileName)
    expect host.app.setLanguage(ReferenceLanguage)
    Swag.require(sound.marks.loops.count == 3 and sound.marks.hasOmitted and sound.landmarks.isEmpty())
    Swag.require(sound.loopStart < 0 and not sound.playing)     // Opening a file repeats nothing.

    // The key takes the next loop, and the voice repeats it without any help.
    host.keyPress(.L)
    let voice = unwrap sound.voice
    Swag.require(sound.playing and voice.isPlaying() and voice.playbackSampleFrame() == 8_001)
    let range = voice.loopRange()
    Swag.require(range.start == 8_001 and range.end == 9_000 and sound.activeLoop() == 0)
    Swag.require(sound.goToSampleFrame(8_999) and sound.repeats() and not sound.followLoop())
    Swag.require(sound.goToSampleFrame(9_000) and not sound.repeats() and sound.followLoop())
    Swag.require(voice.playbackSampleFrame() == 8_001 and sound.backHistory.count == 1)     // The way in, not the way back.

    // Playback inside of a loop goes on from where it stands, and the key then stops the loop.
    Swag.require(sound.goToSampleFrame(8_500))
    host.keyPress(.L)
    Swag.require(sound.playing and
                 sound.loopStart < 0 and
                 not voice.loopRange().end and
                 voice.playbackSampleFrame() == 8_500)
    host.keyPress(.L)
    Swag.require(voice.loopRange().end == 9_000 and voice.playbackSampleFrame() == 8_500)

    // A loop up to the last frame is no end of the recording.
    sound.sendCommandEvent(Sound.SoundCommands.PlayLoop, "loop: 2")
    Swag.require(sound.activeLoop() == 1 and
                 voice.loopRange().end == 32_000 and
                 voice.playbackSampleFrame() == 16_000)
    Swag.require(sound.repeats())
    sound.sendCommandEvent(Sound.SoundCommands.PlayLoop, "loop: 2")     // A tool can ask twice.
    Swag.require(sound.activeLoop() == 1 and sound.playing)

    window.lens.open("Loop 1")
    let entry = unwrap window.lens.chosenEntry()
    Swag.require(entry.title == "Loop 1 · 1.000–1.125 s", entry.title)
    window.lens.runChosen()
    Swag.require(sound.activeLoop() == 0 and voice.playbackSampleFrame() == 8_001)

    // The line under the bars plays the shortest loop at that place, and stops the one that plays.
    host.settleAnimations(window, 4)
    discard host.render(ref host.surfaceWnd)
    let wave = sound.waveform
    let at   = Math.Point{wave.clientRect().width * 20_050 / 32_000, wave.loopsArea.center().y}
    clickWave(ref host, wave, at)
    Swag.require(sound.activeLoop() == 2 and voice.playbackSampleFrame() == 20_000)
    Swag.require(sound.loopText() == "loop 2.500–2.513 s", sound.loopText())
    clickWave(ref host, wave, at)
    Swag.require(sound.activeLoop() == Sound.NoMark and not voice.loopRange().end)

    sound.sendCommandEvent(Sound.SoundCommands.PlayLoop, "loop: 1")
    let report = readMarkers(sound)
    Swag.require(report.loops.count == 3 and report.loopStart == 8_001 and report.loopEnd == 9_000)
    Swag.require(report.loops[0].isActive and
                 not report.loops[1].isActive and
                 report.loops[1].mode == .Alternating)
    Swag.require(report.loops[1].startFrame == 16_000 and
                 report.loops[1].endFrame == 32_000 and
                 report.loops[2].id == 3)
    sound.stopPlayback()
}

// A passage marked while listening repeats its exact frames too, from the frame that was heard.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let fileName = Gui.Testing.tempFilePath("scope-sound-passage-", ".wav")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, quietWav().toSlice())
    var host: Testing.HeadlessHost
    let sound = openMarkedWindow(ref host, fileName).sound
    Swag.require(sound.goToSampleFrame(12_347))
    sound.setLoopStart()
    Swag.require(sound.goToSampleFrame(12_901))
    sound.setLoopEnd()
    let range = sound.voice!.loopRange()
    Swag.require(range.start == 12_347 and range.end == 12_901)
    sound.clearLoop()
    Swag.require(not sound.voice.loopRange().end)
}

// A file without marks keeps the page it had, and damaged marks leave a sound that plays.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let plainName = Gui.Testing.tempFilePath("scope-sound-plain-", ".wav")
    let badName   = Gui.Testing.tempFilePath("scope-sound-damaged-", ".wav")
    defer discard catch File.delete(plainName)
    defer discard catch File.delete(badName)
    expect File.writeAllBytes(plainName, quietWav().toSlice())
    var damaged = markedWav(quietWav(), [TestMarker{100, "Lost"}], [])
    let cue     = 44 + 64_000 + 8
    Swag.require(damaged[cue] == 1)
    damaged[cue] = 200     // The chunk holds one point.
    expect File.writeAllBytes(badName, damaged.toSlice())

    scope {
        var host: Testing.HeadlessHost
        let {window, sound} = openMarkedWindow(ref host, plainName)
        expect host.app.setLanguage(ReferenceLanguage)
        Swag.require(not sound.marks.isDamaged and not hasMarkRows(sound))
        window.lens.open(">Loop")
        for section in window.lens.results.sections where section
        {
            for ref entry in section.entries
            {
                Swag.require(entry.bindId != Sound.SoundCommands.PlayLoop)
            }
        }

        window.lens.close()
        window.viewerFocusTarget()?.setFocus()
        host.keyPress(.L)
        host.keyPress(.PageDown)
        Swag.require(not sound.playing and not sound.playbackFrame())
        let report = readMarkers(sound)
        Swag.require(report.ready and not report.isDamaged and report.markers.isEmpty() and report.loops.isEmpty())
    }

    var host: Testing.HeadlessHost
    let sound = openMarkedWindow(ref host, badName).sound
    expect host.app.setLanguage(ReferenceLanguage)
    sound.refreshDetails()
    Swag.require(sound.marks.isDamaged and sound.landmarks.isEmpty() and not hasMarkRows(sound))
    Swag.require(Utf8.contains(sound.details.toString(), "damaged markers ignored"), sound.details)
    Swag.require(sound.duration == 4 and readMarkers(sound).isDamaged)
    sound.togglePlayback()
    Swag.require(sound.playing and sound.voice!.isPlaying())
    sound.stopPlayback()
}

// A file can hold more marks than anyone can use. The first ones by position stay.
#test
{
    var source: SoundMarkers
    for index in Sound.MaxFileMarkers + 10
    {
        source.markers.add({id: cast(u32, index), position: 100_000 - index})
    }

    source.loops.add({id: 1, start: 10, end: 100_001})     // One frame too long, as some writers state it.
    source.loops.add({id: 2, start: 20, end: 100_002})
    let marks = Sound.FileMarks.create(ref source, 1_000, 100_000)
    Swag.require(marks.landmarks.count == Sound.MaxFileMarkers and marks.hasOmitted)
    Swag.require(marks.landmarks[0].id == Sound.MaxFileMarkers + 9 and marks.landmarks[0].id > marks.landmarks[1].id)
    Swag.require(marks.loops.count == 1 and marks.loops[0].end == 100_000)
}

// The chapters of an audio book are markers, with the length of each one.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    for name in ["m4b/chapters.m4b", "mka/chapters.mka"]
    {
        var host: Testing.HeadlessHost
        let {window, sound} = openMarkedWindow(ref host, scopeTestFixturePath(name))
        expect host.app.setLanguage(ReferenceLanguage)
        const Titles = ["Opening", "Crossing", "Landing"]
        const Starts = [0_u64, 8_000, 20_000]
        let report = readMarkers(sound)
        Swag.require(report.markers.count == 3 and not report.hasOmitted and report.sampleRate == 8_000, name)
        for title, index in Titles
        {
            let marker = ref report.markers[index]
            Swag.require(marker.label == title and marker.source == .Embedded and marker.frame == Starts[index], name)
            Swag.require(marker.frameCount == (index ? 12_000 : 8_000), name)
        }

        // They are reached like any marker, by key, by name and under the wave.
        host.keyPress(.PageDown)
        Swag.require(sound.playbackFrame() == Starts[1])
        window.lens.open("Landing")
        window.lens.runChosen()
        Swag.require(sound.playbackFrame() == Starts[2])
        host.settleAnimations(window, 4)
        discard host.render(ref host.surfaceWnd)
        Swag.require(sound.waveform.labels.count == 3)
    }
}

// Chapters that start after the sound are left out, and the last one ends with it.
#test
{
    var chapters: Film.ChapterMarks
    chapters.editions.add({})
    for start in [0.0_f64, 1.5, 9.0]
    {
        chapters.editions[0].add({startSeconds: start, endSeconds: start + 5})
    }

    var marks: Sound.FileMarks
    marks.addChapters(ref chapters, 1_000, 2_000)
    Swag.require(marks.landmarks.count == 2 and marks.hasOmitted)
    Swag.require(marks.landmarks[1].seconds == 1.5 and marks.landmarks[1].frameCount == 500)

    // A sound of no known rate has no place for them.
    marks = {}
    marks.addChapters(ref chapters, 0, 0)
    Swag.require(marks.landmarks.isEmpty())
}
