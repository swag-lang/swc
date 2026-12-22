#global private

using Core, Core.Math

const Everything = """#usda 1.0
(
    metersPerUnit = 0.01
    startTimeCode = 1
    upAxis = "Z"
)
def Xform "World" (
    prepend variantSets = "kind"
    variants = { string kind = "a" }
)
{
    double3 xformOp:translate:pivot = (1, 2, 3)
    float3 xformOp:rotateXYZ.timeSamples = { 1: (0, 0, 0), 9: (90, 20, 10) }
    uniform token[] xformOpOrder = ["xformOp:translate:pivot", "xformOp:rotateXYZ", "!invert!xformOp:translate:pivot"]
    variantSet "kind" = { "a" { def Capsule "Pill" { double radius = 1 } } }

    def Mesh "Body"
    {
        int[] faceVertexCounts = [5, 4, 3]
        int[] faceVertexIndices = [0, 1, 2, 3, 4, 0, 4, 5, 6, 1, 6, 7]
        int[] holeIndices = [2]
        point3f[] points = [(0, 0, 0), (4, 0, 0), (1, 1, 0), (4, 4, 0), (0, 4, 0), (0, 4, 2), (0, 0, 2), (4, 0, 2)]
        texCoord2f[] primvars:st = [(0, 0), (1, 0), (1, 1), (0, 1)] ( interpolation = "faceVarying" )
        int[] primvars:st:indices = [0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3]
        color3f[] primvars:displayColor = [(1, 0, 0), (0, 1, 0), (0, 0, 1)] ( interpolation = "uniform" )
        def GeomSubset "Part"
        {
            uniform token familyName = "materialBind"
            int[] indices = [1]
        }
    }

    def PointInstancer "Set"
    {
        rel prototypes = [</World/Set/Ball>, </World/Set/Tip>]
        int[] protoIndices = [0, 1, 0]
        point3f[] positions = [(0, 0, 0), (1, 0, 0), (2, 0, 0)]
        quath[] orientations = [(1, 0, 0, 0), (0, 1, 0, 0), (1, 0, 0, 0)]
        int64[] invisibleIds = [2]
        def Sphere "Ball" {}
        def Cone "Tip" {}
    }

    def Points "Cloud" { point3f[] points = [(0, 0, 0), (1, 1, 1)] }
    def SphereLight "Lamp" { float inputs:intensity = 3; float inputs:shaping:cone:angle = 30 }
    def Camera "Lens" { float focalLength = 35 }
    def HermiteCurves "Hair" {}
}
"""

// Checks what a renderer trusts: every index of the scene names something.
func checkIndices(scene: *const Scene)
{
    for node in scene.nodes
    {
        Swag.require(node.mesh == NoMesh or node.mesh < scene.meshes.count)
        Swag.require(node.light == NoLight or node.light < scene.lights.count)
        Swag.require(node.camera == NoCamera or node.camera < scene.cameras.count)
        for child in node.children
        {
            Swag.require(child < scene.nodes.count)
        }
    }

    for mesh in scene.meshes
    {
        for primitive in mesh.primitives
        {
            let count = primitive.positions.count
            Swag.require(primitive.material < scene.materials.count and primitive.indices.count % 3 == 0)
            Swag.require(primitive.normals.isEmpty() or primitive.normals.count == count)
            Swag.require(primitive.colors.isEmpty() or primitive.colors.count == count)
            for index in primitive.indices
            {
                Swag.require(index < count)
            }

            for set in primitive.texCoordSets
            {
                Swag.require(set.isEmpty() or set.count == count)
            }
        }
    }

    for animation in scene.animations
    {
        for channel in animation.channels
        {
            Swag.require(channel.target < scene.nodes.count and channel.sampler < animation.samplers.count)
        }

        for sampler in animation.samplers
        {
            Swag.require(sampler.values.count == sampler.times.count * sampler.components)
        }
    }
}

