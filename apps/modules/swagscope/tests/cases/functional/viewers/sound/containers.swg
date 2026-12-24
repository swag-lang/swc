#global private

using Core, Gui, Audio, Viewers

// MPEG-4 and Matroska sound opens in the sound viewer.
#test
{
    let registry = createViewerPluginRegistry()
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    for name in ["m4a/sine-aac.m4a", "mka/sine-aac.mka", "mka/sine-flac.mka"]
    {
        let path    = scopeTestFixturePath(name)
        let choices = registry.choices(path)
        var index   = Swag.U64.Max
        for choice in choices where choice.key == "sound"
        {
            index = choice.pluginIndex
        }

        Swag.require(index != Swag.U64.Max)
        var host: Testing.HeadlessHost
        host.setup(640, 360)
        let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 80, 36})
        let result   = openTestViewer(registry.plugins[index], ref host.root, path, commandParent: commands)
        let view     = assume cast(*Sound.Panel, result.view)
        waitForSoundOpen(ref host, view)
        Swag.require(view.playButton.isEnabled())
        Swag.require(view.sound.numChannels() == 2)
        Swag.require(view.sound.sampleRateHz() == 44100)
        Swag.require(view.sound.sampleFrameCount() > 20000)
    }
}

// Opening a WebM with an unsupported picture track selects Sound even when Tracks follows
// the bounded probe prefix, and keeps the reason for the audio-only presentation visible.
#test
{
    let path     = scopeTestFixturePath("webm/unsupported-opus-late-tracks.webm")
    let registry = createViewerPluginRegistry()
    Swag.require(registry.choices(scopeTestFixturePath("mkv/ffmpeg-h264-two-aac.mkv"))[0].key == "video")
    Swag.require(registry.choices(path)[0].key == "video")

    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    host.setup(960, 680)
    with let window = ViewerWindow.create(ref host.surfaceWnd, registry)
    {
        .resize(960, 680)
        .openFile(path, remember: false)
    }

    completeQueuedViewerFile(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == "sound")
    let view = assume cast(*Sound.Panel, unwrap window.currentView)
    waitForSoundOpen(ref host, view)
    Swag.require(view.playButton.isEnabled() and view.sound.sampleRateHz() == 48000)
    Swag.require(view.sound.language() == "eng" and view.sound.sampleFrameCount() > 16000)
    Swag.require(Utf8.contains(view.details.toString(), Format.toString(Sound.texts().ui_PictureUnavailable, "V_TST").toString()))
    Swag.require(view.optionsButton.isLocallyVisible())
    var tracks: OptionSheet.Page
    view.describeAudioTracks(ref tracks)
    Swag.require(tracks.rows.count == 2 and tracks.rows[0].checked and not tracks.rows[1].checked)

    view.seekSeconds(0.1)
    view.requestAudioTrack(1)
    view.waveformTask.wait()
    host.fireTimer(view.timer)
    Swag.require(view.sound.language() == "fra")
    Swag.require(Math.abs(view.playbackPosition() - 0.1) < 0.001)

    view.requestPlaybackToggle()
    Swag.require(view.playing and view.voice != null and view.voice.isPlaying())
    view.requestAudioTrack(0)
    view.waveformTask.wait()
    host.fireTimer(view.timer)
    Swag.require(view.sound.language() == "eng")
    Swag.require(view.playing and view.voice != null and view.voice.isPlaying())
    Swag.require(Math.abs(view.playbackPosition() - 0.1) < 0.001)
}

// Containers of films open in the sound viewer when they hold sound alone, whatever the file is called.
#test
{
    let registry = createViewerPluginRegistry()
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    let film = scopeTestFixturePath("ts/mpeg2-clip.ts")
    Swag.require(registry.choices(film, readLateTracks: true)[0].key == "video" and registry.previewReader(film, film, "") == "video")

    for sample in [{name: "flv/ffmpeg-sine-mp3.flv", sampleRate: 44_100_u32},
                   {name: "mxf/generated-sound.mxf", sampleRate: 48_000_u32},
                   {name: "ts/ffmpeg-sine-mp2.ts", sampleRate: 48_000_u32}]
    {
        let path = scopeTestFixturePath(sample.name)
        Swag.require(registry.previewReader(path, path, "") == "sound")
        let choices = registry.choices(path, readLateTracks: true)
        Swag.require(choices[0].key == "sound" and choices[1].key == "video")

        let renamed = goldenTempFile("container.bin")
        defer discardIsolatedScopeFixture(renamed)
        expect File.writeAllBytes(renamed, (expect File.readAllBytes(path)).toSlice())
        Swag.require(registry.choices(renamed, readLateTracks: true)[0].key == "sound")

        var host: Testing.HeadlessHost
        host.setup(640, 360)
        let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 80, 36})
        let result   = openTestViewer(registry.plugins[choices[0].pluginIndex], ref host.root, path, commandParent: commands)
        let view     = assume cast(*Sound.Panel, result.view)
        waitForSoundOpen(ref host, view)
        Swag.require(view.playButton.isEnabled() and view.sound.sampleRateHz() == sample.sampleRate)
        view.waveformTask.wait()
        Swag.require(view.levelsRead and view.levels.peak > 1000)
    }
}

// A film whose pictures have no decoder plays its sound, and names the codec of the pictures.
#test
{
    let path     = scopeTestFixturePath("mov/ffmpeg-animation-aac.mov")
    let registry = createViewerPluginRegistry()
    Swag.require(registry.choices(path)[0].key == "video")
    Swag.require(registry.choices(path, readLateTracks: true)[0].key == "sound")
    Swag.require(registry.previewReader(path, path, "") == "sound")
    Swag.require(registry.choices(scopeTestFixturePath("mp4/glint-aac-mjpeg.mp4"), readLateTracks: true)[0].key == "video")

    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var index = Swag.U64.Max
    for choice in registry.choices(path, readLateTracks: true) where choice.key == "sound"
    {
        index = choice.pluginIndex
    }

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 80, 36})
    let result   = openTestViewer(registry.plugins[index], ref host.root, path, commandParent: commands)
    let view     = assume cast(*Sound.Panel, result.view)
    waitForSoundOpen(ref host, view)
    Swag.require(view.playButton.isEnabled() and view.sound.sampleRateHz() == 16_000)
    Swag.require(view.movie.unavailablePictureCodec == "rle " and view.movie.tracks.count == 2)
}
