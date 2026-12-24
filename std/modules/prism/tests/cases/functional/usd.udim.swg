#global private

using Core, Core.Math

const TiledLook = """
    def Material "Look"
    {
        token outputs:surface.connect = </Look/S.outputs:surface>
        def Shader "S"
        {
            uniform token info:id = "UsdPreviewSurface"
            color3f inputs:diffuseColor.connect = </Look/Color.outputs:rgb>
            float inputs:roughness.connect = </Look/Rough.outputs:r>
            token outputs:surface
        }
        def Shader "Color"
        {
            uniform token info:id = "UsdUVTexture"
            asset inputs:file = @maps/color.<UDIM>.png@
            float4 inputs:fallback = (0.25, 0.5, 0.75, 1)
            float2 inputs:st.connect = </Look/Place.outputs:result>
            float3 outputs:rgb
        }
        def Shader "Place"
        {
            uniform token info:id = "UsdTransform2d"
            float2 inputs:in.connect = </Look/Uv.outputs:result>
            float2 inputs:scale = (1, 1)
            float2 inputs:translation = (0, 0)
            float2 outputs:result
        }
        def Shader "Rough"
        {
            uniform token info:id = "UsdUVTexture"
            asset inputs:file = @rough.png@
            token inputs:wrapS = "repeat"
            float2 inputs:st.connect = </Look/Uv.outputs:result>
            float outputs:r
        }
        def Shader "Uv"
        {
            uniform token info:id = "UsdPrimvarReader_float2"
            string inputs:varname = "st"
            float2 outputs:result
        }
    }
    """

// Builds the scene of `body` with [[TiledLook]]. The first channel of each tile is its number.
func tiledScene(body: string, tiles: [..] const u32, look: string = TiledLook, options: ImportOptions = {})->Scene fail
{
    var source: MemorySource
    source.addImage("rough.png", 1, 1, .Gray8, [77_u8])
    for tile in tiles
    {
        let name = Format.toString("maps/color.%.png", tile)
        source.addImage(name, 1, 1, .RGB8, [cast(u8, tile - 1000), 0_u8, 0_u8])
    }

    let text  = Format.toString("#usda 1.0\n(\nmetersPerUnit = 1\nupAxis = \"Y\"\n)\n%\n%", Latin1.trim(look), body)
    let layer = try Usd.readText(text.toString(), "test.usda")
    let assets: Usd.IAssetSource = ref source
    let stage = try Usd.compose(layer, assets)
    return try Usd.buildScene(stage.layer, assets, options)
}

// Returns the number of the tile that `material` reads, zero when its base color is a constant.
func tileNumber(scene: *const Scene, material: u32)->u32
{
    let reference = scene.materials[material].texture(.BaseColor)
    if not reference.isPresent()
    {
        return 0
    }

    let image = ref scene.images[scene.textures[reference.texture].image]
    return 1000 + cast(u32, image.pixelColor(0, 0).r)
}

func areaOf(primitive: *const Primitive)->f32
{
    var result: #returntype
    for triangle in primitive.triangleCount()
    {
        let a = primitive.positions[primitive.indices[triangle * 3]]
        let b = primitive.positions[primitive.indices[triangle * 3 + 1]]
        let c = primitive.positions[primitive.indices[triangle * 3 + 2]]
        result += (b - a).cross(c - a).z / 2
    }

    return result
}

