#global private

using Core, Core.Math

func near(a, b: f32, tolerance = 1e-4_f32)->bool => Math.abs(a - b) <= tolerance

// Bindings: the preview purpose, inheritance, strength, collections and subsets.
#test
{
    let stage   = parseStage("""
        #usda 1.0
        def Xform "W" (prepend apiSchemas = ["MaterialBindingAPI", "CollectionAPI:c"])
        {
            uniform token collection:c:expansionRule = "expandPrims"
            rel collection:c:includes = </W/A>
            rel collection:c:excludes = </W/A/Out>
            rel material:binding = </M/D>
            rel material:binding:collection:c = [</W.collection:c>, </M/C>]
            def Mesh "A"
            {
                def Mesh "Out" {}
            }
            def Mesh "B"
            {
                rel material:binding:full = </M/F>
                def GeomSubset "S"
                {
                    rel material:binding = </M/P>
                }
            }
            def Mesh "E"
            {
                rel material:binding:preview = </M/P>
                rel material:binding = </M/F>
            }
            def Mesh "G"
            {
                rel material:binding = </M/None>
            }
        }
        def Xform "Strong"
        {
            rel material:binding = </M/D> (
                bindMaterialAs = "strongerThanDescendants"
            )
            def Mesh "A"
            {
                rel material:binding = </M/F>
            }
        }
        def Mesh "Free" {}
        def Mesh "OnlyFull"
        {
            rel material:binding:full = </M/F>
        }
        def Scope "M"
        {
            def Material "D" {}
            def Material "C" {}
            def Material "F" {}
            def Material "P" {}
        }
        """)
    var source: MemorySource
    var builder = createBuilder(ref stage, ref source)
    let cases:  [9] { prim: string, material: string } = [
        {"/W/A",      "/M/C"},
        {"/W/A/Out",  "/M/D"},
        {"/W/B",      "/M/D"},
        {"/W/B/S",    "/M/P"},
        {"/W/E",      "/M/P"},
        {"/W/G",      ""},
        {"/Strong/A", "/M/D"},
        {"/Free",     ""},
        {"/OnlyFull", "/M/F"}]
    for case_ in cases
    {
        let found = Usd.MaterialBinding.create(ref builder, stage.findPrim(case_.prim)).find()
        Swag.require(found == (case_.material.count ? stage.findPrim(case_.material) : Usd.NoPrim))
    }

    // Collections that include each other end.
    let cyclic = parseStage("""
        #usda 1.0
        def Mesh "A"
        {
            rel collection:x:includes = </A.collection:y>
            rel collection:y:includes = </A.collection:x>
            rel material:binding:collection:x = [</A.collection:x>, </M>]
        }
        def Material "M" {}
        """)
    var other  = createBuilder(ref cyclic, ref source)
    Swag.require(Usd.MaterialBinding.create(ref other, 1).find() == Usd.NoPrim)
}

