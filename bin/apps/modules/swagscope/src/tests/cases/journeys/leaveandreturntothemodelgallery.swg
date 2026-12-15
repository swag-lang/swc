#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui

// Leaving a cold model gallery for Places retires its queued previews. Returning can render the
// whole gallery, including a healthy model following a damaged file.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: ScopeJourney
    journey.setup(withWorkspace: true)
    let window = journey.window
    let folder = Path.combine(journey.root, "Models")
    expect Directory.create(folder)
    expect File.writeAllText(Path.combine(folder, "a-damaged.gltf"), "{")
    for index in 4
    {
        expect File.writeAllText(Path.combine(folder, Format.toString("model-%.obj", index)),
                                 "v -1 -1 0\nv 1 -1 0\nv 0 1 0\nf 1 2 3\n")
    }

    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Names)
    journey.waitFor("models listed", func|explorer|()->bool => not explorer.load.started and explorer.shown.count == 5)
    explorer.setMode(.Medium)
    explorer.requestPreview()
    let generation = explorer.generation
    Swag.require(explorer.previews[0].started)
    window.sendCommandEvent(ViewerCommands.Places)
    journey.waitFor("Places shown during preview work", func|window|()->bool => not window.isExploring() and window.home.isLocallyVisible())
    Swag.require(explorer.generation != generation and explorer.cached.isEmpty())

    Swag.require(window.runWindowCommand(ViewerCommands.OpenPlace, [Format.toString("--path=%", folder)]))
    journey.waitFor("model gallery rendered", func|explorer|()->bool
    {
        return explorer.isLocallyVisible() and not explorer.load.started and
               explorer.shown.count == 5 and explorer.cached.count == 4 and explorer.entries[0].previewFailure == .Error
    })
    for ref entry in explorer.entries where Path.hasExtension(entry.path, ".obj")
    {
        Swag.require(entry.texture.isValid() and entry.framing.contain, entry.name.toString())
    }
}
