#global internal

using Core, Core.Math

// Serves no file: the documents of these tests refer to none.
struct EmptyAssetSource {}

impl Usd.IAssetSource for EmptyAssetSource
{
    mtd impl read(path: string)->Array!{u8} fail
    {
        fail Usd.invalidError("USD test file % does not exist", path)
    }
}

// Builds the scene of the USDA document `body`, whose header is added, in meters with Y up.
func sceneOfUsda(body: string, metadata: string = "metersPerUnit = 1", options: ImportOptions = {})->Scene fail
{
    var source: EmptyAssetSource
    let text   = Format.toString("#usda 1.0\n(\n%\n)\n%", metadata, body)
    let layer  = try Usd.readText(text.toSlice(), "test.usda")
    let assets: Usd.IAssetSource = ref source
    let stage  = try Usd.compose(layer, assets)
    var result = try Usd.buildScene(stage.layer, assets, options, stage.variants.toSlice())
    result.ignoredExtensions.add(stage.missing.toSlice())
    return result
}

// Returns the message of the failure of `sceneOfUsda`, empty when it succeeds.
func failureOfUsda(body: string, options: ImportOptions = {})->String
{
    discard catch sceneOfUsda(body, options: options) as e
    {
        return Errors.message(e)
    }

    return {}
}

func isNear(a, b: Vector3, tolerance: f32 = 1e-5)->bool => a.isEqualEpsilon(b, tolerance)

// Returns the node named `name`, which the scene must have.
func nodeNamed(scene: *const Scene, name: string)->u32
{
    for node, index in scene.nodes where node.name == name
    {
        return cast(u32, index)
    }

    Swag.panic("the scene has no such node", #curlocation)
}

// Returns whether every triangle of `primitive` faces the way its vertex normals point.
func facesOutward(primitive: *const Primitive)->bool
{
    for triangle in primitive.triangleCount()
    {
        let a      = primitive.indices[triangle * 3]
        let b      = primitive.indices[triangle * 3 + 1]
        let c      = primitive.indices[triangle * 3 + 2]
        let origin = primitive.positions[a]
        let area   = (primitive.positions[b] - origin).cross(primitive.positions[c] - origin)
        let normal = primitive.normals[a] + primitive.normals[b] + primitive.normals[c]
        if area.dot(normal) <= 0
        {
            return false
        }
    }

    return true
}

// Encodes `scene`, reads it back through the whole importer, and checks what must survive.
func roundTripUsd(scene: Scene, format: Usd.FileFormat, options: Usd.ExportOptions = {})->Scene
{
    let bytes = expect Usd.encode(scene, format, options)
    if format == .Package
    {
        var source = expect Usd.PackageSource.open(bytes.toSlice())
        let name   = source.package.defaultLayer()
        let layer  = expect Usd.readLayer(unwrap source.package.read(name), name)
        let stage  = expect Usd.compose(layer, ref source)
        Swag.require(stage.missing.isEmpty())
        return expect Usd.buildScene(stage.layer, ref source, {}, stage.variants.toSlice())
    }

    var source = Usd.FileSource.create(null, Swag.U64.Max, 0)
    let layer  = expect Usd.readLayer(bytes.toSlice(), "scene.usd")
    let stage  = expect Usd.compose(layer, ref source)
    Swag.require(stage.missing.isEmpty())
    return expect Usd.buildScene(stage.layer, ref source, {}, stage.variants.toSlice())
}

// Returns vertex `vertex` of mesh node `node`, morphed then skinned, in the world.
func deformed(scene: *const Scene, node: u32, vertex: u64)->Vector3
{
    let placed    = ref scene.nodes[node]
    let primitive = ref scene.meshes[placed.mesh].primitives[0]
    let skin      = ref scene.skins[placed.skin]
    let world     = scene.worldTransforms()
    var point     = primitive.positions[vertex]
    for ref target, index in primitive.targets where not target.positions.isEmpty()
    {
        point += target.positions[vertex] * placed.weights[index]
    }

    var result: Vector3
    for ref set in primitive.influences
    {
        let weights         = set.weights[vertex]
        let weight: [4] f32 = [weights.x, weights.y, weights.z, weights.w]
        for slot in 4_u32 where weight[slot] > 0
        {
            let joint  = set.joints[vertex * 4 + slot]
            let matrix = skin.inverseBindMatrices[joint].multiplied(world[skin.joints[joint]])
            result += matrix.transformPoint(point) * weight[slot]
        }
    }

    return result
}