// Constants through interfaces, the sidedness of the gprim, and the reuse of materials.
#test
{
    let stage   = parseStage("""
        #usda 1.0
        def Mesh "A"
        {
            uniform bool doubleSided = 1
            rel material:binding = </Paint>
        }
        def Mesh "B"
        {
            rel material:binding = </Paint>
        }
        def Mesh "C"
        {
            rel material:binding = </Spec>
        }
        def Mesh "D"
        {
            rel material:binding = </Odd>
        }
        def Mesh "E" {}
        def Material "Paint"
        {
            color3f inputs:tint = (0.25, 0.5, 0.75)
            token outputs:surface.connect = </Paint/Graph.outputs:surface>
            def NodeGraph "Graph"
            {
                color3f inputs:color.connect = </Paint.inputs:tint>
                token outputs:surface.connect = </Paint/Graph/Surface.outputs:surface>
                def Shader "Surface"
                {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor.connect = </Paint/Graph.inputs:color>
                    color3f inputs:emissiveColor = (2, 4, 0)
                    float inputs:metallic = 0.75
                    float inputs:clearcoat = 1
                    float inputs:clearcoatRoughness = 0.25
                    float inputs:opacity = 0.5
                    float inputs:ior = 1.25
                    token outputs:surface
                }
            }
        }
        def Material "Spec"
        {
            token outputs:surface.connect = </Spec/S.outputs:surface>
            def Shader "S"
            {
                uniform token info:id = "UsdPreviewSurface"
                int inputs:useSpecularWorkflow = 1
                color3f inputs:specularColor = (0.5, 0.25, 0)
                float inputs:opacity = 0.5
                float inputs:opacityThreshold = 0.25
                token outputs:surface
            }
        }
        def Material "Odd"
        {
            token outputs:ri:surface.connect = </Odd/S.outputs:surface>
            def Shader "S"
            {
                uniform token info:id = "PxrSurface"
                token outputs:surface
            }
        }
        """)
    var source: MemorySource
    var builder = createBuilder(ref stage, ref source)
    var reader  = Usd.MaterialReader.create(ref builder)
    let first   = expect reader.materialFor(stage.findPrim("/A"))
    let second  = expect reader.materialFor(stage.findPrim("/B"))
    let again   = expect reader.materialFor(stage.findPrim("/B"))
    let spec    = expect reader.materialFor(stage.findPrim("/C"))
    let odd     = expect reader.materialFor(stage.findPrim("/D"))
    let none    = expect reader.materialFor(stage.findPrim("/E"))
    Swag.require(first.material == 0 and
                 second.material == 1 and
                 again.material == 1 and
                 builder.scene.materials.count == 4)
    Swag.require(none.material == NoMaterial and not first.readsDisplayColor and odd.readsDisplayColor)
    Swag.require(builder.scene.ignoredExtensions.count == 1 and builder.scene.ignoredExtensions[0] == "PxrSurface")

    let paint = ref builder.scene.materials[0]
    Swag.require(paint.doubleSided and not builder.scene.materials[1].doubleSided and paint.name == "Paint")
    Swag.require(paint.baseColor == Vector4{0.25, 0.5, 0.75, 0.5} and paint.alphaMode == .Blend)
    Swag.require(paint.emissive == Vector3{0.5, 1, 0} and paint.emissiveStrength == 4)
    Swag.require(paint.metallic == 0.75 and paint.roughness == 0.5 and paint.ior == 1.25)
    Swag.require(paint.clearcoat.factor == 1 and paint.clearcoat.roughness == 0.25 and not paint.textureMask())

    let shiny = ref builder.scene.materials[spec.material]
    Swag.require(shiny.metallic == 0 and near(shiny.specular.color.x, 12.5) and near(shiny.specular.color.y, 6.25))
    Swag.require(shiny.alphaMode == .Mask and shiny.alphaCutoff == 0.25 and near(shiny.baseColor.x, 0.18))
}

const Textured = """
    #usda 1.0
    def Mesh "A"
    {
        rel material:binding = </M>
    }
    def Material "M"
    {
        token inputs:uv = "map1"
        token outputs:surface.connect = </M/S.outputs:surface>
        def Shader "S"
        {
            uniform token info:id = "UsdPreviewSurface"
            color3f inputs:diffuseColor.connect = </M/Color.outputs:rgb>
            float inputs:opacity.connect = </M/Color.outputs:a>
            float inputs:roughness.connect = </M/Packed.outputs:g>
            float inputs:metallic.connect = </M/Packed.outputs:b>
            float inputs:occlusion.connect = </M/Packed.outputs:r>
            normal3f inputs:normal.connect = </M/Normal.outputs:rgb>
            token outputs:surface
        }
        def Shader "Color"
        {
            uniform token info:id = "UsdUVTexture"
            asset inputs:file = @color.png@
            float2 inputs:st.connect = </M/Place.outputs:result>
            float4 inputs:scale = (0.5, 1, 1, 1)
            token inputs:wrapS = "clamp"
            token inputs:wrapT = "mirror"
            float3 outputs:rgb
            float outputs:a
        }
        def Shader "Packed"
        {
            uniform token info:id = "UsdUVTexture"
            asset inputs:file = @packed.png@
            float2 inputs:st.connect = </M/Uv.outputs:result>
            token inputs:sourceColorSpace = "raw"
            float outputs:r
            float outputs:g
            float outputs:b
        }
        def Shader "Normal"
        {
            uniform token info:id = "UsdUVTexture"
            asset inputs:file = @normal.png@
            float2 inputs:st.connect = </M/Uv.outputs:result>
            float4 inputs:scale = (1, 1, 2, 1)
            float4 inputs:bias = (-0.5, -0.5, -1, 0)
            token inputs:sourceColorSpace = "raw"
            float3 outputs:rgb
        }
        def Shader "Place"
        {
            uniform token info:id = "UsdTransform2d"
            float2 inputs:in.connect = </M/Uv.outputs:result>
            float inputs:rotation = 30
            float2 inputs:scale = (2, 3)
            float2 inputs:translation = (0.25, 0.5)
            float2 outputs:result
        }
        def Shader "Uv"
        {
            uniform token info:id = "UsdPrimvarReader_float2"
            string inputs:varname.connect = </M.inputs:uv>
            float2 outputs:result
        }
    }
    """

