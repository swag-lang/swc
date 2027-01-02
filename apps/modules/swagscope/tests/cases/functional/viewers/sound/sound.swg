#global private

using Core, Pixel, Gui, Audio, Viewers

const TinyWav: [48] u8 = [
    0x52, 0x49, 0x46, 0x46, 0x28, 0x00, 0x00, 0x00,
    0x57, 0x41, 0x56, 0x45, 0x66, 0x6D, 0x74, 0x20,
    0x10, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00,
    0x40, 0x1F, 0x00, 0x00, 0x40, 0x1F, 0x00, 0x00,
    0x01, 0x00, 0x08, 0x00, 0x64, 0x61, 0x74, 0x61,
    0x04, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0x80]

func requireSoundSeekLensMatchesButtons(view: *Sound.Panel, theme: *Theme)
{
    var results = Testing.lensResults("Sound")
    var entries = Viewer.LensEntries.create(ref results, "Sound", theme)
    view.describeLens(ref entries)
    var foundBackward = false
    var foundForward  = false
    for ref entry in results.sections[0]!.entries
    {
        if entry.title == appStrings().cmd_SeekBackward
        {
            Swag.require(entry.disabled == not view.backwardButton.isEnabled())
            foundBackward = true
        }
        else if entry.title == appStrings().cmd_SeekForward
        {
            Swag.require(entry.disabled == not view.forwardButton.isEnabled())
            foundForward = true
        }
    }

    Swag.require(foundBackward and foundForward)
}

// Builds a 16-bit mono WAV whose loudness moves the way real material does, so the picture the
// plot is judged on shows what the plot is for: bursts that decay, a transient above the body of
// each one, and silences between them.
internal func previewWav()->Array!{u8}
{
    const SampleRate  = 11_025_u64
    const FrameCount  = SampleRate * 2 + SampleRate / 2
    const PayloadSize = FrameCount * 2

    var result: #returntype
    result.resize(44 + PayloadSize)
    for value, index in TinyWav[0 until 44]
    {
        result[index] = value
    }

    writeU32(ref result, 4, cast(u32, 36 + PayloadSize))
    result[22] = 1                                          // One channel.
    writeU32(ref result, 24, cast(u32, SampleRate))         // Frames per second.
    writeU32(ref result, 28, cast(u32, SampleRate * 2))     // Bytes per second.
    result[32] = 2                                          // Bytes per frame.
    result[34] = 16                                         // Bits per sample.
    writeU32(ref result, 40, cast(u32, PayloadSize))

    for frame in FrameCount
    {
        let seconds  = cast(f32, frame) / cast(f32, SampleRate)
        let burst    = cast(u64, seconds * 4)
        let inBurst  = seconds * 4 - cast(f32, burst)
        var envelope = 0_f32
        if inBurst < 0.72
        {
            envelope = (1 - inBurst / 0.72) * (0.35 + 0.16 * cast(f32, burst % 5))
        }

        // The carrier alone would make peak and body the same reading. The click on the first
        // frames of a burst is what separates them, which is the whole point of the two weights.
        let carrier   = Math.sin(seconds * (520 + 90 * cast(f32, burst)) * 6.2831855)
        let click     = inBurst < 0.01 ? (frame & 1 ? 0.9_f32 : -0.9) : 0
        let value     = Math.clamp(carrier * envelope + click * envelope, -1, 1)
        let quantized = cast(s16, value * 32_000)
        writeU16(ref result, 44 + frame * 2, cast #bit (u16, quantized))
    }

    return result
}

func waveformFixturePath()->String => scopeTestFixturePath("txt/waveform-samples.txt")

func writeU16(bytes: *Array!{u8}, offset: u64, value: u16)
{
    bytes[offset]     = cast(u8, value & 0xFF)
    bytes[offset + 1] = cast(u8, value >> 8)
}

func writeU32(bytes: *Array!{u8}, offset: u64, value: u32)
{
    bytes[offset]     = cast(u8, value & 0xFF)
    bytes[offset + 1] = cast(u8, ((value >> 8) & 0xFF))
    bytes[offset + 2] = cast(u8, ((value >> 16) & 0xFF))
    bytes[offset + 3] = cast(u8, ((value >> 24) & 0xFF))
}

internal func finishWaveform(view: *Sound.Panel)
{
    view.waveformTask.wait()
    view.syncWaveform()
}

internal func waitForSoundOpen(host: *Testing.HeadlessHost, view: *Sound.Panel)
{
    view.openTask.wait()
    host.pump()
    Swag.require(view.openFinished)
}

func markSoundOpenFailure(wnd: *Wnd, _: string)
{
    let failed = cast(*bool, unwrap wnd.userData)
    deref failed = true
}

#test
{
    destroyEngine()
    Swag.require(Sound.acquireEngine(.NoSound))
    Swag.require(isEngineCreated())
    Swag.require(Sound.acquireEngine(.NoSound))

    Sound.releaseEngine()
    Swag.require(isEngineCreated())
    Sound.releaseEngine()
    Swag.require(not isEngineCreated())
    Swag.require(Sound.durationText(0.25) == "250 ms")
    Swag.require(Sound.durationText(2.5) == "2.50 s")
    Swag.require(Viewer.timeText(5.9) == "0:05")
    Swag.require(Viewer.timeText(65.9) == "1:05")
    Swag.require(Viewer.timeText(3_665.0) == "1:01:05")
    Swag.require(Viewer.timeRangeText(5, 65) == "0:05 / 1:05")
    Swag.require(Viewer.timeRangeText(0, 0.5) == "0:00 / 0:01")
}

// A WAV decoder refusal crosses the progressive viewer boundary without blocking its creator.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-sound-", ".wav")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, "not a WAV")

    var host: Testing.HeadlessHost
    host.setup(640, 420)

    var failed: bool
    var result = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root, services: {reportFailure: ref markSoundOpenFailure})
    Swag.require(result.view != null and result.commands != null)
    Swag.require(result.isLoading != null and result.needsLoadingOverlay != null)
    let view = assume cast(*Sound.Panel, result.view)
    view.userData = ref failed
    Swag.require(result.isLoading() and result.needsLoadingOverlay())
    waitForSoundOpen(ref host, view)
    Swag.require(failed and not view.opened)
}

