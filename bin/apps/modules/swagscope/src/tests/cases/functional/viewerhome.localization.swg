#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui

// Switching language rewords the known places without probing their paths again. The saved
// language also applies to the next launch, and a folder from history keeps its own name.
#test
{
    func launch(host: *Testing.HeadlessHost, saved: [..] const u8)->*ViewerWindow
    {
        host.setup(ViewerWindow.MinWidth, 420)
        shipFrame(host)
        registerAppStrings(ref host.app.resources)

        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.home.useSystemPlaces = true
        if saved.count
        {
            loadViewerState(window, saved)
        }

        window.sendStateEvent(.Init)
        window.showEmpty(appStrings().ui_DropTitle)
        window.applyLayout()
        completeHomeFolders(host, window.home)
        return window
    }

    func assertPlaces(home: *ViewerHome, names: [..] const string)
    {
        Testing.assertContentFits(home)
        Swag.require(not home.explored and home.places.count == names.count)
        for name, index in names
        {
            Swag.require(home.placeName(index) == name and home.placeShown(index))
        }
    }

    const FrenchPlaces: [5] string = ["Images", "Vidéos", "Musique", "Documents", "Téléchargements"]
    var saved: Array!{u8}
    scope
    {
        var host: Testing.HeadlessHost
        let window     = launch(ref host, saved.toSlice())
        let home       = window.home
        let generation = home.placesGeneration
        Swag.require(home.openButton.text() == "Open File…")
        assertPlaces(home, ["Pictures", "Videos", "Music", "Documents", "Downloads"])

        expect window.appearanceButton.setAppearanceLanguage("fr", notify: true)
        Swag.require(home.openButton.text() == "Ouvrir un fichier…")
        Swag.require(home.exploreButton.text() == "Explorer le dossier")
        assertPlaces(home, FrenchPlaces)
        Swag.require(home.placesGeneration == generation and not home.folders.started)
        saved = saveViewerState(window)
    }

    var host: Testing.HeadlessHost
    let window = launch(ref host, saved.toSlice())
    let home   = window.home
    defer expect host.app.setLanguage(ReferenceLanguage)
    Swag.require(home.openButton.text() == "Ouvrir un fichier…")
    Swag.require(home.exploreButton.text() == "Explorer le dossier")
    assertPlaces(home, FrenchPlaces)
    Swag.require(home.places[0].folder == Env.getSpecialDirectory(.UserPictures))

    window.rememberExplored(scopeTestFixtureDirectory())
    home.refresh()
    completeHomeFolders(ref host, home)
    Swag.require(home.explored and home.places.count == 1 and home.placeName(0) == "fixtures")
}