func addTextures(source: *MemorySource)
{
    source.addImage("color.png", 1, 1, .RGBA8, [188_u8, 100_u8, 50_u8, 128_u8])
    source.addImage("packed.png", 1, 1, .RGB8, [10_u8, 20_u8, 30_u8])
    source.addImage("normal.png", 1, 1, .RGB8, [128_u8, 128_u8, 255_u8])
}

// Textures whose channels fit their slots are used as they are, with factors and transforms.
#test
{
    let stage = parseStage(Textured)
    var source: MemorySource
    addTextures(ref source)
    var builder = createBuilder(ref stage, ref source)
    var reader  = Usd.MaterialReader.create(ref builder)
    let bound   = expect reader.materialFor(1)
    let scene   = ref builder.scene
    let result  = ref scene.materials[bound.material]
    Swag.require(scene.images.count == 3 and scene.textures.count == 3 and scene.samplers.count == 1)
    Swag.require(bound.texCoordNames.count == 1 and bound.texCoordNames[0] == "map1")
    Swag.require(result.baseColor == Vector4{0.5, 1, 1, 1} and result.alphaMode == .Blend)
    Swag.require(result.metallic == 1 and result.roughness == 1 and result.normalScale == 0.5)
    Swag.require(result.texture(.Occlusion).texture == result.texture(.MetallicRoughness).texture)
    Swag.require(not result.texture(.Opacity).isPresent())

    let base    = result.texture(.BaseColor)
    let sampler = scene.samplerOf(base)
    Swag.require(sampler.wrapS == .ClampToEdge and sampler.wrapT == .MirroredRepeat)

    // USD turns (0.5, 0.25) into (0.7410, 1.6495); both sides are read with V down.
    let place = base.transform.apply({0.5, 0.75})
    Swag.require(near(place.x, 0.25 + 0.8660254 - 0.375) and near(1 - place.y, 0.5 + 0.5 + 0.75 * 0.8660254))
}

// Inputs whose files are missing or damaged keep their fallback, and the others their texture.
#test
{
    var text = String.from(Textured)
    text.replace("asset inputs:file = @color.png@", "asset inputs:file = @none.png@\nfloat4 inputs:fallback = (0.1, 0.2, 0.3, 1)")
    let stage = parseStage(text)
    var source: MemorySource
    source.addImage("packed.png", 1, 1, .RGB8, [10_u8, 20_u8, 30_u8])
    source.names.add("normal.png")
    source.files.add({})
    var builder = createBuilder(ref stage, ref source)
    var reader  = Usd.MaterialReader.create(ref builder)
    discard expect reader.materialFor(1)
    let result = ref builder.scene.materials[0]
    Swag.require(builder.scene.images.count == 1 and result.texture(.MetallicRoughness).isPresent())
    Swag.require(result.baseColor == Vector4{0.1, 0.2, 0.3, 1} and result.alphaMode == .Opaque)
    Swag.require(not result.texture(.Normal).isPresent() and result.normalScale == 1)

    // A pixel limit below the images leaves the constants.
    addTextures(ref source)
    var bounded       = createBuilder(ref stage, ref source, {maxInputBytes: 1})
    var boundedReader = Usd.MaterialReader.create(ref bounded)
    discard expect boundedReader.materialFor(1)
    Swag.require(bounded.scene.images.isEmpty() and bounded.scene.materials[0].roughness == 0.5)
}