// A mesh over several tiles is cut at their borders. Each part reads its image from zero to one,
// next to a plain texture that keeps its coordinates.
#test
{
    let scene = expect tiledScene("""
        def Mesh "Quad"
        {
            rel material:binding = </Look>
            int[] faceVertexCounts = [4, 4]
            int[] faceVertexIndices = [0, 1, 2, 3, 0, 1, 2, 3]
            point3f[] points = [(0, 0, 0), (3, 0, 0), (3, 2, 0), (0, 2, 0)]
            texCoord2f[] primvars:st = [(0.5, 0), (3.5, 0), (3.5, 2), (0.5, 2), (1, 1), (2, 1), (2, 2), (1, 2)] (
                interpolation = "faceVarying"
            )
        }
        """, [1001, 1002, 1003, 1011, 1012, 1013, 1014])
    let mesh  = ref scene.meshes[0]
    Swag.require(mesh.primitives.count == 8 and scene.materials.count == 8)

    // Tile 1004 has no file, so it shows the fallback of its texture node.
    Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "USD texture tile 1004")
    var area: f32
    var seen: u64
    for ref primitive in mesh.primitives
    {
        let tile     = tileNumber(ref scene, primitive.material)
        let material = ref scene.materials[primitive.material]
        area += areaOf(primitive)
        Swag.require(material.name == "Look" and material.texture(.MetallicRoughness).transform.isIdentity())
        if not tile
        {
            Swag.require(isNear(Vector3{material.baseColor.x, material.baseColor.y, material.baseColor.z}, {0.25, 0.5, 0.75}))
            Swag.require(Math.abs(areaOf(primitive) - 0.5) < 1e-4)
            continue
        }

        seen += tile
        let reference = material.texture(.BaseColor)
        let sampler   = scene.samplerOf(reference)
        Swag.require(sampler.wrapS == .ClampToEdge and sampler.wrapT == .ClampToEdge)
        for coordinate in primitive.texCoords()
        {
            let place = reference.transform.apply(coordinate)
            Swag.require(place.x >= -1e-4 and place.x <= 1.0001 and place.y >= -1e-4 and place.y <= 1.0001)
            let column = Math.floor(coordinate.x - place.x + 0.5)
            let row    = Math.floor(place.y - coordinate.y + 0.5)
            Swag.require(cast(f32, tile) == 1001 + column + row * 10)
        }

        // The first face puts U and V half a tile from X and Y; the second one is all in tile 1012.
        let expected: f32 = tile == 1012 ? 7 : (tile == 1001 or tile == 1011 or tile == 1014 ? 0.5 : 1)
        Swag.require(Math.abs(areaOf(primitive) - expected) < 1e-4)
    }

    Swag.require(Math.abs(area - 12) < 1e-4)
    Swag.require(seen == 1001 + 1002 + 1003 + 1011 + 1012 + 1013 + 1014)
}

// The cut vertices interpolate every attribute, and a transform moves the tiles.
#test
{
    var look = String.from(Latin1.trim(TiledLook))
    look.replace("scale = (1, 1)", "scale = (2, 1)")
    look.replace("translation = (0, 0)", "translation = (3, 4)")
    let scene      = expect tiledScene("""
        def SkelRoot "Root"
        {
            rel skel:skeleton = </Root/Bones>
            def Skeleton "Bones"
            {
                uniform token[] joints = ["A", "A/B"]
                uniform matrix4d[] bindTransforms = [((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,0,1)), ((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,0,1))]
                uniform matrix4d[] restTransforms = [((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,0,1)), ((1,0,0,0),(0,1,0,0),(0,0,1,0),(0,0,0,1))]
            }
            def Mesh "Strip" (prepend apiSchemas = ["SkelBindingAPI"])
            {
                rel material:binding = </Look>
                int[] faceVertexCounts = [4]
                int[] faceVertexIndices = [0, 1, 2, 3]
                point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)]
                normal3f[] normals = [(0, 0, 1), (0, 0, 1), (0, 0, 1), (0, 0, 1)]
                texCoord2f[] primvars:st = [(0, 0), (1, 0), (1, 1), (0, 1)] (
                    interpolation = "vertex"
                )
                int[] primvars:skel:jointIndices = [0, 1, 1, 0] (
                    elementSize = 1
                    interpolation = "vertex"
                )
                float[] primvars:skel:jointWeights = [1, 1, 1, 1] (
                    elementSize = 1
                    interpolation = "vertex"
                )
                uniform token[] skel:blendShapes = ["wide"]
                rel skel:blendShapeTargets = </Root/Strip/Wide>
                def BlendShape "Wide"
                {
                    uniform vector3f[] offsets = [(0, 0, 0), (4, 0, 0), (4, 0, 0), (0, 0, 0)]
                }
            }
        }
        """, [1044, 1045], look.toString())
    let primitives = ref scene.meshes[0].primitives
    Swag.require(primitives.count == 2 and scene.ignoredExtensions.isEmpty())
    for ref primitive in primitives
    {
        let column = cast(f32, tileNumber(ref scene, primitive.material) - 1044)
        Swag.require(Math.abs(areaOf(primitive) - 0.5) < 1e-5 and primitive.targets.count == 1)
        for position, vertex in primitive.positions
        {
            Swag.require(position.x >= column / 2 - 1e-5 and position.x <= column / 2 + 0.50001)
            Swag.require(Math.abs(primitive.texCoordSets[0][vertex].x - position.x) < 1e-5)
            Swag.require(primitive.normals[vertex] == Vector3{0, 0, 1})
            Swag.require(isNear(primitive.targets[0].positions[vertex], {position.x * 4, 0, 0}))
            var second: f32
            let weights = primitive.influences[0].weights[vertex]
            for weight, slot in [weights.x, weights.y, weights.z, weights.w] where primitive.influences[0].joints[vertex * 4 + slot] == 1
            {
                second += weight
            }

            Swag.require(Math.abs(second - position.x) < 1e-5)
        }
    }
}

