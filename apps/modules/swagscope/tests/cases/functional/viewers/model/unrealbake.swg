#global private

using Core, Core.Math, Core.Errors, Viewers.Model.Unreal

#test
{
    let values = instanceRandomValues(123, 2)
    Swag.require(values.count == 2)
    Swag.require(values[0] == 6991092.0_f32 / 8388608 and values[1] == 2418833.0_f32 / 8388608)
    Swag.require(instanceRandomValues(0, 2).isEmpty())
}

// Builds the package of a material, one expression at a time.
private struct GraphWriter
{
    package: Package
    start:   u64
}

private impl GraphWriter
{
    func create()->GraphWriter
    {
        var result = GraphWriter{package: {version: 1012}}
        discard result.name("None")
        return #move result
    }

    mtd name(text: string)->u32
    {
        for known, index in .package.names where known == text
        {
            return cast(u32, index)
        }

        .package.names.add(String.from(text))
        return cast(u32, .package.names.count - 1)
    }

    // Returns the reference to an object of another package.
    mtd imported(path: string)->s32
    {
        .package.imports.add({nameIndex: .name(path)})
        return -cast(s32, .package.imports.count)
    }

    mtd begin()
    {
        .start = .package.data.count
        .package.data.add(0)
    }

    // Closes the object that `begin` opened, and returns its reference.
    mtd end(kind: string, outer = 0_s32)->u32
    {
        .package.data.addLittleEndian(0_u64)
        let class = .imported(kind)
        .package.exports.add({classIndex: class, nameIndex: .name(kind), outer: outer, offset: .start, size: .package.data.count - .start})
        return cast(u32, .package.exports.count)
    }

    mtd tag(bytes: *Array!{u8}, field, kind: string, data: [..] const u8, flags = 0_u8)
    {
        for word in [.name(field), 0, .name(kind), 0, 0, cast(u32, data.count)]
        {
            bytes.addLittleEndian(word)
        }

        bytes.add(flags)
        bytes.add(data)
    }

    mtd property(field, kind: string, data: [..] const u8, flags = 0_u8)
    {
        .tag(ref .package.data, field, kind, data, flags)
    }

