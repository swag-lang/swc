#global if #command == Swag.CompilerCommand.Test and WINDOWS and #hastag("vault.preview.integration")
#global private

using Audio, Core, Gui

// Cycle ten-second MP4s on a Swag Vault mount, then close while the playlist wraps.
#[Swag.TestTag("integration.application.journey")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var folder = Env.variable("SWAG_VAULT_PREVIEW_ROOT")
    Path.normalize(ref folder)
    Swag.require(Directory.exists(folder))
    var films: Array!{String}
    for name in ["clip01.mp4", "clip02.mp4", "clip03.mp4", "clip04.mp4", "clip05.mp4",
                 "clip06.mp4", "clip07.mp4", "clip08.mp4", "clip09.mp4", "clip10.mp4"]
    {
        var path = Path.combine(folder, name)
        Path.normalize(ref path)
        Swag.require(File.exists(path))
        films.add(#move path)
    }

    var journey: ScopeJourney
    journey.setup(withWorkspace: true)
    let workspace = unwrap journey.window.workspace
    workspace.newTab()
    let folderTab = workspace.activeDocument()
    folderTab.openExplorer(folder)
    let explorer      = unwrap folderTab.explorer
    let explorerReady = func|workspace, folder = ref folder|()->bool
    {
        let document = workspace.activeDocument()
        return document.isExploring() and
               not document.explorer!.load.started and
               Path.equals(document.explorer!.listing.path, deref folder)
    }

    journey.waitFor("Explorer loaded the mounted film folder", explorerReady)
    Swag.require(explorer.entries.count == films.count)

    folderTab.runFileAction(TabCommands.OpenItem, films[0])
    Swag.require(workspace.scenes.count == 2 and workspace.active != 0)
    let videoTab = workspace.activeDocument()
    journey.waitForFile(films[0], videoTab)
    videoTab.setPlayMode(.Folder)

    var expectedPath: String
    let playingFile = func|videoTab, expectedPath = ref expectedPath|()->bool
    {
        if videoTab.currentFile != deref expectedPath or
           not videoTab.pendingFile.isEmpty() or
           videoTab.activeChoiceIndex >= videoTab.instances.count
        {
            return false
        }

        let instance = ref videoTab.instances[videoTab.activeChoiceIndex]
        if instance.view is Viewers.Film.Panel as view
        {
            Swag.require(instance.failureReason.isEmpty())
            return view.hasFrame and view.playing
        }

        return false
    }

    for index in 1 until films.count
    {
        expectedPath = films[index]
        journey.waitFor(Format.toString("Vault playlist film % is playing", index + 1), playingFile)
    }

    let first = films[0].toString()
    journey.waitFor("Vault playlist queued film 1 again",
                    func|videoTab, first|()->bool => videoTab.pendingFile == first)

    let closed = videoTab.runCommand(TabCommands.Close)
    Swag.require(closed and workspace.scenes.count == 1 and workspace.scene()!.views.count == 1)
    journey.waitFor("closing the Vault playlist restored its Explorer tab", explorerReady)
    Swag.require(Path.equals(workspace.activeDocument().explorer!.listing.path, folder))
    journey.waitFor("Vault-backed video retirement finished", func|workspace|()->bool => workspace.retiring.isEmpty())
}
