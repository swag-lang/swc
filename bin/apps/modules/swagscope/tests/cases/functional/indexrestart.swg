#global private

using Core, Gui

#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)

    let first  = scopeTestFixturePath("txt/comprehensive.txt")
    let second = scopeTestFixturePath("cpp/sample.cpp")
    let third  = scopeTestFixturePath("md/sample.md")
    workspace.openScene([first], .Single)
    workspace.openScene([second, third], .SideBySide)
    Swag.require(workspace.scenes.count == 2)

    let path = Testing.tempFilePath("scope-index-restart-", ".tagbin")
    defer discard catch File.delete(path)
    var state = IndexRestartSession{bounds: {80, 90, 1080, 640}, query: "/report", page: 64,
                                    command: ViewerCommands.Open, selection: "--path=report.md"}
    expect state.save(workspace, path)
    let restored = expect IndexRestartSession.load(path)
    Swag.require(restored.active and restored.tab == 1 and restored.scenes.count == 2)
    Swag.require(restored.scenes[0].views[0].path == first)
    Swag.require(restored.scenes[1].layout == .SideBySide and restored.scenes[1].views.count == 2)
    Swag.require(restored.scenes[1].views[0].path == second and restored.scenes[1].views[1].path == third)
    Swag.require(restored.bounds == state.bounds and restored.query == "/report")
    Swag.require(restored.page == 64 and restored.selection == "--path=report.md")
    Swag.require(indexRestartArgument(["swagscope", "--resume-ntfs=example"]) == "example")

    host.shutdown()

    var replacementHost: Testing.HeadlessHost
    let replacement = testWorkspace(ref replacementHost)
    defer replacementHost.shutdown()
    replacement.indexRestartSession = #move restored
    replacement.restoreIndexRestart()
    Swag.require(replacement.scenes.count == 2 and replacement.active == 1)
    Swag.require(replacement.scene()!.views.count == 2)
    Swag.require(replacement.activeDocument().lens.query() == "/report")
}
