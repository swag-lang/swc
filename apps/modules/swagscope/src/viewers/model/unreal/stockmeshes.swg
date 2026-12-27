#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math

// Supplies simple local geometry for a stock mesh when its original package is absent.
func stockMesh(asset: string)->Prism.Mesh
{
    var result: Prism.Mesh
    switch asset
    {
    case "/Engine/BasicShapes/Cube":
        result.primitives.add(Prism.Primitive.box({0.5, 0.5, 0.5}))
    case "/Engine/BasicShapes/Plane":
        result.primitives.add(Prism.Primitive.rectangle({}, {0.5, 0, 0}, {0, 0, -0.5}))
    case "/Engine/MapTemplates/SM_Template_Map_Floor":
        // The template floor reaches ten meters across and its top is at the actor origin.
        result.primitives.add(Prism.Primitive.box({5, 0.25, 5}, {0, -0.25, 0}))
    default:
        return result
    }

    result.name = String.from(Path.fileName(asset) orelse asset)
    return #move result
}
