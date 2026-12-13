#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// The MCP catalog discovers the active reader's typed command and queues the same GUI event.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/comprehensive.txt"), true)
    defer host.shutdown()

    let catalog = expect window.lens.listMcpCommands(#raw """{"query":"scope.text.setZoom"}""")
    Swag.require(Utf8.contains(catalog, "scope.text.setZoom") and Utf8.contains(catalog, "--percent=125"))
    let call = expect window.lens.runMcpCommand(#raw """{"name":"scope.text.setZoom","arguments":["--percent","125"]}""")
    Swag.require(Utf8.contains(call, "queued"))
    host.pumpPostedEvents()

    let view = assume cast(*PlainText.Panel, window.currentView)
    Swag.require(view.zoomPercent == 125 and not window.lens.isOpen())
    var commands: Commands.Catalog
    expect window.lens.registerCommands(ref commands)
    expect commands.run(Lens.ApplicationTarget, "scope.text.setZoom", ["--percent=100"])
    Swag.require(view.zoomPercent == 100)
}