// Channels that no slot reads as they are: separate files are packed, sizes adapted, scale and
// bias applied, raw colors encoded, and an unrelated alpha removed.
#test
{
    let stage = parseStage("""
        #usda 1.0
        def Mesh "A"
        {
            rel material:binding = </M>
        }
        def Material "M"
        {
            token outputs:surface.connect = </M/S.outputs:surface>
            def Shader "S"
            {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor.connect = </M/Color.outputs:rgb>
                float inputs:opacity.connect = </M/Rough.outputs:b>
                float inputs:roughness.connect = </M/Rough.outputs:r>
                float inputs:metallic.connect = </M/Metal.outputs:a>
                normal3f inputs:normal.connect = </M/Normal.outputs:rgb>
            }
            def Shader "Color"
            {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @color.png@
                token inputs:sourceColorSpace = "raw"
            }
            def Shader "Rough"
            {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @rough.png@
                float4 inputs:scale = (0.5, 1, 1, 1)
                float4 inputs:bias = (0.25, 0, 0, 0)
            }
            def Shader "Metal"
            {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @color.png@
            }
            def Shader "Normal"
            {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @rough.png@
                float4 inputs:scale = (2, -2, 2, 1)
                float4 inputs:bias = (-1, 1, -1, 0)
                token inputs:sourceColorSpace = "raw"
            }
        }
        """)
    var source: MemorySource
    source.addImage("color.png", 1, 1, .RGBA8, [55_u8, 0_u8, 255_u8, 64_u8])
    source.addImage("rough.png", 2, 1, .RGB8, [0_u8, 10_u8, 100_u8, 255_u8, 20_u8, 200_u8])
    var builder = createBuilder(ref stage, ref source)
    var reader  = Usd.MaterialReader.create(ref builder)
    discard expect reader.materialFor(1)
    let scene  = ref builder.scene
    let result = ref scene.materials[0]
    Swag.require(result.metallic == 1 and
                 result.roughness == 1 and
                 result.alphaMode == .Blend and
                 scene.images.count == 4)

    let packed = ref scene.images[scene.imageOf(result.texture(.MetallicRoughness))]
    Swag.require(packed.width == 2 and packed.pixelColor(0, 0).g == 64 and packed.pixelColor(1, 0).g == 191)
    Swag.require(packed.pixelColor(0, 0).b == 64 and packed.pixelColor(1, 0).b == 64)

    // 55 / 255 is linear here, which sRGB encodes as 128.
    let color = ref scene.images[scene.imageOf(result.texture(.BaseColor))]
    Swag.require(color.pixelColor(0, 0).r == 128 and
                 color.pixelColor(0, 0).b == 255 and
                 color.pixelColor(0, 0).a == 255)

    let mask = ref scene.images[scene.imageOf(result.texture(.Opacity))]
    Swag.require(mask.pixelColor(0, 0).r == 100 and mask.pixelColor(1, 0).r == 200)

    let normal = ref scene.images[scene.imageOf(result.texture(.Normal))]
    Swag.require(normal.pixelColor(0, 0).g == 245 and
                 normal.pixelColor(1, 0).r == 255 and
                 normal.pixelColor(1, 0).b == 200)
}

