#global private

using Core, Gui, Viewers

// STL, PLY and USD meshes route to the model viewer by default and import with their geometry.
#test
{
    let registry = createViewerPluginRegistry()
    for name in ["stl/tetrahedron.stl", "ply/tetrahedron.ply", "usda/tetrahedron.usda", "usdz/tetrahedron.usdz"]
    {
        let path    = scopeTestFixturePath(name)
        let choices = registry.choices(path)
        Swag.require(choices.count > 0 and registry.plugins[choices[0].pluginIndex].key == "model")

        let scene = expect Prism.Scene.load(path)
        Swag.require(scene.triangleCount() == 4)
        Swag.require(scene.meshes[0].primitives[0].normals.count > 0 or name != "stl/tetrahedron.stl")
    }
}
