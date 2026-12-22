#global private

using Core, Gui, Audio, Viewers

// MPEG-4 audio opens in the sound viewer, which reads it through the video demuxer and plays
// the first audio track.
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