// MaterialX surfaces, image nodes and the arithmetic around them.
#test
{
    let stage = parseStage("""
        #usda 1.0
        def Mesh "A"
        {
            rel material:binding = </M>
        }
        def Material "M"
        {
            token outputs:mtlx:surface.connect = </M/S.outputs:out>
            def Shader "S"
            {
                uniform token info:id = "ND_standard_surface_surfaceshader"
                float inputs:base = 0.5
                color3f inputs:base_color.connect = </M/G.outputs:color>
                float inputs:specular_roughness.connect = </M/G.outputs:rough>
                float inputs:metalness = 1
                vector3f inputs:normal.connect = </M/G.outputs:normal>
                float inputs:coat = 0.5
                float inputs:emission = 3
                color3f inputs:emission_color = (1, 0.5, 0)
                color3f inputs:opacity = (1, 1, 1)
            }
            def NodeGraph "G"
            {
                color3f outputs:color.connect = </M/G/Tint.outputs:out>
                float outputs:rough.connect = </M/G/Rough.outputs:out>
                vector3f outputs:normal.connect = </M/G/Bump.outputs:out>
                def Shader "Tint"
                {
                    uniform token info:id = "ND_multiply_color3"
                    color3f inputs:in1.connect = </M/G/Color.outputs:out>
                    color3f inputs:in2 = (1, 0.5, 0.25)
                }
                def Shader "Color"
                {
                    uniform token info:id = "ND_tiledimage_color3"
                    asset inputs:file = @color.png@ (
                        colorSpace = "srgb_texture"
                    )
                    float2 inputs:uvtiling = (4, 2)
                    float2 inputs:texcoord.connect = </M/G/Uv.outputs:out>
                }
                def Shader "Uv"
                {
                    uniform token info:id = "ND_geompropvalue_vector2"
                    string inputs:geomprop = "UVMap"
                }
                def Shader "Rough"
                {
                    uniform token info:id = "ND_image_float"
                    asset inputs:file = @gray.png@
                }
                def Shader "Bump"
                {
                    uniform token info:id = "ND_normalmap"
                    vector3f inputs:in.connect = </M/G/Normal.outputs:out>
                    float inputs:scale = 0.5
                }
                def Shader "Normal"
                {
                    uniform token info:id = "ND_image_vector3"
                    asset inputs:file = @normal.png@
                }
            }
        }
        """)
    var source: MemorySource
    addTextures(ref source)
    source.addImage("gray.png", 1, 1, .Gray8, [77_u8])
    var builder = createBuilder(ref stage, ref source)
    var reader  = Usd.MaterialReader.create(ref builder)
    let bound   = expect reader.materialFor(1)
    let scene   = ref builder.scene
    let result  = ref scene.materials[0]
    Swag.require(scene.ignoredExtensions.isEmpty() and scene.images.count == 3)
    Swag.require(result.baseColor == Vector4{0.5, 0.25, 0.125, 1} and result.alphaMode == .Opaque)
    Swag.require(result.normalScale == 0.5 and result.clearcoat.factor == 0.5)
    Swag.require(result.emissive == Vector3{1, 0.5, 0} and result.emissiveStrength == 3)
    Swag.require(bound.texCoordNames.count == 2 and
                 bound.texCoordNames[0] == "UVMap" and
                 bound.texCoordNames[1] == "st")
    let tiled = result.texture(.BaseColor).transform
    Swag.require(tiled.scale == Vector2{4, 2} and tiled.apply({0, 1}) == Vector2{0, 1})
    let packed = scene.images[scene.imageOf(result.texture(.MetallicRoughness))].pixelColor(0, 0)
    Swag.require(packed.g == 77 and packed.b == 255)
}

// Networks that loop or share inputs exponentially end, whatever they are.
#test
{
    var text = String.from("""
        #usda 1.0
        def Mesh "A"
        {
            rel material:binding = </M>
        }
        def Material "M"
        {
            color3f inputs:loop.connect = </M.inputs:loop>
            token outputs:surface.connect = </M/S.outputs:surface>
            def Shader "S"
            {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:emissiveColor.connect = </M.inputs:loop>
                color3f inputs:diffuseColor.connect = </M/N0.outputs:out>
            }

        """)
    for index in 60
    {
        text += Format.toString("""
            def Shader "N%"
            {
                uniform token info:id = "ND_add_color3"
                color3f inputs:in1.connect = </M/N%.outputs:out>
                color3f inputs:in2.connect = </M/N%.outputs:out>
            }

            """, index, index + 1, index + 1)
    }

    text += "}\n"
    let stage   = parseStage(text)
    var source: MemorySource
    var builder = createBuilder(ref stage, ref source)
    var reader  = Usd.MaterialReader.create(ref builder)
    discard expect reader.materialFor(1)
    Swag.require(builder.scene.materials.count == 1)
}

