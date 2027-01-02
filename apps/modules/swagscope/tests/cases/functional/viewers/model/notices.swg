#global #[Swag.StrictSafety]
#global private

using Core, Gui
using Viewers.Model

// The importer notices are counted on the reading line and listed by a command.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Scene = #raw """

        {
        "asset": {"version": "2.0"},
        "extensionsUsed": ["EXT_scope_unknown"],
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [-1, -1, 0], "max": [1, 1, 0]}],
        "bufferViews": [{"buffer": 0, "byteLength": 36}],
        "buffers": [{"byteLength": 36, "uri": "data:application/octet-stream;base64,AACAvwAAgL8AAAAAAACAPwAAgL8AAAAAAAAAAAAAgD8AAAAA"}]
        }

        """
    let fileName = Testing.tempFilePath("scope-model-notices-", ".gltf")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Scene)
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, fileName, false)
    defer host.shutdown()
    let view = assume cast(*ModelView, window.currentView)
    discard showModelFrame(ref host, window, view)

    Swag.require(Utf8.contains(view.identity(), "1 import notices"), view.identity())
    let notices = expect window.lens.runMcpCommand(#raw """{"name":"scope.model.notices"}""")
    Swag.require(Utf8.contains(notices, "EXT_scope_unknown"), notices)
}
