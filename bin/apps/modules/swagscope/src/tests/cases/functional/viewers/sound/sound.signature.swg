#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Audio, Viewers

// The real registry offers renamed sounds by content, and the viewer plays their sample stream.
#test
{
    let registry = createViewerPluginRegistry()
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    for name in ["wav/sample.wav", "flac/sample.flac"]
    {
        let temporary = Testing.tempFilePath("scope-sound-signature-", ".dat")
        defer discard catch File.delete(temporary)
        let bytes = expect File.readAllBytes(scopeTestFixturePath(name))
        expect File.writeAllBytes(temporary, bytes.toSlice())

        let choices = registry.choices(temporary)
        var index   = Swag.U64.Max
        for choice in choices where choice.key == "sound"
        {
            Swag.require(choice.source == .Content)
            index = choice.pluginIndex
        }

        Swag.require(index != Swag.U64.Max)
        var host: Testing.HeadlessHost
        host.setup(640, 360)
        let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 80, 36})
        let result   = openTestViewer(registry.plugins[index], ref host.root, temporary, commandParent: commands)
        let view     = assume cast(*Sound.Panel, result.view)
        waitForSoundOpen(ref host, view)
        Swag.require(view.playButton.isEnabled() and view.sound.sampleFrameCount() > 0)
    }
}