#test
{
    let fileName = Gui.Testing.tempFilePath("scope-sound-", ".wav")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, TinyWav)

    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    defer discard catch host.app.setLanguage(ReferenceLanguage)

    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 80, 36})
    var result   = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: commands)
    Swag.require(result.view != null)
    Swag.require(result.commands != null and result.isLoading != null and result.needsLoadingOverlay != null)
    let view = assume cast(*Sound.Panel, result.view)
    Swag.require(result.isLoading() and result.needsLoadingOverlay())
    requireSoundSeekLensMatchesButtons(view, host.theme)
    waitForSoundOpen(ref host, view)
    Swag.require(not result.needsLoadingOverlay())
    Swag.require(view.engineReady and view.playButton.isEnabled())
    Swag.require(view.backwardButton.icon.isValid() and view.forwardButton.icon.isValid())
    requireSoundSeekLensMatchesButtons(view, host.theme)
    Swag.require(view.volumeControl.muteButton.icon.isValid() and view.volumeControl.muteButton.flags.has(.Toggle))
    Swag.require(not view.sound.isDataPreloaded())
    Swag.require(view.waveform.samples.count == 4)
    finishWaveform(view)
    Swag.require(not result.isLoading())
    Swag.require(view.waveform.readyCount == 4)
    Swag.require(view.timeline.isEnabled() and view.timeLabel.text() == "0:00 / 0:01")

    // A second file opened after the engine exists must decode exactly like the first one: a
    // failure swallowed inside the engine on its way out of the module would leave every waveform
    // but the first one empty.
    let replacementCommands = Wnd.create!{Wnd}(ref host.root, {0, 0, 80, 36})
    var replacementResult   = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: replacementCommands)
    Swag.require(replacementResult.view != null)
    let replacement = assume cast(*Sound.Panel, replacementResult.view)
    waitForSoundOpen(ref host, replacement)
    finishWaveform(replacement)
    Swag.require(replacement.engineReady and replacement.playButton.isEnabled())
    Swag.require(replacement.waveform.samples.count == view.waveform.samples.count)
    Swag.require(replacement.duration == view.duration)
    Swag.require(replacement.details == view.details)

    // Who made the recording stands under its name on the page; the readings say how it is stored.
    view.tags.albumArtist = "Various Artists"
    view.tags.year        = "1999"
    view.refreshDetails()
    Swag.require(view.credits() == "Various Artists · 1999" and not Utf8.contains(view.details.toString(), "Various Artists"))

    // The information sheet gives every tag the file names, the track and the genre among them.
    view.tags.track = "4/12"
    view.tags.genre = "Ambient"
    view.tags.oggComments.add({name: "DESCRIPTION", value: "A recording description"})
    view.tags.oggComments.add({name: "Comment", value: "Another authored value"})
    view.tags.skippedOggComments = 2
    view.tags.flacComments.add({name: "Software", value: "Edison"})
    view.tags.flacComments.add({name: "COMMENTS", value: "Recorded on 11/25/2014 in Edison."})
    view.tags.skippedFlacComments = 1
    view.tags.broadcastWave       = {
        present: true,
        originator: "ZOOM F4",
        originationDate: "2018-09-22",
        originationTime: "13-31-09",
        timeReference: 2_018_019,
        version: 1}
    let sheet = InfoSheet.create(ref host.root)
    view.describeInformation(sheet)
    let information = sheet.text()
    Swag.require(Utf8.contains(information, "Tags\nAlbum artist\nVarious Artists\nYear\n1999\nTrack\n4/12\nGenre\nAmbient"), information)
    Swag.require(Utf8.contains(information, "Broadcast Wave\nOriginator\nZOOM F4\nOrigination Date\n2018-09-22\nOrigination Time\n13-31-09\nTime Reference (Frames)\n2018019\nBWF Version\n1"), information)
    Swag.require(Utf8.contains(information, "Ogg Source Comments\nDESCRIPTION\nA recording description\nComment\nAnother authored value\nOgg comments omitted · 2"), information)
    Swag.require(Utf8.contains(information, "FLAC Source Comments\nSoftware\nEdison\nCOMMENTS\nRecorded on 11/25/2014 in Edison.\nFLAC comments omitted · 1"), information)
    view.tags = {}
    view.refreshDetails()
    Swag.require(view.credits().isEmpty())

    view.togglePlayback()
    Swag.require(view.playing and view.voice != null)

    let voice  = view.voice
    let oldTip = String.from(view.playButton.toolTip)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(view.playButton.toolTip == Sound.texts().ui_TipPause and view.playButton.toolTip != oldTip)
    Swag.require(view.stopButton.toolTip == Sound.texts().ui_TipStop)
    Swag.require(view.volumeControl.slider.toolTip == appStrings().ui_Volume)
    Swag.require(view.playing and view.voice == voice)
    Swag.require(view.details == Format.toString(Sound.texts().ui_Details, view.sound.sampleRateHz(), Sound.channelCountText(view.sound.numChannels()), view.sound.sampleStorageBits()))
    expect host.app.setLanguage(ReferenceLanguage)
    host.notify(.LanguageChanged)
    Swag.require(view.playButton.toolTip == oldTip and view.playing and view.voice == voice)
    view.seekSeconds(view.duration * 0.5)
    Swag.require(view.voice.playbackSampleFrame() == 2)
    view.setVolume(0.4)
    Swag.require(Math.isEqualEpsilon(expect view.voice.volume(), 0.4, 0.001))
    view.setMuted(true)
    Swag.require(view.muted and view.volumeControl.muteButton.isChecked)
    Swag.require(Math.isEqualEpsilon(expect view.voice.volume(), 0, 0.001))
    view.setMuted(false)
    Swag.require(Math.isEqualEpsilon(expect view.voice.volume(), 0.4, 0.001))

    // A player the reader switches away from pauses, and is still paused when it comes back.
    view.hide()
    Swag.require(not view.playing)
    view.show()
    Swag.require(not view.playing)
    view.togglePlayback()
    Swag.require(view.playing)

    view.togglePlayback()
    Swag.require(not view.playing)
    var reading: ViewerReadingState
    reading.capture(ref result, "sound", "")
    view.stopPlayback()
    view.setVolume(1)
    Swag.require(view.elapsed == 0)
    reading.applySettings(ref result)
    let restored = reading.restore(ref result)
    Swag.require(restored and not view.playing)
    Swag.require(Math.isEqualEpsilon(view.elapsed, cast(f32, reading.seconds), 0.00001))
    Swag.require(view.volume == 0.4 and not view.muted)
    Swag.require(Math.isEqualEpsilon(view.volumeControl.slider.value(), 0.4, 0.001))
}

// Reduces interleaved `samples` of `channels` channels to `pointCount` points in one chunk, the
// way the viewer's worker reduces each chunk the decoder hands it.
func reduceWaveform(samples: [..] const s16, channels: u32, pointCount: u64)->Array!{Sound.WaveformPoint}
{
    var result: Array!{Sound.WaveformPoint}
    result.resize(pointCount)
    var reducer = Sound.WaveformReducer{ref result, samples.count / channels, pointCount, channels}
    reducer.gatherChannelPeaks = channels == 2
    reducer.consume(samples)
    reducer.finish()
    Swag.require(reducer.readyCount == pointCount)
    return result
}