// Coordinates outside the grid of tiles, not finite or of a huge span end in one part, and the
// limits of the import hold for the cut vertices.
#test
{
    const Body = """
        def Mesh "Wild"
        {
            rel material:binding = </Look>
            int[] faceVertexCounts = [3, 3, 3]
            int[] faceVertexIndices = [0, 1, 2, 0, 1, 2, 0, 1, 2]
            point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
            texCoord2f[] primvars:st = [(-1e30, -1e30), (1e30, 0), (0, 1e30), (nan, 0), (inf, 1), (0, 0), (-5, -5), (25, -5), (-5, 25)] (
                interpolation = "faceVarying"
            )
        }
        """
    let scene = expect tiledScene(Body, [1001, 1100])
    var area: f32
    for ref primitive in scene.meshes[0].primitives
    {
        area += areaOf(primitive)
    }

    Swag.require(Math.abs(area - 1.5) < 1e-2 and scene.meshes[0].primitives.count <= 101)
    discard catch tiledScene(Body, [1001], options: {maxVertices: 64}) as e
    {
        Swag.require(Utf8.contains(Errors.message(e), "limit of 64 vertices"))
        return
    }

    Swag.panic("the vertex limit does not hold", #curlocation)
}

// Each part has the material of its tile for every variant, even for a variant that finds its
// coordinates in another set, and for a plain material that a tiled one replaces.
#test
{
    var other = String.from(Latin1.trim(TiledLook))
    other.replace("\"Look\"", "\"Other\"")
    other.replace("</Look/", "</Other/")
    other.replace("maps/color", "maps/other")
    other.replace("varname = \"st\"", "varname = \"other\"")
    let text = Format.toString("""
        #usda 1.0
        (
            defaultPrim = "Model"
            metersPerUnit = 1
        )
        %
        %
        def Material "Plain" {}
        def Xform "Model" (
            variants = { string look = "first" }
            prepend variantSets = "look"
        )
        {
            def Mesh "Quad"
            {
                int[] faceVertexCounts = [4]
                int[] faceVertexIndices = [0, 1, 2, 3]
                point3f[] points = [(0, 0, 0), (2, 0, 0), (2, 1, 0), (0, 1, 0)]
                texCoord2f[] primvars:st = [(0, 0), (2, 0), (2, 1), (0, 1)] (
                    interpolation = "vertex"
                )
                texCoord2f[] primvars:other = [(0, 1), (2, 1), (2, 2), (0, 2)] (
                    interpolation = "vertex"
                )
            }
            variantSet "look" = {
                "first" { over "Quad" { rel material:binding = </Look> } }
                "second" { over "Quad" { rel material:binding = </Other> } }
                "third" { over "Quad" { rel material:binding = </Plain> } }
            }
        }
        """, Latin1.trim(TiledLook), other)
    var source: MemorySource
    source.addImage("rough.png", 1, 1, .Gray8, [77_u8])
    source.addImage("maps/color.1001.png", 1, 1, .RGB8, [1_u8, 0, 0])
    source.addImage("maps/color.1002.png", 1, 1, .RGB8, [2_u8, 0, 0])
    source.addImage("maps/other.1011.png", 1, 1, .RGB8, [11_u8, 0, 0])
    source.addImage("maps/other.1012.png", 1, 1, .RGB8, [12_u8, 0, 0])

    for selected in ["first", "third"]
    {
        var document = text
        document.replace("look = \"first\"", Format.toString("look = \"%\"", selected))
        let assets: Usd.IAssetSource = ref source
        let layer = expect Usd.readText(Latin1.trim(document.toString()), "test.usda")
        let whole = expect Usd.compose(layer, assets)
        let scene = expect Usd.buildScene(whole.layer, assets, {}, whole.variants.toSlice())
        Swag.require(scene.variants.count == 3 and scene.meshes[0].primitives.count == 2)
        for ref primitive in scene.meshes[0].primitives
        {
            let tile = primitive.bounds().max.x > 1.5 ? 2_u32 : 1_u32
            for index in scene.variants.count
            {
                let material = primitive.materialFor(cast(u32, index))
                let expected = scene.variants[index] == "first" ? 1000 + tile : (scene.variants[index] == "second" ? 1010 + tile : 0)
                Swag.require(tileNumber(ref scene, material) == expected)
            }
        }
    }
}

// The points of a cut mesh move as those of the whole one: between the ends of the cut edges, and
// a normal turns with them.
#test
{
    for scheme in ["none", "catmullClark"]
    {
        let scene = expect tiledScene(Format.toString("""
            def Mesh "Flap"
            {
                rel material:binding = </Look>
                uniform token subdivisionScheme = "%"
                int[] faceVertexCounts = [4]
                int[] faceVertexIndices = [0, 1, 2, 3]
                point3f[] points.timeSamples = {
                    0: [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)],
                    24: [(0, 0, 0), (1, 0, 1), (1, 1, 1), (0, 1, 0)],
                }
                texCoord2f[] primvars:st = [(0.25, 0), (1.5, 0), (1.5, 1), (0.25, 1)] (
                    interpolation = "vertex"
                )
            }
            """, scheme).toString(), [1001, 1002])
        let mesh  = ref scene.meshes[0]
        Swag.require(mesh.primitives.count == 2 and mesh.targetCount() == 1)
        var cuts: u32
        for ref primitive in mesh.primitives
        {
            let target = ref primitive.targets[0]
            Swag.require(target.positions.count == primitive.positions.count and target.normals.count == primitive.positions.count)
            for position, vertex in primitive.positions
            {
                if scheme == "none"
                {
                    Swag.require(isNear(target.positions[vertex], {0, 0, position.x}))
                }

                if Math.abs(primitive.texCoordSets[0][vertex].x - 1) < 1e-4
                {
                    cuts += 1
                }

                let normal = primitive.normals[vertex] + target.normals[vertex]
                Swag.require(isNear(normal.normalized(), Vector3{-1, 0, 1}.normalized()))
            }
        }

        Swag.require(cuts >= 4)
    }
}

// Every tile follows the animated inputs of its material. Coordinates that would leave their tile
// stay, and are named.
#test
{
    const Quad = """
        def Mesh "Quad"
        {
            rel material:binding = </Look>
            int[] faceVertexCounts = [4]
            int[] faceVertexIndices = [0, 1, 2, 3]
            point3f[] points = [(0, 0, 0), (2, 0, 0), (2, 1, 0), (0, 1, 0)]
            texCoord2f[] primvars:st = [(0, 0), (2, 0), (2, 1), (0, 1)] ( interpolation = "vertex" )
        }
        """
    var look = String.from(TiledLook)
    look.replace("float4 inputs:fallback = (0.25, 0.5, 0.75, 1)", "float4 inputs:scale.timeSamples = { 0: (1, 1, 1, 1), 24: (0, 1, 1, 1) }")
    let scene = expect tiledScene(Quad, [1001, 1002], look.toString())
    Swag.require(scene.materials.count == 2 and scene.ignoredExtensions.isEmpty() and scene.animations.count == 1)
    let clip = ref scene.animations[0]
    Swag.require(clip.channels.count == 2)
    for channel, index in clip.channels
    {
        Swag.require(channel.target == index and channel.path == .BaseColor)
        Swag.require(tileNumber(ref scene, channel.target) != 0)
    }

    look = String.from(TiledLook)
    look.replace("float2 inputs:translation = (0, 0)", "float2 inputs:translation.timeSamples = { 0: (0, 0), 24: (1, 0) }")
    let slid = expect tiledScene(Quad, [1001, 1002], look.toString())
    Swag.require(slid.animations.isEmpty() and slid.ignoredExtensions.count == 1)
    Swag.require(slid.ignoredExtensions[0] == "USD animated coordinates of texture tiles")
}
