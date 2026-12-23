#global private

using Core, Gui, Viewers
using Viewers.Model

// Inspect the live catalog in each built-in reader, including commands provided by its plugin.
#test
{
    defer Sound.releaseEngine()
    let registry = createViewerPluginRegistry()
    for ref plugin in registry.plugins
    {
        var host: Testing.HeadlessHost
        let file   = scopeTestFixturePath(plugin.smokeFixture)
        let window = plugin.key == "archive" ? framedViewerWindow(ref host, file, false) :
                     picturedWindowAs(ref host, file, plugin.key, false)
        defer host.shutdown()
        registerAppStrings(ref host.app.resources)
        defer expect host.app.setLanguage(ReferenceLanguage)
        Swag.require(window.currentView != null or window.isExploring(), file)
        Swag.require(window.pluginIcon(plugin).isValid(), plugin.key)

        // The camera commands belong to the 3D view, which a host without a Vulkan device cannot create.
        if plugin.key == "model" and window.currentView is ModelView
        {
            for id in [Prism.ViewCommands.Camera.name, Prism.ViewCommands.MoveCamera.name]
            {
                let state = window.sendComputeCommandStateEvent(id)
                Swag.require(state.accepted and state.argumentRequired and not state.argumentHelp.isEmpty(), id)
            }
        }

        window.lens.open(">")
        var commands: u32
        for section in window.lens.results.sections where section and not section.inline
        {
            for ref entry in section.entries where (entry.commandId() or entry.run) and entry.lead.isEmpty() and not entry.paint
            {
                let id = entry.commandId() orelse ""
                Swag.require(id.count and not entry.run, entry.title)
                Swag.require(window.sendComputeCommandStateEvent(id).accepted, id)
                if not entry.bindId.isEmpty()
                {
                    Swag.require(id.count and entry.bindId == id and not entry.run, entry.title)
                }

                if not Slice.contains(Picture.PictureCommands.ZoomPresets, id)
                {
                    Swag.require(entry.glyph.isValid(), entry.title)
                }

                commands += 1
            }
        }

        Swag.require(commands > 10, file)

        expect host.app.setLanguage("fr")
        var quit = ""
        for section in window.lens.results.sections where section
        {
            for ref entry in section.entries where entry.id == ViewerCommands.Quit
            {
                quit = entry.title
            }
        }

        Swag.require(quit == "Quitter", plugin.key)

        // What the console says of each argument is translated too.
        for section in window.lens.results.sections where section
        {
            for ref entry in section.entries where entry.commandId() != null
            {
                let state = window.sendComputeCommandStateEvent(entry.commandId() orelse "")
                if let type = state.argumentType
                {
                    for option in CommandLine.options(type) where option.help.count
                    {
                        Swag.require(Properties.resolveText(option.help) != option.help, option.help)
                    }
                }
            }
        }

        window.lens.close()
    }
}

// A viewer command works by identifier before the lens opens and shares its current state.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/comprehensive.txt"), true)
    let id     = "scope.text.wrap"
    let before = window.sendComputeCommandStateEvent(id)
    Swag.require(before.accepted and before.updatedFields.has(.Name))
    window.sendCommandEvent(id)
    let after = window.sendComputeCommandStateEvent(id)
    Swag.require(after.accepted and after.checked != before.checked)
    Swag.require(not window.lens.isOpen())

    window.lens.open(Format.toString(">%", after.name))
    let row = unwrap window.lens.chosenEntry()
    Swag.require(row.commandId() == id and row.checked == after.checked and not row.run)
    window.lens.runChosen()
    host.pumpPostedEvents()
    Swag.require(window.sendComputeCommandStateEvent(id).checked == before.checked)
    let view = assume cast(*PlainText.Panel, window.currentView)
    window.sendCommandEvent("scope.text.setZoom", ["--percent", "125"])
    Swag.require(view.zoomPercent == 125)
    window.sendCommandEvent("scope.text.setZoom", ["--percent=100"])
}

// Plugin rows retain their glyph through filtering, checked/disabled state and execution.
#test
{
    var ran:  bool
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    var unrelated        = Testing.lensResults("unrelated")
    var unrelatedEntries = Viewer.LensEntries.create(ref unrelated, "Text", host.theme)
    Swag.require(unrelatedEntries.add("Wrap", .Wrap, func() {}) == null)
    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "Text", host.theme)
    let reset   = unwrap entries.addZoom(.Reset, 100, func|ran = ref ran|() { deref ran = true })
    let upper   = unwrap entries.addZoom(.In, Viewer.MaxZoom, func() {})
    Swag.require(reset.glyph == host.theme.icon(.ActualSize, host.theme.metrics.menuPopup_IconSize))
    Swag.require(reset.checked and not reset.disabled and reset.shortcut.count != 0)
    Swag.require(upper.disabled and upper.glyph.isValid())
    reset.run!()
    Swag.require(ran)
}

// Removing history is critical in every command-based presentation, including the lens.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/comprehensive.txt"), true)
    for id in [ViewerCommands.Forget, ViewerCommands.ClearHistory]
    {
        let state = window.sendComputeCommandStateEvent(id)
        Swag.require(state.updatedFields.has(.Icon) and state.icon.isValid())
        Swag.require(state.updatedFields.has(.RenderingHint) and state.renderingHint.has(.Critical))
        let menu = MenuCtrl.createPopup(window, owner: window)
        let item = menu.addItem(id)
        menu.updateState()
        Swag.require(item.critical and item.icon.isValid())
        menu.destroy()
    }
}

// The console explains each argument of a command under its line, in the language of the
// application, and takes a bare word as the value of the first one.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/comprehensive.txt"), true)
    registerAppStrings(ref host.app.resources)
    defer expect host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")

    window.lens.open(">scope.text.setZoom 125")
    let line = unwrap window.lens.chosenEntry()
    Swag.require(not line.disabled and line.arguments.count == 1 and line.arguments[0] == "--percent=125")
    let table = unwrap window.lens.results.sections[1]
    Swag.require(table.entries.count == 1 and table.entries[0].title == "--percent")
    Swag.require(table.entries[0].detail == "125" and table.entries[0].about == "Zoom, en pourcentage entier.")

    window.lens.runChosen()
    host.pumpPostedEvents()
    let view = assume cast(*PlainText.Panel, window.currentView)
    Swag.require(view.zoomPercent == 125)
    window.sendCommandEvent("scope.text.setZoom", ["--percent=100"])
}