// The importer names its extensions and recognizes its three contents.
#test
{
    var importer: Usd.Importer
    let reader:   ISceneImporter = ref importer
    for name in ["a.usd", "b.USDA", "c.usdc", "d.usdz"]
    {
        Swag.require(reader.format().matches(name))
    }

    Swag.require(reader.matches("#usda 1.0\n") and
                 reader.matches("PXR-USDC\0\0\0\0") and
                 not reader.matches("solid"))

    // Only the archives whose first file is a layer.
    func archive(name: string)->Array!{u8}
    {
        var result: #returntype
        result.resize(30)
        result[0]  = 'P'
        result[1]  = 'K'
        result[2]  = 3
        result[3]  = 4
        result[26] = cast(u8, name.count)
        result.add(name)
        return result
    }

    Swag.require(reader.matches(archive("scene.usdc").toSlice()) and not reader.matches(archive("word/a.xml").toSlice()))
}

// One document with a bit of everything goes through the whole pipeline.
#test
{
    var importer: Usd.Importer
    let reader:   ISceneImporter = ref importer
    let scene = expect reader.load(Everything, null, {})
    checkIndices(ref scene)
    Swag.require(scene.meshes.count == 5 and scene.lights.count == 1 and scene.cameras.count == 1)
    Swag.require(scene.animations.count == 1 and scene.lights[0].kind == .Spot)
    Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "UsdGeomHermiteCurves")

    discard catch reader.load(Everything, null, {maxInputBytes: 100}) as e
    {
        Swag.require(e is Errors.OverflowError)
        return
    }

    Swag.panic("an input beyond its limit was read", #curlocation)
}

// The three encodings of a document give the same scene.
#test
{
    var importer: Usd.Importer
    let reader:   ISceneImporter = ref importer
    let source = expect reader.load(Everything, null, {})
    for format in [Usd.FileFormat.Text, Usd.FileFormat.Crate, Usd.FileFormat.Package]
    {
        let bytes = expect Usd.encode(source, format)
        Swag.require(reader.matches(bytes[to 63]))

        let scene = expect reader.load(bytes.toSlice(), null, {})
        checkIndices(ref scene)
        Swag.require(scene.triangleCount() == source.triangleCount() and scene.lights.count == source.lights.count)

        let expected = source.bounds()
        let actual   = scene.bounds()
        Swag.require((actual.min - expected.min).length() < 1e-4 and (actual.max - expected.max).length() < 1e-4)
    }
}

// Reads `count` copies of `document` that each have up to three bytes replaced, and returns how
// many were accepted. A copy is refused, or gives a scene that holds together.
func loadDamaged(document: [..] const u8, replacements: string, count: u32)->u32
{
    func next(seed: *u32)->u32
    {
        deref seed = deref seed ^ (deref seed << 13)
        deref seed = deref seed ^ (deref seed >> 17)
        deref seed = deref seed ^ (deref seed << 5)
        return deref seed
    }

    var importer: Usd.Importer
    let reader:   ISceneImporter = ref importer
    var seed     = 0x2545_F491_u32
    var accepted = 0_u32
    for count
    {
        var bytes: Array!{u8}
        bytes.add(document)
        for 1 + next(ref seed) % 3
        {
            let byte = next(ref seed) % cast(u32, replacements.count ? replacements.count : 256)
            bytes[next(ref seed) % cast(u32, bytes.count)] = replacements.count ? replacements[byte] : cast(u8, byte)
        }

        let scene = catch reader.load(bytes.toSlice(), null, {maxVertices: 100000, maxInstances: 1000}) as e
        {
            Swag.require(Utf8.startsWith(Errors.message(e), "USD "))
            continue
        }

        checkIndices(ref scene)
        accepted += 1
    }

    return accepted
}

#test
{
    Swag.require(loadDamaged(Everything, "0123456789-e.()[],", 600) > 50)
}

#test
{
    var importer: Usd.Importer
    let reader:   ISceneImporter = ref importer
    let scene = expect reader.load(Everything, null, {})
    for format in [Usd.FileFormat.Crate, Usd.FileFormat.Package]
    {
        let document = expect Usd.encode(scene, format)
        discard loadDamaged(document.toSlice(), "", 400)
    }
}
