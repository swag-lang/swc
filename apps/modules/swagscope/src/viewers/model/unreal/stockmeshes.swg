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
    case "/Engine/BasicShapes/Sphere":
        result.primitives.add(spherePrimitive(0.5, {}, withUv: true))
    case "/Engine/MapTemplates/SM_Template_Map_Floor":
        // The template floor reaches ten meters across and its top is at the actor origin.
        result.primitives.add(Prism.Primitive.box({5, 0.25, 5}, {0, -0.25, 0}))
    default:
        return result
    }

    result.name = String.from(Path.fileName(asset) orelse asset)
    return #move result
}

func spherePrimitive(radius: f32, center: Vector3, withUv = false)->Prism.Primitive
{
    const Segments = 32_u32
    const Rings    = 16_u32
    const Stride   = Segments + 1

    var sphere: Prism.Primitive
    if withUv
    {
        sphere.texCoordSets.resize(1)
    }

    for row in Rings + 1
    {
        let v = cast(f32, row) / Rings
        let y = Math.cos(v * ConstF32.Pi)
        let r = row == 0 or row == Rings ? 0_f32 : Math.sin(v * ConstF32.Pi)
        for column in Stride
        {
            let u = cast(f32, column) / Segments
            let longitude = column == Segments ? 0_f32 : u * ConstF32.TwoPi
            let normal    = Vector3{r * Math.cos(longitude), y, r * Math.sin(longitude)}
            sphere.normals.add(normal)
            sphere.positions.add(center + normal * radius)
            if withUv
            {
                sphere.texCoordSets[0].add({u, v})
            }
        }
    }

    for row in Rings
    {
        for column in Segments
        {
            let a = cast(u32, row * Stride + column)
            let b = a + Stride
            if row != 0
            {
                sphere.indices.add([a, a + 1, b])
            }

            if row != Rings - 1
            {
                sphere.indices.add([a + 1, b + 1, b])
            }
        }
    }

    return #move sphere
}