// A payload is named the way its specification spells it, in the sheet of a recording as in the
// sound tracks of a film.
#test
{
    Swag.require(Sound.encodingText(.Pcm16) == "PCM 16-bit" and Sound.encodingText(.Float32) == "PCM float32")
    Swag.require(Sound.encodingText(.Ac3) == "AC-3" and Sound.encodingText(.Eac3) == "E-AC-3")
    Swag.require(Sound.encodingText(.Dts) == "DTS" and
                 Sound.encodingText(.Flac) == "FLAC" and
                 Sound.encodingText(.Mp3) == "MP3" and
                 Sound.encodingText(.Mp2) == "MP2")
    Swag.require(Sound.encodingText(.Vorbis) == "Vorbis" and
                 Sound.encodingText(.Opus) == "Opus" and
                 Sound.encodingText(.AdpcmIma) == "IMA ADPCM")
}

// One point per frame reads the level of that frame, whatever its sign.
#test
{
    var samples: Array!{s16}
    let fixture = expect File.readAllText(waveformFixturePath())
    for line in Tokenize.split(fixture, '\n'_u8)
    {
        let text = Latin1.trim(line)
        if not text.count or text[0] == '#'
        {
            continue
        }

        let value = expect StrConv.toF64(text)
        samples.add(cast(s16, Math.clamp(Math.round(value * 32768), -32768, 32767)))
    }

    let points = reduceWaveform(samples.toSlice(), 1, samples.count)
    Swag.require(points.count == 7)
    Swag.require(points[0].peak == 0 and points[1].peak > 0.99 and points[4].peak == 1)
    Swag.require(points[2].peak == 0.5 and points[3].peak == 0.5 and points[5].peak == 0.25)
    Swag.require(points[1].body == points[1].peak)
}

// Reduces `samples` the way the reducer once did, working out the point of every frame on its own
// from its offset, and reports in `ready` how many points it stored.
func referenceWaveform(samples: [..] const s16, channels: u32, pointCount: u64, ready: *u64)->Array!{Sound.WaveformPoint}
{
    var result: #returntype
    result.resize(pointCount)
    let frameCount = samples.count / channels
    var current    = 0_u64
    var count      = 0_u64
    var peak       = 0_f32
    var sum        = 0_f64
    for frame in frameCount
    {
        let target = Math.min(frame * pointCount / frameCount, pointCount - 1)
        if target != current
        {
            result[current] = Sound.WaveformPoint{peak: peak, body: count ? cast(f32, (sum / cast(f64, count))) : 0}
            deref ready     = current + 1
            current         = target
            peak            = 0
            sum             = 0
            count           = 0
        }

        var mixed = 0_f32
        for channel in channels
        {
            mixed += cast(f32, samples[frame * channels + channel]) / 32768
        }

        let level = Math.abs(mixed / channels)
        peak  = Math.max(peak, level)
        sum   += level
        count += 1
    }

    if count
    {
        result[current] = Sound.WaveformPoint{peak: peak, body: cast(f32, (sum / cast(f64, count)))}
        deref ready     = current + 1
    }

    return result
}

// The reducer finds the point of a frame once per point rather than once per frame. On a ratio
// that does not divide, over chunks that cut across points, and with more points than frames,
// every point still holds what the reading of each frame on its own gives.
#test
{
    var samples: Array!{s16}
    for index in 2 * 1_009
    {
        samples.add(cast(s16, cast(s64, index * 7_919 % 65_536) - 32_768))
    }

    let all = samples.toSlice()

    for shape in [{frames: 1_009_u64, points: 13_u64}, {frames: 5_u64, points: 8_u64}]
    {
        let slice    = all[0 until shape.frames * 2]
        var ready    = 0_u64
        let expected = referenceWaveform(slice, 2, shape.points, ref ready)

        var points: Array!{Sound.WaveformPoint}
        points.resize(shape.points)
        var reducer = Sound.WaveformReducer{ref points, shape.frames, shape.points, 2}
        var start   = 0_u64
        while start < shape.frames
        {
            let end = Math.min(start + 37, shape.frames)
            reducer.consume(slice[start * 2 until end * 2])
            start = end
        }

        reducer.finish()
        Swag.require(reducer.readyCount == ready)
        for point, index in points
        {
            Swag.require(point.peak == expected[index].peak and point.body == expected[index].body, Format.toString("%", index))
        }
    }
}

// One slice covering several frames reports the loudest of them and the mean of them, and the two
// are only equal when the slice is flat. Channels are mixed before either is read.
#test
{
    let mono = reduceWaveform([32767_s16, 0, 0, 0], 1, 2)
    Swag.require(mono[0].peak > 0.99 and mono[0].body > 0.49 and mono[0].body < 0.51)
    Swag.require(mono[1].peak == 0 and mono[1].body == 0)

    let stereo = reduceWaveform([16384_s16, 16384, -16384, 16384], 2, 2)
    Swag.require(stereo[0].peak == 0.5 and stereo[1].peak == 0)
    Swag.require(stereo[1].channelPeaks[0] == 0.5 and stereo[1].channelPeaks[1] == 0.5)
    let separate = reduceWaveform([-32768_s16, 0, 0, 16384, -8192, 0, 0, -8192], 2, 2)
    Swag.require(separate[0].channelPeaks[0] == 1 and separate[0].channelPeaks[1] == 0.5)
    Swag.require(separate[1].channelPeaks[0] == 0.25 and separate[1].channelPeaks[1] == 0.25)
}

// Reads a recorded sound rather than a synthesized one. Its metadata and waveform must not depend
// on whether a playback device can be opened.
#test
{
    let pacmanWav = scopeTestFixturePath("wav/pacman-beginning.wav")
    let sound     = expect SoundFile.load(pacmanWav)
    Swag.require(sound.sampleRateHz() == 11_025)
    Swag.require(sound.numChannels() == 1)
    Swag.require(sound.sampleStorageBits() == 8)
    Swag.require(sound.durationInSeconds() > 4.2 and sound.durationInSeconds() < 4.3)

    var host: Testing.HeadlessHost
    host.setup(640, 320)
    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 80, 36})
    var result   = openTestViewer(Sound.viewerPlugin(), ref host.root, pacmanWav, commandParent: commands)
    Swag.require(result.view != null)
    let view = assume cast(*Sound.Panel, result.view)
    waitForSoundOpen(ref host, view)
    Swag.require(not view.sound.isDataPreloaded())
    finishWaveform(view)
    Swag.require(view.details.indexOf("11025") != Swag.U64.Max)
    Swag.require(view.details.indexOf("8 bit") != Swag.U64.Max)
    Swag.require(view.waveform.samples.count == 4_096)
    Swag.require(view.waveform.readyCount == view.waveform.samples.count)
    Swag.require(view.waveform.duration == view.duration)
    var visible: bool
    for sample in view.waveform.samples where sample.peak > 0.05 and sample.body > 0
    {
        visible = true
        break
    }

    Swag.require(visible)
}

