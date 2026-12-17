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
