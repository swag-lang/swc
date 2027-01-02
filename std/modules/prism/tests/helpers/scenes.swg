#global internal

using Core, Core.Math

// Builders of the small scenes the traced and emissive lighting tests render.

// Returns a Lambertian material of albedo `albedo`, with no specular layer, emitting `emission`.
func lambertian(albedo: Vector3, emission: Vector3 = {}, strength: f32 = 1)->Material
{
    var result: #returntype
    result.baseColor        = {albedo.x, albedo.y, albedo.z, 1}
    result.metallic         = 0
    result.roughness        = 1
    result.specular.factor  = 0
    result.emissive         = emission
    result.emissiveStrength = strength
    return result
}

// Adds to `primitive` the quad of corner `origin` and edges `u` and `v`, facing `u` cross `v`.
func addQuad(primitive: *Primitive, origin, u, v: Vector3)
{
    let first  = cast(u32, primitive.positions.count)
    let normal = u.cross(v).normalized()
    let corners: [4] Vector3 = [origin, origin + u, origin + u + v, origin + v]
    for corner in corners
    {
        primitive.positions.add(corner)
        primitive.normals.add(normal)
    }

    let indices: [6] u32 = [first, first + 1, first + 2, first, first + 2, first + 3]
    primitive.indices.add(indices)
}

// Returns a primitive of material `material`.
func primitiveOf(material: u32)->Primitive
{
    var result: #returntype
    result.material = material
    return result
}

// Returns the segments that `indices` name by pairs among `positions`.
func linesOf(positions: [..] const Vector3, indices: [..] const u32, material: u32)->MarkSet
{
    var result = MarkSet{kind: .Lines, material: material}
    result.positions.add(positions)
    result.indices.add(indices)
    return result
}

// Adds a sphere of radius `radius` around the origin, `rings` by `2 * rings` quads, to `primitive`.
func addSphere(primitive: *Primitive, radius: f32, rings: u32)
{
    let segments = rings * 2
    for ring in 0 to rings
    {
        let theta = cast(f32, ring) / cast(f32, rings) * Math.ConstF32.Pi
        for segment in 0 to segments
        {
            let phi    = cast(f32, segment) / cast(f32, segments) * Math.ConstF32.TwoPi
            let normal = Vector3{Math.sin(theta) * Math.cos(phi), Math.cos(theta), Math.sin(theta) * Math.sin(phi)}
            primitive.positions.add(normal * radius)
            primitive.normals.add(normal)
        }
    }

    for ring in rings
    {
        for segment in segments
        {
            let a = ring * (segments + 1) + segment
            let b = a + segments + 1
            let quad: [6] u32 = [a, a + 1, b, a + 1, b + 1, b]
            primitive.indices.add(quad)
        }
    }
}

// Places a mesh of `primitives` at the root of `scene`.
func placeMesh(scene: *Scene, primitives: #move Array!{Primitive})
{
    var mesh: Mesh
    mesh.primitives = #move primitives
    scene.nodes.add(Node{mesh: cast(u32, scene.meshes.count)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
    scene.meshes.add(#move mesh)
}

// Returns an equirectangular environment of uniform radiance `radiance`.
func uniformEnvironment(radiance: f32)->Pixel.Image
{
    var result = Pixel.Image.create(64, 32, .RGBF32)
    let texels = cast([*] f32, result.pixels.storage())
    for index in 64 * 32 * 3
    {
        texels[index] = radiance
    }

    return result
}

// Returns the resource of the last frame of `renderer` that the live pass `pass` uses as `usage`
// and that is named `resource`, or null.
func accessOf(renderer: *const Renderer, pass: string, resource: string, usage: GraphUsage)->maybe *const GraphResourceEntry
{
    for entry in renderer.graph.passes where entry.live and entry.name == pass
    {
        for access in renderer.graph.accesses.toSlice()[entry.firstAccess until entry.firstAccess + entry.accessCount] where access.usage == usage
        {
            let used = ref renderer.graph.resources[access.resource]
            if used.name == resource
            {
                return used
            }
        }
    }

    return null
}

// Returns how many live passes of the last frame of `renderer` are named `name`.
func livePasses(renderer: *const Renderer, name: string)->u32
{
    var result = 0_u32
    for pass in renderer.graph.passes where pass.live and pass.name == name
    {
        result += 1
    }

    return result
}

// Checks where the frame writes visibility IDs and reports whether they share the G-buffer.
func requireVisibilityPath(renderer: *const Renderer, screenSpace, visibility: bool)->bool
{
    let combined = visibility and screenSpace and renderer.device.features().maxColorImages >= 4
    Swag.require(renderer.visibilityFrame == visibility)
    Swag.require(renderer.visibilityInGBuffer == combined)
    Swag.require(livePasses(renderer, "visibility") == (visibility and not combined ? 1 : 0))
    if combined
    {
        Swag.require(livePasses(renderer, "g-buffer") == 1)
    }

    return combined
}

// Returns a scene of one unit cube.
func screenCube()->Scene
{
    var result:    #returntype
    var primitive: Primitive
    for corner in 8
    {
        primitive.positions.add({(corner & 1) ? 0.5 : -0.5, (corner & 2) ? 0.5 : -0.5, (corner & 4) ? 0.5 : -0.5})
    }

    let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                           2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
    primitive.indices.add(faces)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(Material{baseColor: {0.8, 0.8, 0.8, 1}})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

// Renders `frames` frames of a cube at the requested size. Callers testing history across
// target or setting changes keep the same extracted `world` across calls.
func renderScreenSpace(device: *RecordingDevice, renderer: *Renderer, frames, width, height: u32, world: maybe *RenderWorld = null)
{
    let gpu: IDevice = device
    let scene        = screenCube()
    var temporary: RenderWorld
    let current = world orelse ref temporary
    if not current.lifetime
    {
        expect renderer.upload(ref scene)
        settleUploadedImages(renderer)
        current.extract(ref scene)
    }

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: width, height: height})
    defer gpu.destroyTarget(target)
    for _ in frames
    {
        expect renderer.render(current, camera, target, {0, 0, 0, 1})
    }
}