// The canonical WAV carries the generated stereo station recording, RIFF INFO tags, and a full waveform decode.
#test
{
    let fileName = scopeTestFixturePath("wav/sample.wav")
    let bytes    = expect File.readAllBytes(fileName)
    Swag.require(Utf8.contains(cast(string, bytes.toSlice()), "North Basin field station ambience"))

    let sound = expect SoundFile.load(fileName)
    Swag.require(sound.sampleRateHz() == 22_050 and sound.numChannels() == 2)
    Swag.require(sound.sampleStorageBits() == 16 and sound.sampleFrameCount() == 132_300)
    Swag.require(Math.abs(sound.durationInSeconds() - 6) < 0.001)

    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(720, 420)
    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 80, 36})
    var result   = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: commands)
    let view     = assume cast(*Sound.Panel, result.view)
    waitForSoundOpen(ref host, view)
    finishWaveform(view)

    Swag.require(view.sound.numChannels() == 2 and view.duration == 6)
    Swag.require(view.waveform.samples.count == 4096 and view.waveform.readyCount == 4096)
    var highest = 0_f32
    var lowest  = Swag.F32.Max
    for sample in view.waveform.samples
    {
        highest = Math.max(highest, sample.peak)
        lowest  = Math.min(lowest, sample.peak)
    }

    // The panel mixes both channels to mono before drawing: the intentionally phase-opposed
    // transient is quieter there, while the burst envelope still stands well above silence.
    Swag.require(highest > 0.25 and lowest < 0.02)
}

// Different waveform presentations use the same published samples and source-time axis.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("wav/sample.wav"), false)
    let view   = assume cast(*Sound.Panel, window.currentView)
    waitForSoundOpen(ref host, view)
    finishWaveform(view)
    view.seekSeconds(1)
    let wave   = view.waveform
    let points = wave.readyCount
    let frames = view.sound.sampleFrameCount()
    Swag.require(wave.canSeparate and not wave.separateChannels and wave.duration == 6)

    window.lens.open(">Show Separate Waveforms")
    let entry = unwrap window.lens.chosenEntry()
    Swag.require(entry.bindId == "scope.sound.waveformChannels")
    window.lens.runChosen()
    Swag.require(wave.separateChannels and wave.readyCount == points and not view.waveformTask.isPending())
    Swag.require(view.elapsed == 1 and not view.playing and view.sound.sampleFrameCount() == frames)

    wave.setSceneAxis(1, 2)
    let bounds = wave.surfaceRect()
    var top    = Math.Point{bounds.center().x, bounds.y + bounds.height * 0.25}
    host.surface.surfaceToScreen(ref top)
    host.click(top)
    Swag.require(Math.isEqualEpsilon(view.elapsed, 2, 0.001) and not view.playing)
    var bottom = Math.Point{bounds.center().x, bounds.y + bounds.height * 0.75}
    host.surface.surfaceToScreen(ref bottom)
    host.click(bottom)
    Swag.require(Math.isEqualEpsilon(view.elapsed, 2, 0.001) and not view.playing)
    Swag.require(host.render(window).isValid())

    window.lens.open(">Show Combined Waveform")
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.sound.waveformChannels")
    window.lens.close()
    host.finishAnimations()
    host.clickPopupMenuItemWhenShown(Sound.WaveformAction.ToggleChannels)
    host.clickWnd(wave, .Right)
    Swag.require(host.autoHandled, host.autoFailure)
    Swag.require(not wave.separateChannels and wave.readyCount == points and not view.waveformTask.isPending())
    Swag.require(Math.isEqualEpsilon(view.elapsed, 2, 0.001) and wave.sceneStart == 1 and wave.sceneSpan == 2)
}

// The inspected waveform maps both channels, the playhead and the loop through one source range.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("wav/sample.wav"), false)
    let view   = assume cast(*Sound.Panel, window.currentView)
    waitForSoundOpen(ref host, view)
    finishWaveform(view)
    view.seekSeconds(1)
    let wave   = view.waveform
    let points = wave.readyCount
    let back   = view.backHistory.count

    window.lens.open(">Inspect Waveform Range")
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.sound.waveformRange")
    window.lens.close()
    let form   = view.createWaveformRangeDialog()
    let submit = unwrap form.dialog.validateResult
    Swag.require(form.start.text() == "1.000000" and form.end.text() == "3.000000")
    form.start.setText("0:01.250")
    form.end.setText("1.125")
    Swag.require(not submit(form.dialog, Dialog.BtnOk))
    form.end.setText("6.125")
    Swag.require(not submit(form.dialog, Dialog.BtnOk))
    Swag.require(not wave.showsInspection())
    form.end.setText("0:03.250")
    Swag.require(submit(form.dialog, Dialog.BtnCancel))
    Swag.require(not wave.showsInspection())
    Swag.require(submit(form.dialog, Dialog.BtnOk))
    form.dialog.surface!.destroy()
    Swag.require(wave.showsInspection() and wave.axis().start == 1.25 and wave.axis().span == 2)
    Swag.require(wave.sourcePosition == 1 and
                 view.elapsed == 1 and
                 not view.playing and
                 view.backHistory.count == back)
    Swag.require(wave.readyCount == points and not view.waveformTask.isPending())

    // Both lanes seek to the midpoint, and the transport remains paused.
    wave.toggleChannels()
    let bounds = wave.surfaceRect()
    for lane in [0.2_f32, 0.65_f32]
    {
        var target = Math.Point{bounds.center().x, bounds.y + bounds.height * lane}
        host.surface.surfaceToScreen(ref target)
        host.click(target)
        Swag.require(Math.isEqualEpsilon(view.elapsed, 2.25, 0.001) and not view.playing)
        Swag.require(Math.isEqualEpsilon(wave.axis().fraction(wave.sourcePosition), 0.5, 0.001))
    }

    view.setLoopStart()
    view.seekSeconds(4)
    view.setLoopEnd()
    Swag.require(Math.isEqualEpsilon(wave.loopStart, 2.25, 0.001) and wave.loopEnd == 4)
    Swag.require(wave.axis().fraction(wave.loopStart) > 0 and wave.axis().fraction(wave.loopEnd) > 1)
    Swag.require(host.render(window).isValid())

    wave.setSceneAxis(-1, 7)
    Swag.require(not wave.canInspectRange() and not wave.showsInspection())
    Swag.require(wave.axis().start == -1 and wave.axis().span == 7)
    wave.setSceneAxis(0, 0)
    Swag.require(wave.showsInspection() and wave.axis().start == 1.25 and wave.axis().span == 2)
    Swag.require(wave.sourcePosition == 4 and wave.separateChannels)
    Swag.require(wave.detail.samples.isEmpty())

    // A small PCM16 range publishes the signed values of the latest requested interval.
    let rate = cast(f32, view.sound.sampleRateHz())
    Swag.require(wave.setInspection(512 / rate, 576 / rate))
    Swag.require(wave.setInspection(1024 / rate, 1088 / rate))
    view.waveformDetailTask.wait()
    view.syncWaveformDetail()
    view.waveformDetailTask.wait()
    view.syncWaveformDetail()
    Swag.require(wave.detail.frames.first == 1024 and wave.detail.frames.count == 64)
    Swag.require(wave.detail.channels == 2 and wave.detail.samples.count == 128)
    var expected: [128] s16
    expect view.sound.decodePcm16(1024, expected)
    for sample, index in expected
    {
        Swag.require(wave.detail.samples[index] == cast(f32, sample) / 32768)
    }

    Swag.require(host.render(window).isValid() and view.elapsed == 4)

    window.lens.open(">Show Full Waveform")
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.sound.waveformFull")
    window.lens.runChosen()
    Swag.require(not wave.showsInspection() and wave.axis().start == 0 and wave.axis().span == 6)
    Swag.require(wave.sourcePosition == 4 and
                 wave.loopEnd == 4 and
                 wave.separateChannels and
                 wave.readyCount == points and
                 wave.detail.samples.isEmpty())
}

