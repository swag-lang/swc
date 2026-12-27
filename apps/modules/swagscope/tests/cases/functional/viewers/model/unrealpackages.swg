#global private

using Core, Core.Math, Viewers.Model.Unreal

#test
{
    let root = Path.combine("ExampleProject", "Content")
    let asset = expect projectAsset(root, "/Game/Geometry/Block")
    Swag.require(asset == Path.combine(root, "Geometry", "Block.uasset"))

    for path in ["/Game/", "/Game/../Sidecar", "/Game/.. /Sidecar", "/Game//Sidecar",
                 "/Game/Folder\\Sidecar", "/Game/C:Sidecar", "/Game/Folder?/Sidecar", "/../Sidecar"]
    {
        var rejected = false
        catch
        {
            discard try projectAsset(root, path)
        }
        {
            rejected = true
        }

        Swag.require(rejected)
    }
}

#test
{
    let cube  = stockMesh("/Engine/BasicShapes/Cube")
    let plane = stockMesh("/Engine/BasicShapes/Plane")
    let floor = stockMesh("/Engine/MapTemplates/SM_Template_Map_Floor")
    Swag.require(cube.primitives.count == 1 and cube.primitives[0].triangleCount() == 12)
    Swag.require(cube.bounds().min == Vector3{-0.5, -0.5, -0.5})
    Swag.require(cube.bounds().max == Vector3{0.5, 0.5, 0.5})
    Swag.require(plane.primitives[0].normals[0] == Vector3{0, 1, 0})
    Swag.require(floor.bounds().min == Vector3{-5, -0.5, -5})
    Swag.require(floor.bounds().max == Vector3{5, 0, 5})
    Swag.require(stockMesh("/Game/Cube").primitives.isEmpty())
    Swag.require(stockMesh("/Engine/EngineSky/SM_SkySphere").primitives.isEmpty())
}
