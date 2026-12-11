#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// The optional Binary report pairs authored CAD records with its fitted drawing preview.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let path   = scopeTestFixturePath("qualification/dxf/north-basin.dxf")
    let window = picturedWindowAs(ref host, path, "binary", false)
    defer host.shutdown()
    Swag.require(window.currentView is Binary.Panel)
    photographViewer(ref host, window, "viewer.binary.dxf")
}