// A nonzero PCM24 frame range keeps the channel order and all low bits of the source.
#test
{
    const Samples: [18] u8 = [
        0x01, 0x00, 0x00, 0x00, 0x00, 0x80,
        0x56, 0x34, 0x12, 0x01, 0x00, 0x80,
        0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F]
    var wav: Array!{u8}
    wav.add(TinyWav[until 44])
    wav.add(Samples)
    writeU32(ref wav, 4, cast(u32, wav.count - 8))
    writeU16(ref wav, 22, 2)
    writeU32(ref wav, 28, 48_000)
    writeU16(ref wav, 32, 6)
    writeU16(ref wav, 34, 24)
    writeU32(ref wav, 40, cast(u32, Samples.count))

    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("viewer.sound.detail-%.wav", Guid128.random()))
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, wav.toSlice())

    let sound  = expect SoundFile.load(fileName, preloadData: false)
    let detail = expect Sound.WaveformDetail.read(ref sound, {first: 1, count: 2})
    Swag.require(sound.sampleEncoding() == .Pcm24 and Sound.WaveformDetail.canRead(.Pcm24))
    Swag.require(detail.frames.first == 1 and detail.frames.count == 2)
    Swag.require(detail.sampleRate == 8_000 and detail.channels == 2 and detail.samples.count == 4)
    for sample, index in [0x123456_s32, -8388607, -1, 8388607]
    {
        Swag.require(detail.samples[index] == cast(f32, sample) / 8388608)
    }
}

// A big-endian AIFF range gives the same signed samples, with the bytes of each one in source order.
#test
{
    const Values: [4] s32 = [0x123456, -8388607, -1, 8388607]
    for sampleBytes in [2_u32, 3]
    {
        let dataSize = 4 * sampleBytes
        var aiff: Array!{u8}
        func addBig(bytes: *Array!{u8}, value, count: u32)
        {
            for index in count
            {
                bytes.add(cast(u8, (value >> (8 * (count - 1 - index))) & 0xFF))
            }
        }

        aiff.add(cast([..] const u8, "FORM"))
        addBig(ref aiff, 46 + dataSize, 4)
        aiff.add(cast([..] const u8, "AIFFCOMM"))
        addBig(ref aiff, 18, 4)
        addBig(ref aiff, 2, 2)
        addBig(ref aiff, 2, 4)
        addBig(ref aiff, sampleBytes * 8, 2)
        aiff.add([0x40_u8, 0x0B, 0xFA, 0, 0, 0, 0, 0, 0, 0])     // 8000 Hz
        aiff.add(cast([..] const u8, "SSND"))
        addBig(ref aiff, 8 + dataSize, 4)
        addBig(ref aiff, 0, 4)
        addBig(ref aiff, 0, 4)
        for value in Values
        {
            // The 16-bit case keeps the high bytes of each value.
            let sample = sampleBytes == 2 ? value >> 8 : value
            addBig(ref aiff, cast #bit(u32, sample), sampleBytes)
        }

        let fileName = Testing.tempFilePath("scope-sound-detail-", ".aiff")
        defer discard catch File.delete(fileName)
        expect File.writeAllBytes(fileName, aiff.toSlice())

        let sound = expect SoundFile.load(fileName, preloadData: false)
        Swag.require(sound.sampleEncoding() == (sampleBytes == 2 ? SoundFileEncoding.Pcm16Be : .Pcm24Be))
        Swag.require(Sound.WaveformDetail.canRead(sound.sampleEncoding()))
        let detail = expect Sound.WaveformDetail.read(ref sound, {first: 0, count: 2})
        Swag.require(detail.samples.count == 4)
        for value, index in Values
        {
            let expected = sampleBytes == 2 ? cast(f32, value >> 8) / 32768 : cast(f32, value) / 8388608
            Swag.require(detail.samples[index] == expected, Format.toString("% bytes, sample %: %", sampleBytes, index, detail.samples[index]))
        }
    }
}

// Answers a sound that has been played through with the continuation stored on the view.
func answerSoundEnd(wnd: *Wnd)->Viewer.Continuation
{
    let answer = cast(*Viewer.Continuation, unwrap wnd.userData)
    return deref answer
}

// Played through, a sound does what the host's answer calls for: a replay starts again from the
// first sample without leaving the playing state, and any other answer stops it.
#test
{
    let fileName = Testing.tempFilePath("scope-sound-finish-", ".wav")
    defer discard catch File.delete(fileName)
    let wav = previewWav()
    expect File.writeAllBytes(fileName, wav.toSlice())

    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(720, 420)

    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 480, 36})
    var result   = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: commands, services: {reportFinished: ref answerSoundEnd})
    Swag.require(result.view != null)
    let view   = assume cast(*Sound.Panel, result.view)
    var answer = Viewer.Continuation.Replay
    view.userData = ref answer
    waitForSoundOpen(ref host, view)
    finishWaveform(view)
    view.togglePlayback()
    Swag.require(view.playing and view.voice != null)

    view.finishPlayback()
    Swag.require(view.playing and view.voice.isPlaying() and view.elapsed == 0)

    answer = .Next
    view.finishPlayback()
    Swag.require(not view.playing and not view.voice.isPlaying())
}

// A recording stored beside its sleeve shows that sleeve as its cover; without one the cover stays
// the neutral record, and a sleeve too large to be a picture of the album is passed over.
#test
{
    let folder = Gui.Testing.tempFilePath("scope-sleeve-", "")
    expect Directory.create(folder, recurse: true)
    let fileName = Path.combine(folder, "track.wav")
    expect File.writeAllBytes(fileName, TinyWav)
    defer discard catch File.delete(fileName)
    Swag.require(not Sound.localSleeve(fileName).isValid())

    let sleeve  = Path.combine(folder, "cover.png")
    let picture = expect File.readAllBytes(scopeTestFixturePath("png/title.png"))
    expect File.writeAllBytes(sleeve, picture.toSlice())
    defer discard catch File.delete(sleeve)
    let image = Sound.localSleeve(fileName)
    Swag.require(image.isValid() and Math.max(image.width, image.height) <= cast(s32, Sound.CoverSize * 2))

    var host: Testing.HeadlessHost
    host.setup(640, 420)
    var result = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    let view   = assume cast(*Sound.Panel, result.view)
    waitForSoundOpen(ref host, view)
    Swag.require(view.opened and view.cover.isValid() and not view.coverImage.isValid())
}