// The display color a network reads is the one of the vertices, and the alpha of an opaque image
// does not make a surface transparent.
#test
{
    let stage = parseStage("""
        #usda 1.0
        def Mesh "A"
        {
            rel material:binding = </M>
        }
        def Material "M"
        {
            token outputs:surface.connect = </M/S.outputs:surface>
            def Shader "S"
            {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor.connect = </M/Color.outputs:result>
                color3f inputs:emissiveColor.connect = </M/Image.outputs:rgb>
                float inputs:opacity.connect = </M/Image.outputs:a>
            }
            def Shader "Color"
            {
                uniform token info:id = "UsdPrimvarReader_float3"
                string inputs:varname = "displayColor"
            }
            def Shader "Image"
            {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @opaque.png@
            }
        }
        """)
    var source: MemorySource
    source.addImage("opaque.png", 1, 1, .RGBA8, [1_u8, 2_u8, 3_u8, 255_u8])
    var builder = createBuilder(ref stage, ref source)
    var reader  = Usd.MaterialReader.create(ref builder)
    let bound   = expect reader.materialFor(1)
    let result  = ref builder.scene.materials[0]
    Swag.require(bound.readsDisplayColor and
                 result.baseColor == Vector4{1, 1, 1, 1} and
                 result.alphaMode == .Opaque)
    Swag.require(result.texture(.Emissive).isPresent() and not result.texture(.Opacity).isPresent())
    Swag.require(result.emissive == Vector3{1, 1, 1} and result.emissiveStrength == 1)
}

// Images that a slot reads as they are stay in their files when the renderer streams them.
#test
{
    let folder = makeTestPath("usd")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let image = Pixel.Image.create(1, 1, .RGB8, [10_u8, 20_u8, 30_u8])
    expect image.save(Path.combine(folder, "color.png"))
    expect image.save(Path.combine(folder, "packed.png"))

    var text = String.from(Textured)
    text.replace("</M/Packed.outputs:g>", "</M/Packed.outputs:r>")
    text.replace("float inputs:opacity.connect = </M/Color.outputs:a>", "")
    let stage = parseStage(text)
    var source: MemorySource
    source.addImage("packed.png", 1, 1, .RGB8, [10_u8, 20_u8, 30_u8])
    let document = Path.combine(folder, "scene.usda")
    var builder  = createBuilder(ref stage, ref source, {deferImageFiles: true, documentPath: document})
    var reader   = Usd.MaterialReader.create(ref builder)
    discard expect reader.materialFor(1)
    let scene  = ref builder.scene
    let result = ref scene.materials[0]
    let base   = scene.imageOf(result.texture(.BaseColor))
    let packed = scene.imageOf(result.texture(.MetallicRoughness))
    Swag.require(scene.images.count == 3 and scene.imageFiles.count == 3)
    Swag.require(Path.equals(scene.imageFiles[base].path, Path.combine(folder, "color.png")) and not scene.images[base].isValid())
    Swag.require(scene.imageFiles[packed].path.isEmpty() and scene.images[packed].pixelColor(0, 0).g == 10)
}

// No damage to a network makes its materials unusable.
#test
{
    func visit(text: string)
    {
        let stage = catch Usd.readText(text, "test.usda") { return; }
        var source: MemorySource
        addTextures(ref source)
        var builder = createBuilder(ref stage, ref source)
        var reader  = Usd.MaterialReader.create(ref builder)
        for index in stage.prims.count
        {
            let bound = expect reader.materialFor(cast(u32, index))
            Swag.require(bound.material == NoMaterial or bound.material < builder.scene.materials.count)
        }

        for ref material in builder.scene.materials
        {
            for reference in material.textures where reference.isPresent()
            {
                Swag.require(builder.scene.imageOf(reference) < builder.scene.images.count)
            }
        }
    }

    forEachDamaged(Latin1.trim(Textured), 400, ref visit)
}

