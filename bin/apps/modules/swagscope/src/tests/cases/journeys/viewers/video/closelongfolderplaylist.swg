#global if #command == Swag.CompilerCommand.Test
#global private

using Audio, Core, Gui

// Let ten-second MP4s play through several folder transitions before closing their tab.
#[Swag.TestTag("integration.application.journey")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var journey: ScopeJourney
    journey.setup(withWorkspace: true)
    let workspace = unwrap journey.window.workspace
    let folder    = Path.combine(journey.root, "Films")
    expect Directory.create(folder)
    var films: Array!{String}
    for name in ["clip01.mp4", "clip02.mp4", "clip03.mp4", "clip04.mp4", "clip05.mp4",
                 "clip06.mp4", "clip07.mp4", "clip08.mp4", "clip09.mp4", "clip10.mp4"]
    {
        films.add(journey.copyData("viewer.ten-second.mp4", Path.combine("Films", name)))
    }

    workspace.openDocument(folder)
    let explorerReady = func|workspace, folder = ref folder|()->bool
    {
        let document = workspace.activeDocument()
        return document.isExploring() and
               not document.explorer!.load.started and
               Path.equals(document.explorer!.listing.path, deref folder)
    }

    journey.waitFor("Explorer loaded the ten-film folder", explorerReady)
    Swag.require(workspace.activeDocument().explorer!.entries.count == films.count)

    let folderTab = workspace.activeDocument()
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

    for index in 1 until 4
    {
        expectedPath = films[index]
        journey.waitFor(Format.toString("Ten-second folder playlist film % is playing", index + 1), playingFile)
    }

    workspace.closeScene(workspace.active)
    Swag.require(workspace.scenes.count == 1 and workspace.scene()!.views.count == 1)
    journey.waitFor("closing the playlist restored its Explorer tab", explorerReady)
    Swag.require(Path.equals(workspace.activeDocument().explorer!.listing.path, folder))
    journey.waitFor("video retirement finished", func|workspace|()->bool => workspace.retiring.isEmpty())
}