// A sleeve the recording embeds in its tags is decoded and fitted like one beside it, and its
// encoded bytes are let go; one that does not decode gives no cover.
#test
{
    var tags: SoundTags
    tags.picture = expect File.readAllBytes(scopeTestFixturePath("png/title.png"))
    tags.pictureExtension = ".png"
    let image = Sound.embeddedSleeve(ref tags)
    Swag.require(image.isValid() and Math.max(image.width, image.height) <= cast(s32, Sound.CoverSize * 2))
    Swag.require(tags.picture.isEmpty())

    tags.picture.add(0xFF_u8)
    tags.picture.add(0xD8_u8)
    tags.pictureExtension = ".jpg"
    Swag.require(not Sound.embeddedSleeve(ref tags).isValid())
}

// The thumbnail of a recording that embeds its sleeve is that sleeve, fitted to the size asked for,
// rather than a waveform.
#test
{
    let png = expect File.readAllBytes(scopeTestFixturePath("png/title.png"))
    var frame: Array!{u8}
    frame.add(0_u8)
    for byte in "image/png"
    {
        frame.add(byte)
    }

    frame.add(0_u8)
    frame.add(3_u8)
    frame.add(0_u8)
    for byte in png
    {
        frame.add(byte)
    }

    var file: Array!{u8}
    for byte in "ID3"
    {
        file.add(byte)
    }

    for byte in [3_u8, 0, 0]
    {
        file.add(byte)
    }

    let size = frame.count + 10
    for shift in [21_u64, 14, 7, 0]
    {
        file.add(cast(u8, (size >> shift) & 0x7F))
    }

    for byte in "APIC"
    {
        file.add(byte)
    }

    for shift in [24_u64, 16, 8, 0]
    {
        file.add(cast(u8, (frame.count >> shift) & 0xFF))
    }

    file.add(0_u8)
    file.add(0_u8)
    for byte in frame
    {
        file.add(byte)
    }

    let fileName = Gui.Testing.tempFilePath("scope-sound-sleeve-", ".mp3")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, file.toSlice())

    let image = Sound.coverThumbnail(fileName, 96)

    // The 5000 × 367 banner keeps its shape; the sound viewer uses a 4:3 frame.
    Swag.require(image.isValid() and image.width == 96 and image.height == 7)
}

// Shift and an arrow step the rate of a recording through the rates a film offers, the lens
// steps it too, and the summary declares a rate other than the source one.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-sound-rate-", ".wav")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, TinyWav)
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 80, 36})
    var result   = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: commands)
    let view     = assume cast(*Sound.Panel, result.view)
    waitForSoundOpen(ref host, view)
    Swag.require(view.playbackRate == 1)

    var faster = KeyEvent{kind: .Pressed, key: .Right, modifiers: .Shift}
    view.sendEvent(ref faster)
    Swag.require(view.playbackRate == 1.25 and Utf8.contains(view.details.toString(), "1.25×"))

    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "Sound", host.theme)
    view.describeLens(ref entries)
    for ref entry in results.sections[0]!.entries where entry.title == Sound.texts().cmd_Slower
    {
        entry.run!()
    }

    Swag.require(view.playbackRate == 1 and not Utf8.contains(view.details.toString(), "×"))

    for _ in 9
    {
        view.sendEvent(ref faster)
    }

    Swag.require(view.playbackRate == Viewer.PlaybackRates[Viewer.PlaybackRates.count - 1])
}

// A colon and an instant, or a displacement in seconds, in the lens move a recording there; an
// instant past its end offers nothing.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("wav/pacman-beginning.wav"), false)
    let view   = assume cast(*Sound.Panel, window.instances[window.activeChoiceIndex].view)
    waitForSoundOpen(ref host, view)
    Swag.require(view.playButton.isEnabled() and view.duration > 3)
    Swag.require(view.playModeButton.isEnabled() and view.playModeButton.parent == view.commands)

    window.lens.open(":0:02")
    host.finishAnimations()
    let section = unwrap window.lens.results.sections[0]
    Swag.require(section.entries[0].title == Format.toString(appStrings().lens_GoToTime, "0:02"))
    let arguments = CommandLine.argumentViews(section.entries[0].arguments.toSlice())
    window.sendCommandEvent(section.entries[0].commandId(), arguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    Swag.require(Math.abs(view.elapsed - 2) < 0.05)

    window.lens.open(":+1")
    host.finishAnimations()
    Swag.require((unwrap window.lens.results.sections[0]).entries[0].title == Format.toString(appStrings().lens_GoToTime, "0:03 (+1)"))
    window.lens.close()
    host.finishAnimations()

    window.lens.open(":59:00")
    host.finishAnimations()
    Swag.require(window.lens.results.sections.isEmpty())
    window.lens.close()
    host.finishAnimations()
}

// Writes `samples` as a 16-bit mono WAV at 8 kHz.
internal func pcm16Wav(samples: [..] const s16)->Array!{u8}
{
    var result: #returntype
    result.resize(44 + samples.count * 2)
    for value, index in TinyWav[0 until 44]
    {
        result[index] = value
    }

    writeU32(ref result, 4, cast(u32, 36 + samples.count * 2))
    writeU32(ref result, 28, 16_000)     // Bytes per second.
    result[32] = 2      // Bytes per frame.
    result[34] = 16     // Bits per sample.
    writeU32(ref result, 40, cast(u32, samples.count * 2))
    for sample, index in samples
    {
        writeU16(ref result, 44 + index * 2, cast #bit (u16, sample))
    }

    return result
}

func soundCuePath(fileName: string)->String
{
    return Path.combine(Path.directoryName(fileName) orelse "",
                        Format.toString("%.cue", Path.fileNameWithoutExtension(fileName) orelse fileName))
}

func writeSoundCue(fileName: string)->String
{
    let cuePath  = soundCuePath(fileName)
    let media    = Path.fileName(fileName) orelse fileName
    let fileType = Path.lowercaseExtension(fileName) == ".flac" ? "FLAC" : "WAVE"
    let source   = Format.toString("FILE \"%\" %\n TRACK 01 AUDIO\n  TITLE \"Opening\"\n  INDEX 01 00:01:00\n TRACK 02 AUDIO\n  TITLE \"Riverside\"\n  INDEX 01 00:02:00\n TRACK 03 AUDIO\n  TITLE \"Invalid timing\"\n  INDEX 01 00:60:00\n", media, fileType)
    expect File.writeAllText(cuePath, source)
    return cuePath
}

func writeGeneratedCueFlac(fileName: string)
{
    var writer = expect Flac.Writer.create(fileName, 1, 8_000)
    var samples: Array!{s16}
    samples.resize(8_000 * 4)
    for index in samples.count
    {
        samples[index] = cast(s16, cast(s32, index % 401) - 200)
    }

    expect writer.addFrames(samples.toSlice())
    expect writer.end()
}

// Opens `bytes` as a WAV, measures it in full, and returns what the information sheet reads.
func soundInformation(bytes: [..] const u8)->String
{
    let fileName = Gui.Testing.tempFilePath("scope-sound-levels-", ".wav")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes)

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    let view   = assume cast(*Sound.Panel, result.view)
    waitForSoundOpen(ref host, view)
    let sheet = InfoSheet.create(ref host.root)
    view.describeInformation(sheet)
    Swag.require(not Utf8.contains(sheet.text(), "Sample peak"))
    finishWaveform(view)
    view.describeInformation(sheet)
    return sheet.text()
}

