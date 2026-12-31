#global #[Swag.StrictSafety]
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
    case "/Engine/BasicShapes/Cylinder":
        result.primitives.add(stockRoundPrimitive(0.5))
    case "/Engine/BasicShapes/Cone":
        result.primitives.add(stockRoundPrimitive(0))
    case "/Engine/MapTemplates/SM_Template_Map_Floor":
        // The template floor reaches ten meters across and its top is at the actor origin.
        result.primitives.add(Prism.Primitive.box({5, 0.25, 5}, {0, -0.25, 0}))
    default:
        return result
    }

    result.name = String.from(Path.fileName(asset) orelse asset)
    return #move result
}

// The stock round shapes share a one-meter box centered at the actor origin.
private func stockRoundPrimitive(topRadius: f32)->Prism.Primitive
{
    const Segments = 32_u32
    const Radius   = 0.5_f32
    const Stride   = Segments + 1
    var part: Prism.Primitive
    part.texCoordSets.resize(1)
    let uv = ref part.texCoordSets[0]
    for i in Stride
    {
        let u = cast(f32, i) / Segments
        let angle = i == Segments ? 0_f32 : u * ConstF32.TwoPi
        let radial = Vector3{Math.cos(angle), 0, Math.sin(angle)}
        let normal = Vector3{radial.x, Radius - topRadius, radial.z}.normalized()
        part.positions.add([radial * topRadius + Vector3.UnitY * 0.5, radial * Radius - Vector3.UnitY * 0.5])
        part.normals.add([normal, normal])
        uv.add([Vector2{u, 0}, {u, 1}])
    }

    for i in Segments
    {
        let a = cast(u32, i) * 2
        if topRadius > 0
        {
            part.indices.add([a, a + 2, a + 1])
        }
        part.indices.add([a + 2, a + 3, a + 1])
    }

    // Duplicate the rim so that the cap has a flat shading normal and its own UV island.
    for sign in [-1_f32, 1]
    {
        let radius = sign < 0 ? Radius : topRadius
        if not radius
        {
            continue
        }

        let center = cast(u32, part.positions.count)
        let origin = Vector3{0, sign * 0.5, 0}
        let normal = Vector3{0, sign, 0}
        part.positions.add(origin)
        part.normals.add(normal)
        uv.add({0.5, 0.5})
        for i in Segments
        {
            let rim = part.positions[i * 2 + (sign < 0 ? 1_u32 : 0_u32)]
            part.positions.add(rim)
            part.normals.add(normal)
            uv.add({0.5 + rim.x / (2 * radius), 0.5 - sign * rim.z / (2 * radius)})
        }

        for i in Segments
        {
            let a = center + 1 + cast(u32, i)
            let b = center + 1 + (cast(u32, i) + 1) % Segments
            part.indices.add(sign < 0 ? [center, a, b] : [center, b, a])
        }
    }

    return #move part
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
