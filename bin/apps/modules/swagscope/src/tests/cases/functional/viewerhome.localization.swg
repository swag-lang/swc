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

    // Names the known folders this machine has, in the order of the page.
    func assertPlaces(home: *ViewerHome, names: [..] const string)
    {
        Testing.assertContentFits(home)
        var expected: Array!{string}
        for kind, index in ViewerHomeFolders.SystemPlaceKinds where Directory.exists(Env.getSpecialDirectory(kind))
        {
            expected.add(names[index])
        }

        Swag.require(not home.explored and home.places.count == expected.count)
        for name, index in expected
        {
            Swag.require(home.placeName(index) == name and home.places[index].group == .Folders)
        }
    }

    const EnglishPlaces: [6] string = ["Desktop", "Documents", "Downloads", "Pictures", "Videos", "Music"]
    const FrenchPlaces:  [6] string = ["Bureau", "Documents", "Téléchargements", "Images", "Vidéos", "Musique"]
    var saved: Array!{u8}
    scope
    {
        var host: Testing.HeadlessHost
        let window     = launch(ref host, saved.toSlice())
        let home       = window.home
        let generation = home.placesGeneration
        Swag.require(home.openButton.text() == "Open File…")
        assertPlaces(home, EnglishPlaces)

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
    window.rememberExplored(scopeTestFixtureDirectory())
    home.refresh()
    completeHomeFolders(ref host, home)
    Swag.require(home.explored and
                 home.places.back().group == .Recent and
                 home.placeName(home.places.count - 1) == "fixtures")
}