    mtd scalar(field: string, value: f32)
    {
        var bytes: Array!{u8}
        bytes.addLittleEndian(cast #bit(u32, value))
        .property(field, "FloatProperty", bytes.toSlice())
    }

    mtd vector(field: string, x, y, z: f32)
    {
        var bytes: Array!{u8}
        for lane in [x, y, z, 1_f32]
        {
            bytes.addLittleEndian(cast #bit(u32, lane))
        }

        .property(field, "StructProperty", bytes.toSlice())
    }

    mtd named(field, value: string)
    {
        var bytes: Array!{u8}
        bytes.addLittleEndian(cast(u64, .name(value)))
        .property(field, "NameProperty", bytes.toSlice())
    }

    mtd object(field: string, reference: s32)
    {
        var bytes: Array!{u8}
        bytes.addLittleEndian(reference)
        .property(field, "ObjectProperty", bytes.toSlice())
    }

    // Stores an input the way an expression does, without tags.
    mtd link(field: string, expression: u32, output = 0_u32)
    {
        .property(field, "StructProperty", nativeLink(expression, output).toSlice())
    }

    // Stores the input of a front material, which has tags.
    mtd front(expression: u32)
    {
        var bytes, reference: Array!{u8}
        reference.addLittleEndian(expression)
        .tag(ref bytes, "Expression", "ObjectProperty", reference.toSlice())
        bytes.addLittleEndian(0_u64)
        .property("FrontMaterial", "StructProperty", bytes.toSlice())
    }

    mtd constant(value: f32)->u32
    {
        .begin()
        .scalar("R", value)
        return .end("MaterialExpressionConstant")
    }

    mtd color(x, y, z: f32)->u32
    {
        .begin()
        .vector("Constant", x, y, z)
        return .end("MaterialExpressionConstant3Vector")
    }

    mtd texture(path, sampler: string, coordinates = 0_u32)->u32
    {
        let reference = .imported(path)
        .begin()
        .object("Texture", reference)
        .named("SamplerType", sampler)
        if coordinates
        {
            .link("Coordinates", coordinates)
        }

        return .end("MaterialExpressionTextureSample")
    }

    mtd binary(kind: string, a, b: u32, outputA = 0_u32)->u32
    {
        .begin()
        .link("A", a, outputA)
        .link("B", b)
        return .end(kind)
    }

    mtd bake(settings: BakeSettings = {tangentNormal: true})->MaterialBake
    {
        var mounts:     ProjectMounts
        var parameters: MaterialParameters
        let last   = .package.exports[.package.exports.count - 1]
        var result = expect bakeMaterial(ref mounts, ref .package, last, ref parameters, settings)
        return #move result.bake
    }
}

private func nativeLink(expression, output: u32)->Array!{u8}
{
    var bytes: Array!{u8}
    for word in [expression, output, 0, 0, 0, 0, 0, 0, 0]
    {
        bytes.addLittleEndian(word)
    }

    return #move bytes
}

private func solidTexture(color: [4] u8, srgb = false)->SourceTexture
{
    var result = SourceTexture{image: Pixel.Image.create(2, 2, .RGBA8), srgb: srgb}
    for index in result.image.pixels.count
    {
        result.image.pixels[index] = color[index % 4]
    }

    return #move result
}

private func pinValue(bake: *const MaterialBake, input: SurfaceInput)->*const SurfaceValue
{
    Swag.require((bake.known & (1_u32 << cast(u32, input))) != 0)
    return ref bake.values[cast(u32, input)]
}

// A Substrate conversion node carries the pins of an older surface. A constant that multiplies a
// texture stays a factor, and any other graph becomes an image.
#test
{
    var graph    = GraphWriter.create()
    let albedo   = graph.texture("/Game/Albedo", "SAMPLERTYPE_Color")
    let masks    = graph.texture("/Game/Masks", "SAMPLERTYPE_Masks")
    let tint     = graph.color(0.5, 0.25, 1)
    let color    = graph.binary("MaterialExpressionMultiply", albedo, tint)
    let half     = graph.constant(0.5)
    let specular = graph.constant(0.25)
    let rough    = graph.binary("MaterialExpressionAdd", masks, half, 2)
    graph.begin()
    graph.link("BaseColor", color)
    graph.link("Specular", specular)
    graph.link("Roughness", rough)
    let surface = graph.end("MaterialExpressionStrataLegacyConversion")
    graph.begin()
    graph.front(surface)
    discard graph.end("Material")

    let bake = graph.bake()
    Swag.require(bake.problems.isEmpty() and not bake.unlit)
    let base = pinValue(ref bake, .BaseColor)
    Swag.require(base.texture == "/Game/Albedo" and base.texels.nodes.isEmpty())
    Swag.require(base.factor.x == 0.5 and base.factor.y == 0.25 and base.factor.z == 1)
    Swag.require(bake.specular.present and bake.specular.factor.x == 0.25)

    let baked = pinValue(ref bake, .Roughness)
    Swag.require(baked.texels.images.count == 1 and baked.texels.images[0].path == "/Game/Masks")
    var sources: Array!{SourceTexture}
    sources.add(solidTexture([255, 51, 0, 255]))
    let image = expect computeTexels(ref baked.texels, sources.toSlice(), .Data)
    Swag.require(image.width == 2 and image.pixels[0] == 179 and image.pixels[1] == 179)
}

// A tagged front surface reads world-dependent channels through the same
// attributes as the raster branch. Texel baking alone cannot express them.
#test
{
    var graph = GraphWriter.create()
    graph.begin()
    let position = graph.end("MaterialExpressionWorldPosition")
    graph.begin()
    graph.link("Input", position)
    let inverse = graph.end("MaterialExpressionOneMinus")
    graph.begin()
    graph.link("BaseColor", inverse)
    graph.link("Roughness", position)
    let attributes = graph.end("MaterialExpressionMakeMaterialAttributes")
    graph.begin()
    graph.link("Normal", attributes)
    let raster = graph.end("MaterialExpressionRayTracingQualitySwitch")
    graph.begin()
    graph.link("MaterialAttributes", raster)
    let split = graph.end("MaterialExpressionBreakMaterialAttributes")
    graph.begin()
    graph.link("BaseColor", split)
    graph.link("Roughness", split, 3)
    let surface = graph.end("MaterialExpressionStrataLegacyConversion")
    graph.begin()
    graph.front(surface)
    let material = graph.end("Material")
    var mounts: ProjectMounts
    let result = expect readSurface(ref mounts, ref graph.package, graph.package.exports[material - 1])
    let expected = (1_u32 << cast(u32, SurfaceInput.BaseColor)) | (1_u32 << cast(u32, SurfaceInput.Roughness))
    Swag.require(result.shader.outputs == expected)
    Swag.require(Utf8.contains(result.shader.source, "input.worldPosition.xzy"))
    var scene: Prism.Scene
    var library: MaterialLibrary
    discard library.material(ref scene, ref mounts, ref graph.package, cast(s32, material))
    Swag.require(scene.materialShaders.count == 1 and library.report.issues.isEmpty())
}

// An unavailable override keeps the authored roughness of its input bundle
// and still reports the missing spatial dependency.
#test
{
    var graph = GraphWriter.create()
    let roughness = graph.constant(0.375)
    graph.begin()
    graph.link("Roughness", roughness)
    let base = graph.end("MaterialExpressionMakeMaterialAttributes")
    graph.begin()
    let spatial = graph.end("MaterialExpressionDistanceFieldApproxAO")
    var links, types: Array!{u8}
    links.addLittleEndian(2_u32)
    links.add(nativeLink(base, 0).toSlice())
    links.add(nativeLink(spatial, 0).toSlice())
    types.addLittleEndian(1_u32)
    for word in [0xD1DD967C_u32, 0, 0, 0]
    {
        types.addLittleEndian(word)
    }
    graph.begin()
    graph.property("Inputs", "ArrayProperty", links.toSlice())
    graph.property("AttributeSetTypes", "ArrayProperty", types.toSlice())
    let layers = graph.end("MaterialExpressionSetMaterialAttributes")
    graph.begin()
    graph.link("MaterialAttributes", layers)
    discard graph.end("Material")
    let bake = graph.bake({attributes: true, tangentNormal: true})
    Swag.require(bake.problems.count == 1)
    let value = pinValue(ref bake, .Roughness)
    Swag.require(value.present and value.factor.x == 0.375)
}

// An input that depends on the scene names what stops it, and the others keep their value. A
// product with zero depends on nothing.
#test
{
    var graph  = GraphWriter.create()
    let albedo = graph.texture("/Game/Albedo", "SAMPLERTYPE_Color")
    graph.begin()
    let position = graph.end("MaterialExpressionWorldPosition")
    let zero     = graph.constant(0)
    let color    = graph.binary("MaterialExpressionMultiply", albedo, position)
    let offset   = graph.binary("MaterialExpressionMultiply", position, zero)
    let metallic = graph.constant(0.75)
    graph.begin()
    graph.link("BaseColor", color)
    graph.link("Metallic", metallic)
    let surface = graph.end("MaterialExpressionStrataLegacyConversion")
    graph.begin()
    graph.front(surface)
    graph.link("WorldPositionOffset", offset)
    discard graph.end("Material")

    let bake = graph.bake()
    Swag.require(bake.problems.count == 1 and bake.problems[0] == "Base color needs WorldPosition.")
    Swag.require((bake.known & (1_u32 << cast(u32, SurfaceInput.BaseColor))) == 0)
    Swag.require(pinValue(ref bake, .Metallic).factor.x == 0.75)
}

// Attributes travel in one link. A node replaces some of them, and another reads one.
#test
{
    var graph = GraphWriter.create()
    let red   = graph.color(1, 0, 0)
    let rough = graph.constant(0.125)
    graph.begin()
    graph.link("BaseColor", red)
    let made = graph.end("MaterialExpressionMakeMaterialAttributes")

    // The first input is the set of attributes, and the identifier of roughness names the second.
    var inputs, types: Array!{u8}
    inputs.addLittleEndian(2_u32)
    inputs.add(nativeLink(made, 0).toSlice())
    inputs.add(nativeLink(rough, 0).toSlice())
    for word in [1_u32, 0xD1DD967C, 0, 0, 0]
    {
        types.addLittleEndian(word)
    }

    graph.begin()
    graph.property("Inputs", "ArrayProperty", inputs.toSlice())
    graph.property("AttributeSetTypes", "ArrayProperty", types.toSlice())
    let changed = graph.end("MaterialExpressionSetMaterialAttributes")
    graph.begin()
    graph.link("MaterialAttributes", changed)
    let read = graph.end("MaterialExpressionBreakMaterialAttributes")
    graph.begin()
    graph.link("BaseColor", read)
    graph.link("Metallic", read, 1)
    graph.link("Roughness", read, 3)
    discard graph.end("Material")

    let bake = graph.bake()
    Swag.require(bake.problems.isEmpty())
    let base = pinValue(ref bake, .BaseColor)
    Swag.require(base.factor == Vector4{1, 0, 0, 1})
    Swag.require(pinValue(ref bake, .Metallic).factor.x == 0)
    Swag.require(pinValue(ref bake, .Roughness).factor.x == 0.125)
}

// An unsupported color input must not turn a translucent surface opaque.
#test
{
    var graph = GraphWriter.create()
    let sourceAlpha = graph.constant(0.625)
    graph.begin()
    graph.link("Input", sourceAlpha)
    graph.scalar("InputLowDefault", 0.5)
    let alpha = graph.end("MaterialExpressionRemap")
    graph.begin()
    graph.link("InOpacity", alpha)
    let fade = graph.end("MaterialExpressionDepthFade")
    graph.begin()
    let color = graph.end("MaterialExpressionCameraVectorWS")
    graph.begin()
    graph.link("BaseColor", color)
    graph.link("Opacity", fade)
    graph.named("BlendMode", "BLEND_Translucent")
    let object = graph.end("Material")

    var mounts: ProjectMounts
    let source = expect readSurface(ref mounts, ref graph.package, graph.package.exports[object - 1])
    let opacity = ref source.values[cast(u32, SurfaceInput.Opacity)]
    Swag.require(source.approximate and source.alphaMode == .Blend)
    Swag.require(opacity.present and opacity.factor.x == 0.25)
}

// Evaluate a mask at the centers of the source texels, including through an interpolator.
#test
{
    var graph = GraphWriter.create()
    graph.begin()
    let uv = graph.end("MaterialExpressionTextureCoordinate")
    graph.begin()
    graph.link("Input", uv)
    let interpolated = graph.end("MaterialExpressionVertexInterpolator")
    let mask = graph.texture("/Game/Mask", "SAMPLERTYPE_Masks")
    let product = graph.binary("MaterialExpressionMultiply", mask, interpolated, 1)
    graph.begin()
    graph.link("Opacity", product)
    discard graph.end("Material")

    let bake = graph.bake({alphaMode: .Blend, tangentNormal: true})
    let value = pinValue(ref bake, .Opacity)
    var sources: Array!{SourceTexture}
    sources.add(solidTexture([255, 0, 0, 255]))
    let image = expect computeTexels(ref value.texels, sources.toSlice(), .Data)
    Swag.require(image.pixels[0] == 64 and image.pixels[4] == 191)
}

// The coverage of the material follows a sphere mask over the coordinates, like its shader: a
// pane is clear at the center of the mask and keeps its dirt beyond the radius.
#test
{
    var graph = GraphWriter.create()
    graph.begin()
    let uv = graph.end("MaterialExpressionTextureCoordinate")
    let center = graph.binary("MaterialExpressionAppendVector", graph.constant(0.25), graph.constant(0.25))
    let radius = graph.constant(0.5)
    let hard   = graph.constant(0.5)
    graph.begin()
    graph.link("A", uv)
    graph.link("B", center)
    graph.link("Radius", radius)
    graph.link("Hardness", hard)
    let sphere = graph.end("MaterialExpressionSphereMask")
    graph.begin()
    graph.link("Input", sphere)
    let edge = graph.end("MaterialExpressionOneMinus")

    // The dirt moves with the placed object, which only the shader can follow.
    graph.begin()
    let origin = graph.end("MaterialExpressionObjectPositionWS")
    graph.begin()
    graph.link("Input", origin)
    graph.property("R", "BoolProperty", [], 0x10)
    graph.property("G", "BoolProperty", [], 0x10)
    let moved = graph.end("MaterialExpressionComponentMask")
    let place = graph.binary("MaterialExpressionAdd", uv, moved)
    let dirt  = graph.texture("/Game/Dirt", "SAMPLERTYPE_Masks", place)
    let opacity = graph.binary("MaterialExpressionMultiply", dirt, edge, 1)
    graph.begin()
    graph.link("Opacity", opacity)
    graph.named("BlendMode", "BLEND_Translucent")
    let object = graph.end("Material")

    var mounts: ProjectMounts
    let source = expect readSurface(ref mounts, ref graph.package, graph.package.exports[object - 1])
    Swag.require(not source.approximate and not source.shader.source.isEmpty())
    let value = ref source.values[cast(u32, SurfaceInput.Opacity)]
    Swag.require(value.present and not value.approximate)
    var sources: Array!{SourceTexture}
    sources.add(solidTexture([255, 0, 0, 255]))
    let image = expect computeTexels(ref value.texels, sources.toSlice(), .Data)

    // The texel centers lie at a quarter and three quarters of each coordinate.
    var clear, solid: u32
    for texel in 4
    {
        clear += image.pixels[texel * 4] == 0 ? 1 : 0
        solid += image.pixels[texel * 4] == 255 ? 1 : 0
    }

    Swag.require(clear == 1 and solid == 3)
}

// The gain of a color that only the shader can evaluate is not the color of the material, which
// shows its own texture meanwhile, and stays within one without any.
#test
{
    for textured in [false, true]
    {
        var graph = GraphWriter.create()
        graph.begin()
        let facing = graph.end("MaterialExpressionVertexNormalWS")
        if textured
        {
            let paint = graph.imported("/Game/Paint")
            graph.begin()
            graph.named("ParameterName", "BaseColorTexture")
            graph.object("Texture", paint)
            discard graph.end("MaterialExpressionTextureSampleParameter2D")
        }

        let bright = graph.binary("MaterialExpressionMultiply", facing, graph.constant(10))
        graph.begin()
        graph.link("A", bright)
        graph.link("B", facing)
        graph.link("Alpha", facing)
        let blend = graph.end("MaterialExpressionLinearInterpolate")
        graph.begin()
        graph.link("BaseColor", blend)
        let object = graph.end("Material")

        var mounts: ProjectMounts
        let source = expect readSurface(ref mounts, ref graph.package, graph.package.exports[object - 1])
        let color  = ref source.values[cast(u32, SurfaceInput.BaseColor)]
        Swag.require(not source.shader.source.isEmpty() and color.present)
        Swag.require(color.factor == Vector4{1, 1, 1, 1})
        Swag.require(color.texture == (textured ? "/Game/Paint" : ""))
    }
}

// Scaled and moved coordinates become the layout of the texture, without its whole turns.
#test
{
    var graph = GraphWriter.create()
    graph.begin()
    let place  = graph.end("MaterialExpressionTextureCoordinate")
    let scaled = graph.binary("MaterialExpressionMultiply", place, graph.constant(4))
    let moved  = graph.binary("MaterialExpressionAdd", scaled, graph.constant(2.25))
    let albedo = graph.texture("/Game/Albedo", "SAMPLERTYPE_Color", moved)
    graph.begin()
    graph.link("BaseColor", albedo)
    discard graph.end("Material")

    let bake = graph.bake()
    Swag.require(bake.problems.isEmpty())
    let layout = pinValue(ref bake, .BaseColor).transform
    Swag.require(layout.scale == Vector2{4, 4} and layout.offset == Vector2{0.25, 0.25})
}

// An instance chooses the channel that a static mask keeps.
#test
{
    var graph = GraphWriter.create()
    let color = graph.color(0.125, 0.25, 0.5)
    graph.begin()
    graph.link("Input", color)
    graph.named("ParameterName", "Channel")
    graph.property("DefaultR", "BoolProperty", [], 0x10)
    let mask = graph.end("MaterialExpressionStaticComponentMaskParameter")
    graph.begin()
    graph.link("Roughness", mask)
    let surface = graph.end("MaterialExpressionStrataLegacyConversion")
    graph.begin()
    graph.front(surface)
    let material = graph.end("Material")

    var info, chosen, masks: Array!{u8}
    var name: Array!{u8}
    name.addLittleEndian(cast(u64, graph.name("Channel")))
    graph.tag(ref info, "Name", "NameProperty", name.toSlice())
    info.addLittleEndian(0_u64)
    chosen.addLittleEndian(1_u32)
    graph.tag(ref chosen, "B", "BoolProperty", [], 0x10)
    graph.tag(ref chosen, "bOverride", "BoolProperty", [], 0x10)
    graph.tag(ref chosen, "ParameterInfo", "StructProperty", info.toSlice())
    chosen.addLittleEndian(0_u64)
    graph.tag(ref masks, "StaticComponentMaskParameters", "ArrayProperty", chosen.toSlice())
    masks.addLittleEndian(0_u64)
    graph.begin()
    graph.object("Parent", cast(s32, material))
    graph.property("StaticParameters", "StructProperty", masks.toSlice())
    let instance = graph.end("MaterialInstanceConstant")

    var mounts: ProjectMounts
    let source = expect readSurface(ref mounts, ref graph.package, graph.package.exports[instance - 1])
    Swag.require(not source.approximate)
    Swag.require(source.values[cast(u32, SurfaceInput.Roughness)].factor.x == 0.5)
}

// A specular level of one reflects twice what a white tint does in Prism. The report names the
// shading model that Prism does not have.
#test
{
    var graph    = GraphWriter.create()
    let specular = graph.constant(0.25)
    let back = graph.color(0.25, 0.5, 0.125)
    for model in ["MSM_DefaultLit", "MSM_TwoSidedFoliage", "MSM_Cloth"]
    {
        graph.begin()
        graph.link("Specular", specular)
        graph.link("SubSurfaceColor", back)
        graph.named("ShadingModelOverride", model)
        let surface = graph.end("MaterialExpressionStrataLegacyConversion")
        graph.begin()
        graph.front(surface)
        let object = graph.end("Material")

        var scene:   Prism.Scene
        var library: MaterialLibrary
        var mounts:  ProjectMounts
        let material = library.material(ref scene, ref mounts, ref graph.package, cast(s32, object))
        Swag.require(scene.materials[material].specular.color == Vector3{0.5, 0.5, 0.5})
        if model != "MSM_Cloth"
        {
            Swag.require(library.report.issues.isEmpty())
            let transmission = scene.materials[material].diffuseTransmission
            Swag.require((transmission.model == .TwoSidedFoliage) == (model == "MSM_TwoSidedFoliage"))
            if transmission.model == .TwoSidedFoliage
            {
                Swag.require(transmission.factor == 1 and transmission.color == Vector3{0.25, 0.5, 0.125})
            }
        }
        else
        {
            Swag.require(library.report.issues.count == 1)
            Swag.require(Utf8.contains(library.report.issues[0].detail, "Prism has no equivalent of the shading model MSM_Cloth."))
        }
    }
}

// A specular level read from a color is an image too, encoded like the slot that receives it.
#test
{
    var graph  = GraphWriter.create()
    let albedo = graph.texture("/Game/Albedo", "SAMPLERTYPE_Color")
    let shares = graph.color(0.5, 0.5, 0.5)
    let level  = graph.binary("MaterialExpressionDotProduct", albedo, shares)
    graph.begin()
    graph.link("Specular", level)
    let surface = graph.end("MaterialExpressionStrataLegacyConversion")
    graph.begin()
    graph.front(surface)
    discard graph.end("Material")

    let bake = graph.bake()
    Swag.require(bake.problems.isEmpty() and bake.specular.texture == "/Game/Albedo")
    var sources: Array!{SourceTexture}
    sources.add(solidTexture([51, 51, 0, 255]))
    let image    = expect computeTexels(ref bake.specular.texels, sources.toSlice(), .Color)
    let expected = Pixel.linearToSrgbByte(0.2)
    Swag.require(image.pixels[0] == expected and image.pixels[1] == expected and image.pixels[2] == expected)
}

// Textures read in different ways compose over the coordinates they share. Rows run bottom
// first, while V runs from the top.
#test
{
    var program: TexelProgram
    program.images.add({})
    program.images.add({scale: {1, -1}, offset: {0, 1}})
    program.nodes.add({operator: .Sample, width: 4, a: 0})
    program.nodes.add({operator: .Sample, width: 4, a: 1})
    program.nodes.add({operator: .Coordinate, value: {0, 1, 0, 0}})
    Swag.require(program.hasOneSet() and not program.hasOneLayout())

    var sources: Array!{SourceTexture}
    for _ in 2
    {
        var texture = solidTexture([0, 0, 0, 255])
        for index in 8_u64 until 16
        {
            texture.image.pixels[index] = 255     // The top row.
        }

        sources.add(#move texture)
    }

    program.result = 0
    let straight = expect computeTexels(ref program, sources.toSlice(), .Data)
    Swag.require(straight.pixels[0] == 0 and straight.pixels[8] == 255)
    program.result = 1
    let mirrored = expect computeTexels(ref program, sources.toSlice(), .Data)
    Swag.require(mirrored.pixels[0] == 255 and mirrored.pixels[8] == 0)
    program.result = 2
    let height = expect computeTexels(ref program, sources.toSlice(), .Data)
    Swag.require(height.pixels[0] == 191 and height.pixels[8] == 64)

    // A repeated texture gets a larger image, within the size of a preview.
    program.images[1].scale = {3, 3}
    Swag.require((expect computeTexels(ref program, sources.toSlice(), .Data)).width == 6)
    Swag.require((expect computeTexels(ref program, sources.toSlice(), .Data, 4)).width == 4)
}

// A decal keeps the opacity of a surface that faces it, and tells from which angle it fades.
#test
{
    var graph = GraphWriter.create()
    graph.begin()
    let normal = graph.end("MaterialExpressionVertexNormalWS")
    graph.begin()
    let direction = graph.end("MaterialExpressionObjectOrientation")
    let reversed  = graph.binary("MaterialExpressionMultiply", direction, graph.constant(-1))
    let turned    = graph.binary("MaterialExpressionDivide", reversed, graph.constant(0.5))
    let facing    = graph.binary("MaterialExpressionDotProduct", normal, turned)
    let mask      = graph.texture("/Game/Mask", "SAMPLERTYPE_Masks")
    let opacity   = graph.binary("MaterialExpressionMultiply", mask, facing, 1)
    graph.begin()
    graph.link("Opacity", opacity)
    graph.named("MaterialDomain", "MD_DeferredDecal")
    discard graph.end("Material")

    let bake = graph.bake({alphaMode: .Blend, tangentNormal: true})
    Swag.require(bake.problems.isEmpty() and pinValue(ref bake, .Opacity).texture == "/Game/Mask")
    Swag.require(bake.facing == 0.5)
}

// A parameter bound to the custom primitive data reads the numbers of the placed component, and
// keeps its default on a component that stores none. A missing number is zero.
#test
{
    var graph = GraphWriter.create()
    graph.begin()
    graph.named("ParameterName", "Stretch")
    graph.scalar("DefaultValue", 0.25)
    graph.property("bUseCustomPrimitiveData", "BoolProperty", [], 0x10)
    graph.property("PrimitiveDataIndex", "ByteProperty", [1])
    let number = graph.end("MaterialExpressionScalarParameter")
    graph.begin()
    graph.link("Roughness", number)
    let material = graph.end("Material")

    var mounts: ProjectMounts
    let object  = graph.package.exports[material - 1]
    let bare    = expect readSurface(ref mounts, ref graph.package, object)
    let placed  = expect readSurface(ref mounts, ref graph.package, object, {[0.75, 0.5]})
    let shorter = expect readSurface(ref mounts, ref graph.package, object, {[0.75]})
    let slot    = cast(u32, SurfaceInput.Roughness)
    Swag.require(bare.readsComponent and bare.values[slot].factor.x == 0.25)
    Swag.require(placed.values[slot].factor.x == 0.5 and shorter.values[slot].factor.x == 0)
}

// An unlit surface shows its emission alone, which Prism reads from the base color.
#test
{
    var graph = GraphWriter.create()
    let light = graph.binary("MaterialExpressionMultiply", graph.color(0.25, 0.5, 1), graph.constant(500))
    let paint = graph.color(0.1, 0.2, 0.3)
    graph.begin()
    graph.named("ShadingModel", "MSM_Unlit")
    graph.link("BaseColor", paint)
    graph.link("EmissiveColor", light)
    let reference = graph.end("Material")

    var scene:   Prism.Scene
    var mounts:  ProjectMounts
    var library: MaterialLibrary
    let index = library.material(ref scene, ref mounts, ref graph.package, cast(s32, reference))
    Swag.require(index < scene.materials.count)
    let surface = ref scene.materials[index]
    Swag.require(surface.unlit and surface.materialShader == Prism.NoMaterialShader)
    Swag.require(surface.baseColor.x == 125 and surface.baseColor.y == 250 and surface.baseColor.z == 500)
    Swag.require(surface.emissive == Vector3{})
}

// The rays and the shadows read the color of the material, not the shader of its graph. A white wall would reflect all
// the light that it receives: bake the color, or keep one of the textures that a color of the place mixes.
#test
{
    for kind in ["MaterialExpressionVertexColor", "MaterialExpressionWorldPosition"]
    {
        var graph = GraphWriter.create()
        let albedo = graph.texture("/Game/T_Wall_BC", "SAMPLERTYPE_Color")
        graph.begin()
        let place = graph.end(kind)
        let mixed = graph.binary("MaterialExpressionMultiply", albedo, place)
        graph.begin()
        graph.link("Input", mixed)
        let color = graph.end("MaterialExpressionFrac")
        graph.begin()
        graph.link("BaseColor", color)
        let object = graph.end("Material")

        var mounts: ProjectMounts
        let source = expect readSurface(ref mounts, ref graph.package, graph.package.exports[object - 1])
        let base   = ref source.values[cast(u32, SurfaceInput.BaseColor)]
        Swag.require((source.shader.outputs & (1_u32 << cast(u32, SurfaceInput.BaseColor))) != 0)
        Swag.require(base.present, kind)
        let isBaked = base.texels.images.count == 1 and base.texels.images[0].path == "/Game/T_Wall_BC"
        Swag.require(isBaked or base.texture == "/Game/T_Wall_BC")
    }
}