// Once the waveform worker has read every sample, the sheet states the levels of the whole
// recording: its sample peak, its RMS level and how many samples touch full scale, where an 8-bit
// source tops out lower than a 16-bit one.
#test
{
    let halfBytes = pcm16Wav([16384_s16, -16384, 0, 0])
    let half      = soundInformation(halfBytes.toSlice())
    Swag.require(Utf8.contains(half, "Levels"), half)
    Swag.require(Utf8.contains(half, "Format\n") and Utf8.contains(half, "Approx. bitrate\n128 kb/s"), half)
    Swag.require(Utf8.contains(half, "Sample peak\n-6.0 dBFS"), half)
    Swag.require(Utf8.contains(half, "RMS level\n-9.0 dBFS"), half)
    Swag.require(Utf8.contains(half, "Full scale\n0 samples"), half)

    let full = soundInformation(TinyWav)
    Swag.require(Utf8.contains(full, "Sample peak\n0.0 dBFS"), full)
    Swag.require(Utf8.contains(full, "RMS level\n-3.0 dBFS"), full)
    Swag.require(Utf8.contains(full, "Full scale\n2 samples"), full)

    let silentBytes = pcm16Wav([0_s16, 0, 0, 0])
    let silent      = soundInformation(silentBytes.toSlice())
    Swag.require(Utf8.contains(silent, "Sample peak\n−∞ dBFS"), silent)
}

// Two points marked while listening loop the passage between them: playback past its end goes
// back to its start, the wave and the summary show it, and stopping the loop plays through again.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var samples: Array!{s16}
    samples.resize(8_000 * 3)
    let bytes    = pcm16Wav(samples.toSlice())
    let fileName = Gui.Testing.tempFilePath("scope-sound-loop-", ".wav")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    let view   = assume cast(*Sound.Panel, result.view)

    // A recording still opening cannot play, so it has no passage to mark.
    view.setLoopStart()
    Swag.require(view.loopStart < 0)
    waitForSoundOpen(ref host, view)
    Swag.require(view.engineReady and view.duration > 2.9)

    // An end before any start loops from the beginning; a start after the end drops the end.
    view.seekSeconds(1)
    view.setLoopEnd()
    Swag.require(view.loopStart == 0 and Math.abs(view.loopEnd - 1) < 0.01)
    view.seekSeconds(2)
    view.setLoopStart()
    Swag.require(Math.abs(view.loopStart - 2) < 0.01 and view.loopEnd < 0)

    view.seekSeconds(0.5)
    view.setLoopStart()
    view.seekSeconds(1.5)
    view.setLoopEnd()
    Swag.require(Math.abs(view.waveform.loopStart - 0.5) < 0.01 and view.waveform.loopEnd > view.waveform.loopStart)
    Swag.require(Utf8.contains(view.details.toString(), Format.toString(Sound.texts().ui_Loop, "0:00", "0:01").toString()), view.details)

    view.seekSeconds(1.6)
    Swag.require(view.followLoop() and Math.abs(view.elapsed - 0.5) < 0.01, Format.toString("%", view.elapsed))
    view.seekSeconds(1.2)
    Swag.require(not view.followLoop())

    view.clearLoop()
    Swag.require(view.loopStart < 0 and
                 view.waveform.loopStart < 0 and
                 not Utf8.contains(view.details.toString(), "0:00–"))
    view.seekSeconds(1.6)
    Swag.require(not view.followLoop())

    // A passage looped up to the very end plays again from its start. By then the voice has
    // handed the device its last buffer and stopped playing, while the transport still plays; the
    // silent engine never runs a voice dry, so a pause stands for that here.
    view.seekSeconds(1)
    view.setLoopStart()
    view.seekSeconds(view.duration)
    view.setLoopEnd()
    Swag.require(view.loopEnd > view.duration - 0.01)
    view.togglePlayback()
    let voice = unwrap view.voice
    expect voice.pause()
    view.elapsed = cast(f32, voice.playbackPositionSeconds())
    Swag.require(view.playing and view.followLoop())
    Swag.require(view.playing and voice.isPlaying() and Math.abs(voice.playbackPositionSeconds() - 1) < 0.01)
    view.stopPlayback()
    view.clearLoop()
    view.seekSeconds(1.6)

    // The lens copies the instant playback stands at, as the clock writes it.
    var results = Testing.lensResults("copy")
    var entries = Viewer.LensEntries.create(ref results, "Sound", host.theme)
    view.describeLens(ref entries)
    var found = false
    for ref entry in results.sections[0]!.entries where entry.title == Format.toString(appStrings().cmd_CopyTime, "0:01")
    {
        entry.run!()
        found = true
    }

    Swag.require(found)
    if Clipboard.isFake()
    {
        Swag.require(Clipboard.getString() == "0:01", Clipboard.getString())
    }
}

// The sound time prompt accepts absolute and relative times, and keeps malformed or out-of-range input visible.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var samples: Array!{s16}
    samples.resize(8_000 * 4)
    let fileName = Gui.Testing.tempFilePath("scope-sound-time-", ".wav")
    let bytes    = pcm16Wav(samples.toSlice())
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    let view   = assume cast(*Sound.Panel, result.view)
    waitForSoundOpen(ref host, view)
    Swag.require(view.duration > 3.9 and not view.playing)

    view.seekSeconds(0.5)
    let absolute = view.createTimeDialog()
    absolute.setText("0:02")
    Swag.require(absolute.edit!.revalidate() == .Valid)
    Swag.require(absolute.validateResult!(absolute, Dialog.BtnOk))
    Swag.require(Math.abs(view.elapsed - 2) < 0.01 and not view.playing)
    absolute.surface!.destroy()

    let relative = view.createTimeDialog()
    relative.setText("-0.5")
    Swag.require(relative.edit!.revalidate() == .Valid)
    Swag.require(relative.validateResult!(relative, Dialog.BtnOk))
    Swag.require(Math.abs(view.elapsed - 1.5) < 0.01 and not view.playing)
    relative.surface!.destroy()

    let end     = view.createTimeDialog()
    let endText = Viewer.timeText(cast(f64, view.duration))
    end.setText(endText)
    Swag.require(end.edit!.revalidate() == .Valid)
    Swag.require(end.validateResult!(end, Dialog.BtnOk))
    Swag.require(Math.abs(view.elapsed - view.duration) < 0.01 and not view.playing)
    end.surface!.destroy()
    view.seekSeconds(1.5)

    for input in ["4.5", "+3", "2:60", "1:2:3:4"]
    {
        let invalid = view.createTimeDialog()
        invalid.setText(input)
        Swag.require(invalid.edit!.revalidate() == .InvalidVisible)
        Swag.require(not invalid.validateResult!(invalid, Dialog.BtnOk))
        Swag.require(Math.abs(view.elapsed - 1.5) < 0.01 and not view.playing)
        invalid.surface!.destroy()
    }
}