// A composed stage: the material and its textures come from a referenced layer in a directory of
// its own, two instances share it, and a stronger layer changes one input.
#test
{
    const Asset = """
        #usda 1.0
        (
            defaultPrim = "Thing"
        )
        def Xform "Thing"
        {
            rel material:binding = </Thing/Look>
            def Mesh "Body"
            {
                uniform token subdivisionScheme = "none"
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
                point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
                texCoord2f[] primvars:st = [(0, 0), (1, 0), (0, 1)] (
                    interpolation = "vertex"
                )
            }
            def Material "Look"
            {
                token outputs:surface.connect = </Thing/Look/S.outputs:surface>
                def Shader "S"
                {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor.connect = </Thing/Look/Image.outputs:rgb>
                    float inputs:roughness = 0.25
                }
                def Shader "Image"
                {
                    uniform token info:id = "UsdUVTexture"
                    asset inputs:file = @./maps/color.png@
                }
            }
        }
        """
    let root = parseStage("""
        #usda 1.0
        def "A" (
            instanceable = true
            prepend references = @./assets/thing.usda@
        )
        {
        }
        def "B" (
            instanceable = true
            prepend references = @./assets/thing.usda@
        )
        {
        }
        def "C" (
            prepend references = @./assets/thing.usda@
        )
        {
            over "Look"
            {
                over "S"
                {
                    float inputs:roughness = 0.75
                }
            }
        }
        """)
    var source: MemorySource
    source.addText("assets/thing.usda", Asset)
    source.addImage("assets/maps/color.png", 1, 1, .RGB8, [1_u8, 2_u8, 3_u8])
    var composed = expect Usd.compose(root, ref source, {})
    Swag.require(composed.missing.isEmpty())

    let scene = expect Usd.buildScene(composed.layer, ref source, {})
    Swag.require(scene.images.count == 1 and scene.textures.count == 1 and scene.materials.count == 2)
    var placed = 0_u32
    for ref node in scene.nodes where node.mesh != NoMesh
    {
        let primitive = ref scene.meshes[node.mesh].primitives[0]
        let material  = ref scene.materials[primitive.material]
        Swag.require(material.texture(.BaseColor).isPresent() and primitive.texCoords().count == 3)
        Swag.require(material.roughness == (placed == 2 ? 0.75 : 0.25))
        placed += 1
    }

    Swag.require(placed == 3)
}

// The glTF nodes of MaterialX hold the numbers a glTF file would.
#test
{
    let stage = parseStage("""
        #usda 1.0
        def Mesh "A"
        {
            rel material:binding = </M>
        }
        def Material "M"
        {
            token outputs:mtlx:surface.connect = </M/S.outputs:out>
            def Shader "S"
            {
                uniform token info:id = "ND_gltf_pbr_surfaceshader"
                color3f inputs:base_color.connect = </M/Image.outputs:outcolor>
                float inputs:alpha.connect = </M/Image.outputs:outa>
                int inputs:alpha_mode = 1
                float inputs:alpha_cutoff = 0.25
                float inputs:metallic = 0
                float inputs:transmission = 0.5
                float inputs:thickness = 2
                float inputs:attenuation_distance = 3
                float inputs:sheen_roughness = 0.5
                color3f inputs:sheen_color = (0.5, 0.5, 1)
            }
            def Shader "Image"
            {
                uniform token info:id = "ND_gltf_colorimage"
                asset inputs:file = @color.png@
                color4f inputs:color = (0.5, 0.25, 1, 0.75)
                float2 inputs:offset = (0.125, 0.25)
                float2 inputs:scale = (2, 3)
                float inputs:rotate = 30
            }
        }
        """)
    var source: MemorySource
    addTextures(ref source)
    var builder = createBuilder(ref stage, ref source)
    var reader  = Usd.MaterialReader.create(ref builder)
    discard expect reader.materialFor(1)
    let result = ref builder.scene.materials[0]
    Swag.require(result.baseColor == Vector4{0.5, 0.25, 1, 0.75} and
                 result.alphaMode == .Mask and
                 result.alphaCutoff == 0.25)
    Swag.require(builder.scene.images.count == 1 and result.transmission == 0.5 and result.volume.thickness == 2)

    // The scene is in meters, and the stage in centimeters.
    Swag.require(Math.isEqualEpsilon(result.volume.attenuationDistance, 0.03, 1e-6) and
                 result.sheen.roughness == 0.5 and
                 result.sheen.color.z == 1)

    let given  = TextureTransform{offset: {0.125, 0.25}, rotation: Angle.fromDegrees(30), scale: {2, 3}}
    let placed = result.texture(.BaseColor).transform
    for point in [Vector2{0, 0}, Vector2{1, 0}, Vector2{0.25, 0.75}]
    {
        Swag.require((placed.apply(point) - given.apply(point)).length() < 1e-5)
    }
}