// Accepting a modal jump preserves both a paused recording and active playback.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var samples: Array!{s16}
    samples.resize(8_000 * 4)
    let fileName = Gui.Testing.tempFilePath("scope-sound-time-active-", ".wav")
    let bytes    = pcm16Wav(samples.toSlice())
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    var result = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    let view   = assume cast(*Sound.Panel, result.view)
    waitForSoundOpen(ref host, view)

    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(Sound.texts().cmd_GoToTime == "Aller à une position…")
    var lensResults = Testing.lensResults("Sound")
    var lensEntries = Viewer.LensEntries.create(ref lensResults, "Sound", host.theme)
    view.describeLens(ref lensEntries)
    var hasGoToTime = false
    for ref entry in lensResults.sections[0]!.entries where entry.title == Sound.texts().cmd_GoToTime
    {
        Swag.require(entry.shortcut == Input.formatKeyShortcut(.Control, .G) and not entry.disabled)
        hasGoToTime = true
    }

    Swag.require(hasGoToTime)

    host.clickModalButtonWhenShown(Dialog.BtnOk)
    var goTo = KeyEvent{kind: .Pressed, key: .G, modifiers: .Control}
    view.sendEvent(ref goTo)
    Swag.require(host.autoHandled and Math.abs(view.elapsed) < 0.01 and not view.playing)

    view.togglePlayback()
    Swag.require(view.playing and view.voice!.isPlaying())
    host.clickModalButtonWhenShown(Dialog.BtnOk)
    view.promptGoToTime()
    Swag.require(host.autoHandled and Math.abs(view.elapsed) < 0.01 and view.playing)
    view.seekSeconds(1)
    Swag.require(Math.abs(view.elapsed - 1) < 0.01 and view.playing)
    Swag.require(view.voice!.isPlaying())
    view.stopPlayback()
}

// Sidecar landmarks seek in both directions; session markers and navigation history stay in memory.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var samples: Array!{s16}
    samples.resize(8_000 * 4)
    let fileName  = Gui.Testing.tempFilePath("scope-sound-cues-", ".wav")
    let cuePath   = writeSoundCue(fileName)
    let parsedCue = Sound.readCueSidecar(fileName)
    Swag.require(parsedCue.markers.count == 2 and parsedCue.invalid)
    defer discard catch File.delete(cuePath)
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, pcm16Wav(samples.toSlice()).toSlice())
    let originalCue = expect File.readAllText(cuePath)

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    let view   = assume cast(*Sound.Panel, result.view)
    waitForSoundOpen(ref host, view)
    Swag.require(view.landmarks.count == 2 and view.landmarkWarning)
    Swag.require(view.landmarks[0].source == .Sidecar and view.landmarks[0].label == "Opening")
    Swag.require(Math.abs(view.landmarks[0].seconds - 1) < 0.01)
    Swag.require(view.landmarks[1].label == "Riverside" and Math.abs(view.landmarks[1].seconds - 2) < 0.01)

    view.seekNextLandmark()
    Swag.require(Math.abs(view.elapsed - 1) < 0.01)
    view.seekNextLandmark()
    Swag.require(Math.abs(view.elapsed - 2) < 0.01)
    view.seekPreviousLandmark()
    Swag.require(Math.abs(view.elapsed - 1) < 0.01)

    view.seekSeconds(0.5)
    view.addSessionMarker()
    Swag.require(view.landmarks.count == 3 and view.landmarks[2].source == .Session)
    Swag.require(view.landmarks[2].label == "Marker 1")
    Swag.require(expect File.readAllText(cuePath) == originalCue)

    view.navigateBack()
    Swag.require(Math.abs(view.elapsed - 1) < 0.01)
    view.navigateForward()
    Swag.require(Math.abs(view.elapsed - 0.5) < 0.01)

    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(Sound.texts().cmd_AddMarker == "Ajouter un repère de session")
    var results = Testing.lensResults("Riverside")
    var entries = Viewer.LensEntries.create(ref results, "Sound", host.theme)
    view.describeLens(ref entries)
    var found = false
    for ref entry in results.sections[0]!.entries where Utf8.contains(entry.title, "Riverside") and Utf8.contains(entry.title, "fichier cue")
    {
        found = true
    }

    Swag.require(found)
}

// A generated FLAC uses the same read-only CUE landmarks and starts without session markers.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    let fileName = Gui.Testing.tempFilePath("scope-sound-cues-", ".flac")
    let cuePath  = writeSoundCue(fileName)
    defer discard catch File.delete(cuePath)
    defer discard catch File.delete(fileName)
    writeGeneratedCueFlac(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Sound.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    let view   = assume cast(*Sound.Panel, result.view)
    waitForSoundOpen(ref host, view)
    Swag.require(view.duration > 3.9 and view.landmarks.count == 2 and view.landmarkWarning)
    Swag.require(view.landmarks[0].source == .Sidecar and view.landmarks[0].label == "Opening")
    Swag.require(view.landmarks[1].source == .Sidecar and view.landmarks[1].label == "Riverside")
    Swag.require(view.sessionMarkerCount == 0)
}

// Nothing stands behind a sound's transport: it floats over the stage with no band reserved
// under it, stays there while the pointer rests, and the wave keeps above it.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("wav/pacman-beginning.wav"), false)
    let view   = assume cast(*Sound.Panel, window.instances[window.activeChoiceIndex].view)
    waitForSoundOpen(ref host, view)
    window.layoutViewerBar()
    Swag.require(window.documentPanel.margin.w == 0 and not window.concealsViewerBar())
    Swag.require(window.viewerBar.isLocallyVisible() and window.documentArea().contains(window.viewerBar.position))
    Swag.require(view.waveform.surfaceRect().bottom() <= window.viewerBar.surfaceRect().y)
    window.pointerPosition = {0, 0}
    window.concealViewerBar()
    Swag.require(window.viewerBar.isLocallyVisible())
}
