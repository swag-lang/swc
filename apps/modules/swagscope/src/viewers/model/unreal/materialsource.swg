#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

enum SurfaceInput: u32
{
    BaseColor
    Normal
    Roughness
    Metallic
    Occlusion
    Emissive
    Opacity
    OpacityMask
    Packed
    Specular
    Subsurface
    Offset
    Unknown
}

const SurfaceInputCount = cast(u32, SurfaceInput.Packed) + 1
const ShaderInputCount = cast(u32, SurfaceInput.Unknown)

struct SurfaceValue
{
    texture:       String
    factor:        Vector4 = {1, 1, 1, 1}
    transform:     Prism.TextureTransform
    coordinate:    u32
    clamped:       bool     // The texture does not repeat outside one turn.
    channel:       u32
    singleChannel: bool
    heightNormal:  bool
    present:       bool
    approximate:   bool
    vertexColor:   bool
    operations:    Array!{SurfaceOperation}
    flatten:       f32
    blend:         Array!{SurfaceValue}
    blendWeight:   Vector4
    texels:        TexelProgram     // Computes the image, when it is not one texture.
}

enum SurfaceOperator
{
    Multiply
    Add
    Power
    Clamp
}

struct SurfaceOperation
{
    kind:   SurfaceOperator
    amount: Vector4
}

struct PhongInputs
{
    specular: Vector3
    shininess: f32
    present: bool
}

private const InterchangePhong = "/Interchange/Functions/MF_PhongToMetalRoughness"

struct MaterialShaderTexture
{
    indexName: String
    linearColor: bool
    value: SurfaceValue
    slot:  Prism.TextureSlot
    normal: bool
}

struct MaterialInputLinks
{
    offset: [..] const u8 = []
    front: [..] const u8 = []
    pin: [SurfaceInputCount] [..] const u8 = [[], [], [], [], [], [], [], [], []]
    approximate: u32
}

struct MaterialCollectionParameter
{
    key:        String
    value:      Vector4
    components: u32
}

struct MaterialCollectionBinding
{
    key:        String
    first:      u8
    components: u8
}

func materialCollectionKey(path, name: string)->String => String.toLower(Format.toString("%\n%", path, name), .Unicode)

struct MaterialShaderSource
{
    displacementExtent: f32
    source:       String
    blockedNode:  String
    blockedInput: string = ""
    textures:     Array!{MaterialShaderTexture}
    outputs:      u32
    parameters:   Vector4
    extraParameters: Vector4
    collections:  Array!{MaterialCollectionBinding}
    missingDistanceField: bool
    collectionDefaults: bool
}

struct SurfaceSource
{
    values:            [SurfaceInputCount] SurfaceValue
    foliage:           SurfaceValue
    specular:          SurfaceValue       // Unreal's specular level, whose default is a half.
    problems:          Array!{String}     // What keeps the inputs approximate, one sentence each.
    blockedProblem:    [ShaderInputCount] u32
    spatialProblems:   u64     // Bits of the problems that a complete translated shader answers.
    shader:            MaterialShaderSource
    phong:             PhongInputs
    liquid:            LiquidMedium     // Of a surface of water.
    isLiquid:          bool
    facing:            f32              // Of a decal, as [[Prism.Decal.facing]].
    alphaMode:         Prism.AlphaMode
    cutoff:            f32 = 0.33333
    doubleSided:       bool
    unlit:             bool
    approximate:       bool
    readsComponent:    bool     // Whether what each placed component gives changes the surface.
    unavailableParent: String
}

struct Parameter
{
    name:  String
    value: SurfaceValue
    normalSample: bool
}

// What the component that wears a material gives it.
struct ComponentInputs
{
    primitive: [..] const f32 = []     // Numbers that the custom primitive data nodes read.
    paint:     string = ""             // Reference of the texture painted on its mesh.
}

impl ComponentInputs
{
    mtd const isEmpty()->bool => not .primitive.count and not .paint.count
}

struct MaterialParameters
{
    samples:        Array!{Parameter}
    scalars:        Array!{Parameter}
    colors:         Array!{Parameter}
    switches:       Array!{Parameter}
    masks:          Array!{Parameter}
    blendColor:     bool
    skyDirectional: bool
    skyDirection:   Vector3
    component:      ComponentInputs
    readsComponent: maybe *bool     // Set when a node that the component feeds is read.
}

impl MaterialParameters
{
    // Takes the `width` numbers that a parameter bound to the custom primitive data reads from
    // `index`. Returns false when the component gives none and the parameter keeps its default.
    mtd const readPrimitive(index, width: u32, value: *Vector4)->bool
    {
        .markComponent()
        if not .component.primitive.count
        {
            return false
        }

        // A component that stores fewer numbers leaves zero in the others.
        var lanes: [4] f32
        for lane in width where cast(u64, index) + lane < .component.primitive.count
        {
            lanes[lane] = .component.primitive[cast(u64, index) + lane]
        }

        deref value = width == 1 ? Vector4{lanes[0], lanes[0], lanes[0], lanes[0]} : Vector4{lanes[0], lanes[1], lanes[2], lanes[3]}
        return true
    }

    // Returns the texture painted on the mesh of the component, or nothing when it is not painted.
    mtd const readPaint()->string
    {
        .markComponent()
        return .component.paint
    }

    mtd const channelMask(package: *const Package, object: ObjectExport)->[4] bool fail
    {
        let name = String.toLower(try materialGraphName(package, object, "ParameterName"), .Unicode)
        var result: [4] bool
        if let saved = findParameter(.masks.toSlice(), name)
        {
            let lanes = saved.value.factor
            return [lanes.x != 0, lanes.y != 0, lanes.z != 0, lanes.w != 0]
        }

        for field, lane in ["DefaultR", "DefaultG", "DefaultB", "DefaultA"]
        {
            result[lane] = try materialGraphBool(package, object, field)
        }

        return result
    }

    private mtd const markComponent()
    {
        if let flag = .readsComponent
        {
            deref flag = true
        }
    }
}

#[Swag.EnumFlags]
private enum SurfaceSetting: u8
{
    None     = 0
    Blend    = 1 << 0
    TwoSided = 1 << 1
    Cutoff   = 1 << 2
    Shading  = 1 << 3
}

private struct SurfaceSettings
{
    known:                 SurfaceSetting
    useMaterialAttributes: bool
    alphaMode:             Prism.AlphaMode
    blend:                 String
    cutoff:                f32  = 0.33333
    doubleSided:           bool
    unlit:                 bool
    model:                 String
    isSky:                 bool
    tangentNormal:         bool = true
}

func isSurfaceClass(name: string)->bool
{
    return name == "Material" or
           name == "MaterialInstanceConstant" or
           name == "MaterialInstance" or
           name == "MaterialInstanceDynamic"
}

struct SkyGradient
{
    horizon: Vector3
    zenith:  Vector3
    falloff: f32 = 4
    present: bool
}

func readSkyGradient(package: *const Package, object: ObjectExport)->SkyGradient fail
{
    var parameters: MaterialParameters
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property = Property{}
    while try package.readProperty(ref reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "VectorParameterValues": try readParameterArray(package, ref value, ref parameters.colors, .Color)
        case "ScalarParameterValues": try readParameterArray(package, ref value, ref parameters.scalars, .Scalar)
        default: break
        }
    }

    var result: SkyGradient
    if let horizon = findParameter(parameters.colors.toSlice(), "horizon color")
    {
        if let zenith = findParameter(parameters.colors.toSlice(), "zenith color")
        {
            let h = horizon.value.factor
            let z = zenith.value.factor
            result.horizon = {h.x, h.y, h.z}
            result.zenith  = {z.x, z.y, z.z}
            result.present = true
        }
    }

    if let falloff = findParameter(parameters.scalars.toSlice(), "horizon falloff")
    {
        result.falloff = Math.max(0, falloff.value.factor.x)
    }

    return result
}

// A sky dome can be replaced by its radiance panorama when its emissive graph
// evaluates with a sky direction alone. This preserves the scene's SkyLight input.
func readSkyPanorama(mounts: *ProjectMounts, package: *const Package, reference: s32)->Pixel.Image fail
{
    var source: Package
    var owner = package
    var index = cast(s64, reference) - 1
    if reference < 0
    {
        source = try loadMountedAsset(mounts, package.importPath(reference))
        owner = ref source
        for object, i in source.exports where isSurfaceClass(source.className(object))
        {
            index = cast(s64, i)
            break
        }
    }

    var image: Pixel.Image
    if index >= 0 and cast(u64, index) < owner.exports.count
    {
        var parameters: MaterialParameters
        var settings: SurfaceSettings
        discard try readSurfaceObject(mounts, owner, owner.exports[cast(u64, index)], ref parameters, ref settings,
                                      0, panorama: ref image)
    }

    return #move image
}

func bakeSkyPanorama(package: *const Package, input: [..] const u8, parameters: *MaterialParameters)->Pixel.Image fail
{
    const Width  = 128
    const Height = Width / 2
    var image = Pixel.Image.create(Width, Height, .RGBF32)
    let pixels = cast([*] Vector3, image.pixels.storage())
    parameters.skyDirectional = true
    defer parameters.skyDirectional = false
    for row in Height
    {
        try checkCancellation()
        // The panorama's bottom row is stored first. Convert the Prism Y-up
        // direction to the XYZ component order of Unreal's expression inputs.
        let latitude = ((cast(f32, row) + 0.5) / Height - 0.5) * ConstF32.Pi
        let up = Math.sin(latitude)
        let horizontal = Math.cos(latitude)
        for column in Width
        {
            let longitude = ((cast(f32, column) + 0.5) / Width - 0.5) * ConstF32.TwoPi
            parameters.skyDirection = {horizontal * Math.cos(longitude), horizontal * Math.sin(longitude), up}
            var steps: u32
            let value = try readSignal(package, input, parameters, 0, ref steps)
            if not value.present or value.approximate or not value.texture.isEmpty() or value.vertexColor or
               not value.operations.isEmpty() or not value.blend.isEmpty() or not value.factor.isFinite()
            {
                return {}
            }

            pixels[row * Width + column] = Vector3.max({value.factor.x, value.factor.y, value.factor.z}, Vector3.Zero)
        }
    }

    return #move image
}

func readSurface(mounts: *ProjectMounts, package: *const Package, object: ObjectExport, component: ComponentInputs = {})->SurfaceSource fail
{
    var readsComponent = false
    var parameters     = MaterialParameters{component: component, readsComponent: ref readsComponent}
    var settings:   SurfaceSettings
    var result = try readSurfaceObject(mounts, package, object, ref parameters, ref settings, 0)
    result.alphaMode   = settings.alphaMode
    result.cutoff      = settings.cutoff
    result.doubleSided = settings.doubleSided
    result.unlit       = settings.unlit
    result.readsComponent = readsComponent
    return #move result
}

private func readSurfaceObject(mounts: *ProjectMounts, package: *const Package, object: ObjectExport, parameters: *MaterialParameters, settings: *SurfaceSettings, depth: u32,
                               landscape: maybe *HashTable!{String, SurfaceSource} = null,
                               panorama: maybe *Pixel.Image = null)->SurfaceSource fail
{
    if depth >= 16
    {
        fail UnsupportedFormatError{"Unreal material inheritance exceeds the preview limit."}
    }

    let name   = package.className(object)
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property = Property{}
    if name != "Material" and isSurfaceClass(name)
    {
        var parent = 0_s32
        while try package.readProperty(ref reader, ref property)
        {
            var value = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "Parent":                 parent = try value.number!{s32}()
            case "TextureParameterValues": try readParameterArray(package, ref value, ref parameters.samples, .Texture)
            case "ScalarParameterValues":  try readParameterArray(package, ref value, ref parameters.scalars, .Scalar)
            case "VectorParameterValues":  try readParameterArray(package, ref value, ref parameters.colors, .Color)
            case "BasePropertyOverrides":  try readOverrides(package, ref value, settings)
            case "StaticParameters", "StaticParametersRuntime": try readStaticParameters(package, ref value, parameters)
            default:                       break
            }
        }

        // Recent packages keep the masks with the other data of the editor.
        for editor in package.exports
            where editor.outer > 0 and
                  cast(u64, editor.outer) <= package.exports.count and
                  package.exports[cast(u64, editor.outer - 1)].offset == object.offset and
                  package.className(editor) == "MaterialInstanceEditorOnlyData"
        {
            var saved = Archive{bytes: try landscapeExpressionProperty(package, editor, "StaticParameters")}
            if saved.bytes.count
            {
                try readStaticParameters(package, ref saved, parameters)
            }
        }

        if parent > 0 and cast(u64, parent) <= package.exports.count
        {
            return try readSurfaceObject(mounts, package, package.exports[cast(u64, parent - 1)], parameters, settings, depth + 1, landscape, panorama)
        }

        let parentPath = package.importPath(parent)
        if isContentReference(parentPath)
        {
            let loaded = catch loadMountedAsset(mounts, parentPath)
            {
                var surface: SurfaceSource
                if not landscape and interchangeSurface(parentPath, parameters, settings, ref surface)
                {
                    surface.unavailableParent = parentPath
                    return #move surface
                }

                surface = fallbackSurface(parameters)
                surface.unavailableParent = parentPath
                return #move surface
            }
            for item in loaded.exports where isSurfaceClass(loaded.className(item))
            {
                return try readSurfaceObject(mounts, ref loaded, item, parameters, settings, depth + 1, landscape, panorama)
            }
        }

        return fallbackSurface(parameters)
    }

    if name != "Material"
    {
        fail UnsupportedFormatError{"Unsupported Unreal material asset class."}
    }

    if landscape
    {
        try readLandscapeLayers(mounts, package, ref reader, parameters, landscape)
        for editor in package.exports where landscape.isEmpty() and package.className(editor) == "MaterialEditorOnlyData"
        {
            var properties = try package.objectData(editor)
            try package.beginObjectProperties(ref properties)
            try readLandscapeLayers(mounts, package, ref properties, parameters, landscape)
        }

        return {}
    }

    var result: SurfaceSource
    var inputs: MaterialInputLinks
    var attributes: [..] const u8 = []
    try readMaterialInputs(package, ref reader, parameters, settings, ref result, ref attributes, ref inputs)

    // Newer editor packages store material inputs in a related export.
    for editor in package.exports where package.className(editor) == "MaterialEditorOnlyData"
    {
        var properties = try package.objectData(editor)
        try package.beginObjectProperties(ref properties)
        try readMaterialInputs(package, ref properties, parameters, settings, ref result, ref attributes, ref inputs)
        break
    }

    if panorama
    {
        if settings.isSky and settings.unlit and settings.alphaMode == .Opaque and not settings.useMaterialAttributes
        {
            deref panorama = try bakeSkyPanorama(package, inputs.pin[cast(u32, SurfaceInput.Emissive)], parameters)
        }
        return {}
    }

    // Prism projects the texels and the factors of a decal, and evaluates no shader for it.
    let domain  = Archive{bytes: try landscapeExpressionProperty(package, object, "MaterialDomain")}
    let isDecal = domain.bytes.count >= 4 and package.name(Math.readLittleEndian!{u32}(domain.bytes.buffer)) == "MD_DeferredDecal"
    let isLiquid = not isDecal and settings.model == LiquidModel
    if settings.useMaterialAttributes
    {
        result = try readMaterialAttributes(mounts, package, attributes, parameters)
    }
    else if isDecal
    {
        result.approximate = true
    }
    else
    {
        result.shader = try translateMaterial(mounts, package, ref inputs, parameters, settings.tangentNormal, settings.unlit, settings.alphaMode == .Blend or isLiquid)
        result.approximate = result.approximate or (inputs.approximate & ~result.shader.outputs) != 0
    }

    if not result.approximate
    {
        try bakeStandIns(ref result, mounts, package, object, parameters, settings)
    }
    else if not result.phong.present
    {
        try applyBake(ref result, mounts, package, object, parameters, settings)
        // Spatial inputs cannot be baked into UV textures. Follow the active
        // surface bundle for those outputs, never the disconnected legacy pins.
        if result.approximate and not isDecal and (inputs.front.count or settings.useMaterialAttributes)
        {
            let bundle = inputs.front.count ? inputs.front : attributes
            result.shader = try translateMaterial(mounts, package, ref inputs, parameters, settings.tangentNormal, settings.unlit, settings.alphaMode == .Blend or isLiquid, bundle,
                                                  result.blockedProblem[cast(u32, SurfaceInput.Specular)] != 0,
                                                  result.blockedProblem[cast(u32, SurfaceInput.Subsurface)] != 0)
        }
    }

    // Disconnected graph inputs use Unreal's defaults. Look for useful texture
    // parameters when a connected expression could not be reduced to PBR.
    if result.approximate
    {
        try addDefaultSamples(package, parameters)
        let fallback = fallbackSurface(parameters)
        for slot in cast(u32, SurfaceInput.Packed)
        {
            if not result.values[slot].present and fallback.values[slot].present
            {
                result.values[slot] = fallback.values[slot]
            }
        }
    }

    if isLiquid
    {
        result.liquid   = try readLiquid(mounts, package, parameters)
        result.isLiquid = true
    }

    if not settings.unlit
    {
        try replaceColorGain(ref result.values[cast(u32, SurfaceInput.BaseColor)], package, parameters)
    }

    return #move result
}

// A product whose other operand nobody could read leaves its constant alone. Beyond one that is a
// gain and not a color: the material then shows its own color texture, or white without one.
private func replaceColorGain(color: *SurfaceValue, package: *const Package, parameters: *MaterialParameters) fail
{
    let gain = Math.max(color.factor.x, Math.max(color.factor.y, color.factor.z))
    if not color.present or not color.approximate or not color.texture.isEmpty() or gain <= 1
    {
        return
    }

    try addDefaultSamples(package, parameters)
    let fallback = fallbackSurface(parameters)
    let known    = ref fallback.values[cast(u32, SurfaceInput.BaseColor)]
    if known.present and not known.texture.isEmpty()
    {
        deref color = deref known
        color.approximate = true
        return
    }

    color.factor = Vector4.min(color.factor, {1, 1, 1, 1})
}

// The shader of the graph gives the exact coverage and color, but the shadows, the rays and the pipeline
// that draws while it cooks read those of the material: a wrong coverage there closes a clear pane, and a
// wall without its color reflects all the light that it receives.
private func bakeStandIns(result: *SurfaceSource, mounts: *ProjectMounts, package: *const Package, object: ObjectExport, parameters: *MaterialParameters, settings: *const SurfaceSettings) fail
{
    const Color  = cast(u32, SurfaceInput.BaseColor)
    let coverage = cast(u32, settings.alphaMode == .Mask ? SurfaceInput.OpacityMask : SurfaceInput.Opacity)
    let hasColor = settings.unlit or (result.shader.outputs & (1_u32 << Color)) == 0 or
                   (result.values[Color].present and not result.values[Color].approximate)
    let hasCoverage = settings.alphaMode == .Opaque or not result.values[coverage].approximate
    if hasColor and hasCoverage
    {
        return
    }

    let baked = catch bakeMaterial(mounts, package, object, parameters, {settings.alphaMode, settings.blend, settings.model, settings.useMaterialAttributes, settings.tangentNormal}) orelse {{}, false}
    try checkCancellation()
    if not hasCoverage and baked.bake.known & (1_u32 << coverage)
    {
        result.values[coverage] = baked.bake.values[coverage]
    }

    if hasColor
    {
        return
    }

    if baked.bake.known & (1_u32 << Color)
    {
        result.values[Color] = baked.bake.values[Color]
        return
    }

    // The color depends on the place or on the paint of the surface. One of the textures that it mixes is nearer to
    // it than white.
    try addDefaultSamples(package, parameters)
    let fallback = fallbackSurface(parameters)
    if fallback.values[Color].present
    {
        result.values[Color] = fallback.values[Color]
    }
}

// Replaces the inputs whose graph evaluates to constants and texels. A front material replaces
// them all. A partial bake can still recover missing coverage independently of the color inputs.
private func applyBake(result: *SurfaceSource, mounts: *ProjectMounts, package: *const Package, object: ObjectExport, parameters: *const MaterialParameters, settings: *SurfaceSettings) fail
{
    var baked = catch bakeMaterial(mounts, package, object, parameters, {settings.alphaMode, settings.blend, settings.model, settings.useMaterialAttributes, settings.tangentNormal}) as error
    {
        try checkCancellation()
        result.problems.add(Errors.message(error))
        return
    }

    result.facing = baked.bake.facing
    result.foliage = #move baked.bake.foliage
    result.blockedProblem = baked.bake.blockedProblem
    result.spatialProblems = baked.bake.spatialProblems
    let isExact = baked.bake.problems.isEmpty()
    if not isExact and not baked.front
    {
        let slot = cast(u32, settings.alphaMode == .Mask ? SurfaceInput.OpacityMask : SurfaceInput.Opacity)
        if not result.values[slot].present and baked.bake.known & (1_u32 << slot)
        {
            result.values[slot] = #move baked.bake.values[slot]
        }

        result.problems = #move baked.bake.problems
        return
    }

    if baked.front
    {
        for slot in SurfaceInputCount
        {
            result.values[slot] = {}
        }
    }

    for slot in SurfaceInputCount where baked.bake.known & (1_u32 << slot)
    {
        result.values[slot] = #move baked.bake.values[slot]
    }

    result.shader      = {}
    result.specular    = #move baked.bake.specular
    result.problems    = #move baked.bake.problems
    result.approximate = not isExact
    settings.unlit     = settings.unlit or baked.bake.unlit
}

// Landscape material attributes are reduced to the PBR inputs of each named paint layer.
func readLandscapeSurfaces(mounts: *ProjectMounts, package: *const Package, object: ObjectExport)->HashTable!{String, SurfaceSource} fail
{
    var result: HashTable!{String, SurfaceSource}
    var parameters: MaterialParameters
    var settings: SurfaceSettings
    discard try readSurfaceObject(mounts, package, object, ref parameters, ref settings, 0, ref result)
    return #move result
}

private func readLandscapeLayers(mounts: *ProjectMounts, package: *const Package, reader: *Archive, parameters: *MaterialParameters, layers: *HashTable!{String, SurfaceSource}) fail
{
    var property: Property
    var links: [..] const u8 = []
    while try package.readProperty(reader, ref property)
    {
        let name = package.name(property.nameIndex)
        if name == "BaseColor" or name == "MaterialAttributes"
        {
            var steps: u32
            let blend = try landscapeBlendInputs(package, property.data, parameters, 0, ref steps)
            if blend.count
            {
                links = blend
                break
            }
        }
    }

    if not links.count
    {
        return
    }

    var array = Archive{bytes: links}
    let count = try package.beginStructArray(ref array)
    for _ in count
    {
        try checkCancellation()
        var name: String
        var input: [..] const u8 = []
        while try package.readProperty(ref array, ref property)
        {
            var value = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "LayerName":  name  = try package.readNumberedName(ref value)
            case "LayerInput": input = property.data
            default: break
            }
        }

        if name.isEmpty() or not input.count
        {
            continue
        }

        var surface: SurfaceSource
        let names = ["BaseColor", "Normal", "Roughness", "Metallic"]
        let slots = [SurfaceInput.BaseColor, .Normal, .Roughness, .Metallic]
        for field, index in names
        {
            let slot = slots[index]
            var steps = 0_u32
            let value = catch readAttributeSignal(mounts, package, input, field, slot, parameters, 0, ref steps)
            {
                try checkCancellation()
                continue
            }

            surface.approximate = surface.approximate or value.approximate
            surface.values[index] = #move value
        }

        if surface.values[cast(u32, SurfaceInput.BaseColor)].present
        {
            layers[String.toLower(name, .Unicode)] = #move surface
        }
    }
}

// A material can post-process the painted color before sending it to the surface.
private func landscapeBlendInputs(package: *const Package, input: [..] const u8, parameters: *const MaterialParameters,
                                  depth: u32, steps: *u32)->[..] const u8 fail
{
    if depth >= 32 or deref steps >= 256
    {
        return []
    }

    let index = landscapeExpression(package, input)
    if not index
    {
        return []
    }

    deref steps += 1
    let object = package.exports[index - 1]
    let kind = package.className(object)
    switch kind
    {
    case "MaterialExpressionLandscapeLayerBlend":
        return try landscapeExpressionProperty(package, object, "Layers")

    case "MaterialExpressionMakeMaterialAttributes":
        let source = try landscapeExpressionProperty(package, object, "BaseColor")
        return try landscapeBlendInputs(package, source, parameters, depth + 1, steps)

    case "MaterialExpressionBreakMaterialAttributes":
        let source = try landscapeExpressionProperty(package, object, "MaterialAttributes")
        return try landscapeBlendInputs(package, source, parameters, depth + 1, steps)

    case "MaterialExpressionReroute", "MaterialExpressionNamedRerouteDeclaration", "MaterialExpressionNamedRerouteUsage":
        let source = try landscapeRerouteInput(package, object, kind)
        return try landscapeBlendInputs(package, source, parameters, depth + 1, steps)

    case "MaterialExpressionStaticSwitchParameter":
        let source = try landscapeSwitchInput(package, object, parameters)
        return try landscapeBlendInputs(package, source, parameters, depth + 1, steps)

    case "MaterialExpressionMultiply", "MaterialExpressionAdd", "MaterialExpressionLinearInterpolate", "MaterialExpressionBlendMaterialAttributes":
        for arm in ["A", "B"]
        {
            let source = try landscapeExpressionProperty(package, object, arm)
            let blend = try landscapeBlendInputs(package, source, parameters, depth + 1, steps)
            if blend.count
            {
                return blend
            }
        }

    default: break
    }

    return []
}

func landscapeRerouteInput(package: *const Package, object: ObjectExport, kind: string)->[..] const u8 fail
{
    if kind == "MaterialExpressionNamedRerouteUsage"
    {
        let declaration = try package.objectReference(object, "Declaration")
        if declaration <= 0 or cast(u64, declaration) > package.exports.count
        {
            return []
        }

        return try landscapeExpressionProperty(package, package.exports[cast(u64, declaration - 1)], "Input")
    }

    return try landscapeExpressionProperty(package, object, "Input")
}

func landscapeSwitchInput(package: *const Package, object: ObjectExport,
                                  parameters: *const MaterialParameters)->[..] const u8 fail
{
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    var name: String
    var enabled = false
    var yes, no: [..] const u8 = []
    while try package.readProperty(ref reader, ref property)
    {
        switch package.name(property.nameIndex)
        {
        case "DefaultValue": enabled = property.truth
        case "ParameterName":
            var value = Archive{bytes: property.data}
            name = String.toLower(try package.readNumberedName(ref value), .Unicode)

        case "A": yes = property.data
        case "B": no  = property.data
        default: break
        }
    }

    if let override = findParameter(parameters.switches.toSlice(), name)
    {
        enabled = override.value.factor.x != 0
    }

    return enabled ? yes : no
}

struct LandscapeCall
{
    package: *const Package
    object:  ObjectExport
    parent:  maybe *const LandscapeCall
}

func landscapeCallInput(call: *const LandscapeCall, id: [..] const u8)->[..] const u8 fail
{
    let inputs = try landscapeExpressionProperty(call.package, call.object, "FunctionInputs")
    if id.count != 16 or not inputs.count
    {
        return []
    }

    var reader = Archive{bytes: inputs}
    let count = try call.package.beginStructArray(ref reader)
    for _ in count
    {
        var property: Property
        var match = false
        var source: [..] const u8 = []
        while try call.package.readProperty(ref reader, ref property)
        {
            switch call.package.name(property.nameIndex)
            {
            case "ExpressionInputId":
                match = property.data.count == 16 and Slice.equals(id, property.data)

            case "Input": source = property.data
            default: break
            }
        }

        if match
        {
            return source
        }
    }

    return []
}

private func readAttributeSignal(mounts: *ProjectMounts, package: *const Package, input: [..] const u8, field: string,
                                 slot: SurfaceInput, parameters: *MaterialParameters, depth: u32, steps: *u32,
                                 call: maybe *const LandscapeCall = null)->SurfaceValue fail
{
    let index = landscapeExpression(package, input)
    if not index or depth >= 32 or deref steps >= 256
    {
        return {}
    }

    deref steps += 1
    let object = package.exports[index - 1]
    let kind = package.className(object)
    switch kind
    {
    case "MaterialExpressionMakeMaterialAttributes":
        let source = try landscapeExpressionProperty(package, object, field)
        return try readAttributeSignal(mounts, package, source, field, slot, parameters, depth + 1, steps, call)

    case "MaterialExpressionBreakMaterialAttributes":
        let source = try landscapeExpressionProperty(package, object, "MaterialAttributes")
        return try readAttributeSignal(mounts, package, source, field, slot, parameters, depth + 1, steps, call)

    case "MaterialExpressionReroute", "MaterialExpressionNamedRerouteDeclaration", "MaterialExpressionNamedRerouteUsage":
        let source = try landscapeRerouteInput(package, object, kind)
        return try readAttributeSignal(mounts, package, source, field, slot, parameters, depth + 1, steps, call)

    case "MaterialExpressionStaticSwitchParameter":
        let source = try landscapeSwitchInput(package, object, parameters)
        return try readAttributeSignal(mounts, package, source, field, slot, parameters, depth + 1, steps, call)

    case "MaterialExpressionFunctionInput":
        if call
        {
            let source = try landscapeCallInput(call, try landscapeExpressionProperty(package, object, "Id"))
            return try readAttributeSignal(mounts, call.package, source, field, slot, parameters, depth + 1, steps, call.parent)
        }

    case "MaterialExpressionTextureObject", "MaterialExpressionTextureObjectParameter":
        return try readTextureObject(package, object, parameters)

    case "MaterialExpressionMaterialFunctionCall":
        let path = package.importPath(try package.objectReference(object, "MaterialFunction"))
        if isContentReference(path) and not Utf8.startsWith(path, "/Engine/")
        {
            let function = try loadMountedAsset(mounts, path)
            let output = input.count >= 8 ? Math.readLittleEndian!{u32}(input, 4) : 0_u32
            let outputId = try landscapeFunctionOutputId(package, object, output)
            let scopeCall = LandscapeCall{package: package, object: object, parent: call}
            var unnamed: [..] const u8 = []
            var selected: [..] const u8 = []
            var count = 0_u32
            for item in function.exports where function.className(item) == "MaterialExpressionFunctionOutput"
            {
                count += 1
                let id = try landscapeExpressionProperty(ref function, item, "Id")
                let source = try landscapeExpressionProperty(ref function, item, "A")
                if outputId.count == 16 and id.count == 16 and Memory.compare(outputId.buffer, id.buffer, 16) == 0
                {
                    selected = source
                    break
                }

                unnamed = source
            }

            if not selected.count and not output and count == 1
            {
                selected = unnamed
            }

            if selected.count
            {
                let signal = try readAttributeSignal(mounts, ref function, selected, field, slot, parameters, depth + 1, steps, ref scopeCall)
                if signal.present
                {
                    return signal
                }

                // Preserve the material's declared input if the function performs a
                // projection or a combination we cannot reduce to a sampled layer.
                let wanted = field == "BaseColor" ? "Color" : field
                for item in function.exports where function.className(item) == "MaterialExpressionFunctionInput"
                {
                    var name = Archive{bytes: try landscapeExpressionProperty(ref function, item, "InputName")}
                    if name.bytes.count >= 8 and (try function.readNumberedName(ref name)) == wanted
                    {
                        let source = try landscapeCallInput(ref scopeCall, try landscapeExpressionProperty(ref function, item, "Id"))
                        var fallback = try readAttributeSignal(mounts, package, source, field, slot, parameters, depth + 1, steps, call)
                        if fallback.present
                        {
                            fallback.approximate = true
                            return #move fallback
                        }
                    }
                }
            }
        }

    default: break
    }

    parameters.blendColor = slot == .BaseColor
    var signal: SurfaceValue
    catch
    {
        signal = try readSignal(package, input, parameters, depth, steps)
    }
    {
        try checkCancellation()
    }
    if (not signal.present or signal.texture.isEmpty()) and
       (kind == "MaterialExpressionLinearInterpolate" or kind == "MaterialExpressionBlendMaterialAttributes")
    {
        // Keep the first authored textured branch when a procedural blend is unavailable.
        for arm in ["A", "B"]
        {
            let source = try landscapeExpressionProperty(package, object, arm)
            let branch = catch readAttributeSignal(mounts, package, source, field, slot, parameters, depth + 1, steps, call)
            {
                try checkCancellation()
                continue
            }
            if branch.present
            {
                signal = #move branch
                signal.approximate = true
                if not signal.texture.isEmpty()
                {
                    break
                }
            }
        }
    }

    return #move signal
}

func landscapeFunctionOutputId(package: *const Package, object: ObjectExport, index: u32)->[..] const u8 fail
{
    let outputs = try landscapeExpressionProperty(package, object, "FunctionOutputs")
    if not outputs.count
    {
        return []
    }

    var reader = Archive{bytes: outputs}
    let count = try package.beginStructArray(ref reader)
    if index >= count
    {
        return []
    }

    // Unreal stores the call's connector order separately from the function export order.
    for ordinal in index + 1
    {
        var property: Property
        while try package.readProperty(ref reader, ref property)
        {
            if ordinal == index and package.name(property.nameIndex) == "ExpressionOutputId"
            {
                return property.data
            }
        }
    }

    return []
}

func landscapeExpression(package: *const Package, input: [..] const u8)->u32
{
    if input.count >= 4
    {
        let reference = Math.readLittleEndian!{s32}(input, 0)
        if reference > 0 and cast(u64, reference) <= package.exports.count
        {
            return cast(u32, reference)
        }
    }

    return 0
}

func landscapeExpressionProperty(package: *const Package, object: ObjectExport, name: string)->[..] const u8 fail
{
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        if package.name(property.nameIndex) == name
        {
            return property.data
        }
    }

    return []
}

private func addDefaultSamples(package: *const Package, parameters: *MaterialParameters) fail
{
    for object in package.exports where Utf8.startsWith(package.className(object), "MaterialExpressionTextureSample")
    {
        var entry: Parameter
        var coordinates: [..] const u8 = []
        var reader = try package.objectData(object)
        try package.beginObjectProperties(ref reader)
        var property = Property{}
        while try package.readProperty(ref reader, ref property)
        {
            var value = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "Texture":       entry.value.texture = package.importPath(try value.number!{s32}())
            case "ParameterName": entry.name = String.toLower(try package.readNumberedName(ref value), .Unicode)
            case "Coordinates":   coordinates = property.data
            case "SamplerType":
                if property.data.count >= 8
                {
                    let sampler = try package.readNumberedName(ref value)
                    entry.normalSample = sampler == "SAMPLERTYPE_Normal" or sampler == "SAMPLERTYPE_VirtualNormal"
                }

            default: break
            }
        }

        if not entry.value.texture.isEmpty() and (entry.name.isEmpty() or not findParameter(parameters.samples.toSlice(), entry.name))
        {
            entry.value.present = true
            if coordinates.count >= 4 and Math.readLittleEndian!{s32}(coordinates, 0) != 0
            {
                var steps: u32
                entry.value.approximate = not (try readTextureCoordinates(package, coordinates, parameters, ref entry.value, 0, ref steps))
            }

            parameters.samples.add(#move entry)
        }
    }
}

private func readStaticParameters(package: *const Package, reader: *Archive, parameters: *MaterialParameters) fail
{
    var property = Property{}
    while try package.readProperty(reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "StaticSwitchParameters":        try readParameterArray(package, ref value, ref parameters.switches, .Switch)
        case "StaticComponentMaskParameters": try readParameterArray(package, ref value, ref parameters.masks, .Mask)
        default: break
        }
    }
}

private enum ParameterKind
{
    Texture
    Scalar
    Color
    Switch
    Mask     // One lane per channel.
}

private func readParameterArray(package: *const Package, reader: *Archive, list: *Array!{Parameter}, kind: ParameterKind) fail
{
    let count = try package.beginStructArray(reader)
    for _ in count
    {
        var parameter: Parameter
        var overrides = kind != .Switch and kind != .Mask
        if not overrides
        {
            parameter.value = uniform(0)
        }

        var property = Property{}
        while try package.readProperty(reader, ref property)
        {
            var value = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "ParameterInfo":
                var info = Property{}
                while try package.readProperty(ref value, ref info)
                {
                    if package.name(info.nameIndex) == "Name"
                    {
                        var data = Archive{bytes: info.data}
                        parameter.name = String.toLower(try package.readNumberedName(ref data), .Unicode)
                    }
                }

            case "ParameterName":
                parameter.name = String.toLower(try package.readNumberedName(ref value), .Unicode)

            case "bOverride":
                overrides = property.truth

            case "R", "G", "B", "A":
                if kind == .Mask
                {
                    let share = property.truth ? 1_f32 : 0
                    switch package.name(property.nameIndex)
                    {
                    case "R": parameter.value.factor.x = share
                    case "G": parameter.value.factor.y = share
                    case "B": parameter.value.factor.z = share
                    default:  parameter.value.factor.w = share
                    }
                }

            case "Value":
                if kind == .Switch
                {
                    parameter.value = uniform(property.truth ? 1 : 0)
                }

            case "ParameterValue":
                switch kind
                {
                case .Texture:
                    parameter.value.texture = package.importPath(try value.number!{s32}())
                    parameter.value.present = not parameter.value.texture.isEmpty()

                case .Scalar:
                    let amount = try finiteFloat(ref value)
                    parameter.value = {factor: {amount, amount, amount, amount}, present: true}

                case .Color:
                    parameter.value = {factor: try linearColor(ref value), present: true}

                case .Switch, .Mask:
                    break
                }

            default:
                break
            }
        }

        if overrides and
           parameter.value.present and
           not parameter.name.isEmpty() and
           not findParameter(list.toSlice(), parameter.name)
        {
            list.add(#move parameter)
        }
    }
}

private func readOverrides(package: *const Package, reader: *Archive, settings: *SurfaceSettings) fail
{
    var values: SurfaceSettings
    var mask:   u32
    var property = Property{}
    while try package.readProperty(reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "bOverride_BlendMode":
            if property.truth
            {
                mask |= 1
            }

        case "bOverride_TwoSided":
            if property.truth
            {
                mask |= 2
            }

        case "bOverride_OpacityMaskClipValue":
            if property.truth
            {
                mask |= 4
            }

        case "bOverride_ShadingModel":
            if property.truth
            {
                mask |= 8
            }

        case "BlendMode":
            values.blend     = try package.readNumberedName(ref value)
            values.alphaMode = readBlendMode(values.blend)

        case "TwoSided":
            values.doubleSided = property.truth

        case "OpacityMaskClipValue":
            values.cutoff = Math.saturate(try finiteFloat(ref value))

        case "ShadingModel":
            values.model = try package.readNumberedName(ref value)
            values.unlit = values.model == "MSM_Unlit"

        default:
            break
        }
    }

    if mask & 1 and not settings.known.has(.Blend)
    {
        settings.alphaMode = values.alphaMode
        settings.blend     = values.blend
        settings.known     |= .Blend
    }

    if mask & 2 and not settings.known.has(.TwoSided)
    {
        settings.doubleSided = values.doubleSided
        settings.known       |= .TwoSided
    }

    if mask & 4 and not settings.known.has(.Cutoff)
    {
        settings.cutoff = values.cutoff
        settings.known  |= .Cutoff
    }

    if mask & 8 and not settings.known.has(.Shading)
    {
        settings.model = values.model
        settings.unlit = values.unlit
        settings.known |= .Shading
    }
}

private func readMaterialInputs(package: *const Package, reader: *Archive, parameters: *MaterialParameters,
                                settings: *SurfaceSettings, result: *SurfaceSource, attributes: *[..] const u8,
                                links: *MaterialInputLinks) fail
{
    var property = Property{}
    while try package.readProperty(reader, ref property)
    {
        var value = Archive{bytes: property.data}
        let name  = package.name(property.nameIndex)
        switch name
        {
        case "BlendMode":
            if not settings.known.has(.Blend)
            {
                settings.known     |= .Blend
                settings.blend     = try package.readNumberedName(ref value)
                settings.alphaMode = readBlendMode(settings.blend)
            }

        case "TwoSided":
            if not settings.known.has(.TwoSided)
            {
                settings.known       |= .TwoSided
                settings.doubleSided = property.truth
            }

        case "OpacityMaskClipValue":
            if not settings.known.has(.Cutoff)
            {
                settings.known  |= .Cutoff
                settings.cutoff = Math.saturate(try finiteFloat(ref value))
            }

        case "bIsSky": settings.isSky = property.truth
        case "ShadingModel":
            if not settings.known.has(.Shading)
            {
                settings.known |= .Shading
                settings.model = try package.readNumberedName(ref value)
                settings.unlit = settings.model == "MSM_Unlit"
            }

        case "bTangentSpaceNormal", "TangentSpaceNormal":
            settings.tangentNormal = property.truth

        case "bUseMaterialAttributes":
            settings.useMaterialAttributes = property.truth

        case "MaterialAttributes":
            deref attributes = property.data

        default:
            let slot = surfaceInput(name)
            if slot != .Unknown and not settings.useMaterialAttributes
            {
                let index = cast(u32, slot)
                let bit = 1_u32 << index
                links.pin[index] = property.data
                links.approximate &= ~bit
                if not settings.unlit and slot == .BaseColor
                {
                    result.phong = catch readPhongInputs(package, property.data, parameters) orelse PhongInputs{}
                }

                let parsed = catch readMaterialInput(package, property.data, parameters, slot)
                {
                    links.approximate |= bit
                    continue
                }
                if parsed.present
                {
                    result.values[index] = parsed
                }
                if parsed.approximate or (not parsed.present and property.data.count >= 4 and Math.readLittleEndian!{s32}(property.data, 0) != 0)
                {
                    links.approximate |= bit
                }
            }
            else if name == "FrontMaterial"
            {
                if try hasFrontMaterial(package, property.data)
                {
                    links.front = property.data
                    result.approximate = true
                }
            }
            else if (name == "WorldPositionOffset" or name == "PixelDepthOffset") and
                    property.data.count >= 4 and
                    Math.readLittleEndian!{s32}(property.data, 0) != 0
            {
                if name == "WorldPositionOffset"
                {
                    links.offset = property.data
                }
                result.approximate = true
            }
        }
    }
}

private func readMaterialAttributes(mounts: *ProjectMounts, package: *const Package, attributes: [..] const u8,
                                    parameters: *MaterialParameters)->SurfaceSource fail
{
    var result: SurfaceSource
    if attributes.count < 4 or not Math.readLittleEndian!{s32}(attributes, 0)
    {
        return #move result
    }

    // The active bundle replaces the legacy pins. This projection does not
    // evaluate all material attributes (for example world position offset).
    result.approximate = true
    for field in ["BaseColor", "Normal", "Roughness", "Metallic", "AmbientOcclusion", "EmissiveColor", "Opacity", "OpacityMask"]
    {
        let slot = surfaceInput(field)
        var steps: u32
        var value = catch readAttributeSignal(mounts, package, attributes, field, slot, parameters, 0, ref steps)
        {
            try checkCancellation()
            continue
        }
        if value.vertexColor and slot != .BaseColor and slot != .Opacity and slot != .OpacityMask
        {
            value.vertexColor = false
        }

        result.values[cast(u32, slot)] = #move value
    }

    return #move result
}

private func surfaceInput(name: string)->SurfaceInput
{
    switch name
    {
    case "BaseColor":        return .BaseColor
    case "Normal":           return .Normal
    case "Roughness":        return .Roughness
    case "Metallic":         return .Metallic
    case "AmbientOcclusion": return .Occlusion
    case "EmissiveColor":    return .Emissive
    case "Opacity":          return .Opacity
    case "OpacityMask":      return .OpacityMask
    default:                 return .Unknown
    }
}

private func readBlendMode(mode: string)->Prism.AlphaMode
{
    switch mode
    {
    case "BLEND_Masked": return .Mask

    case "BLEND_Translucent", "BLEND_Additive", "BLEND_Modulate",
         "BLEND_AlphaComposite", "BLEND_AlphaHoldout",
         "BLEND_TranslucentGreyTransmittance", "BLEND_TranslucentColoredTransmittance":
        return .Blend

    default: return .Opaque
    }
}

// These are the saved inputs to the stock Interchange conversion. Keep them as material data
// so all instances can share one shader, including those with different parameter overrides.
private func readPhongInputs(package: *const Package, input: [..] const u8, parameters: *MaterialParameters)->PhongInputs fail
{
    let expression = landscapeExpression(package, input)
    if not expression or input.count < 8 or Math.readLittleEndian!{u32}(input, 4) != 0
    {
        return {}
    }

    let object = package.exports[expression - 1]
    if package.className(object) != "MaterialExpressionMaterialFunctionCall" or
       package.importPath(try package.objectReference(object, "MaterialFunction")) != InterchangePhong
    {
        return {}
    }

    let saved = try landscapeExpressionProperty(package, object, "FunctionInputs")
    if not saved.count
    {
        return {}
    }

    var inputs: [2] [..] const u8 = [[], []]
    try readFunctionInputs(package, saved, inputs, ["SpecularColor", "Shininess"])
    var steps: u32
    let specular = try readSignal(package, inputs[0], parameters, 0, ref steps)
    let shininess = try readSignal(package, inputs[1], parameters, 0, ref steps)
    if not specular.present or not shininess.present or
       specular.approximate or shininess.approximate or specular.vertexColor or shininess.vertexColor or
       not specular.texture.isEmpty() or not shininess.texture.isEmpty()
    {
        return {}
    }

    return {specular: {specular.factor.x, specular.factor.y, specular.factor.z},
            shininess: Math.max(shininess.factor.x, 0), present: true}
}

private func readMaterialInput(package: *const Package, bytes: [..] const u8, parameters: *MaterialParameters, slot: SurfaceInput)->SurfaceValue fail
{
    parameters.blendColor = slot == .BaseColor
    var reader = Archive{bytes: bytes}
    let index  = try reader.number!{s32}()
    if index != 0
    {
        var steps = 0_u32
        var signal = try readSignal(package, bytes, parameters, 0, ref steps)
        if signal.vertexColor and slot != .BaseColor and slot != .Opacity and slot != .OpacityMask
        {
            signal.vertexColor = false
            signal.approximate = true
        }

        return #move signal
    }

    if bytes.count >= 44
    {
        try reader.skip(32)
        if try reader.number!{u32}()
        {
            if slot == .BaseColor or slot == .Emissive
            {
                if bytes.count == 56
                {
                    return {factor: try linearColor(ref reader), present: true}
                }

                let blue  = try reader.number!{u8}()
                let green = try reader.number!{u8}()
                let red   = try reader.number!{u8}()
                let alpha = try reader.number!{u8}()
                let value = Pixel.Color{r: red, g: green, b: blue, a: alpha}
                return {factor: value.toLinear(), present: true}
            }

            if slot != .Normal
            {
                let amount = try finiteFloat(ref reader)
                return {factor: {amount, amount, amount, amount}, present: true}
            }
        }
    }

    return {}
}

// A centered sky dome uses normalize(WorldPosition - ObjectPositionWS).
// The panorama evaluates that expression at infinity, without the dome mesh.
private func isSkyDirection(package: *const Package, item: ObjectExport)->bool fail
{
    let difference = landscapeExpression(package, try landscapeExpressionProperty(package, item, "VectorInput"))
    if not difference
    {
        return false
    }

    let subtract = package.exports[difference - 1]
    if package.className(subtract) != "MaterialExpressionSubtract"
    {
        return false
    }

    let left  = landscapeExpression(package, try landscapeExpressionProperty(package, subtract, "A"))
    let right = landscapeExpression(package, try landscapeExpressionProperty(package, subtract, "B"))
    return left != 0 and right != 0 and
           package.className(package.exports[left - 1]) == "MaterialExpressionWorldPosition" and
           package.className(package.exports[right - 1]) == "MaterialExpressionObjectPositionWS"
}

func readSignal(package: *const Package, bytes: [..] const u8, parameters: *MaterialParameters, depth: u32, steps: *u32)->SurfaceValue fail
{
    if bytes.count < 4 or depth >= 32 or deref steps >= 1024
    {
        return {}
    }

    deref steps += 1
    let reference = Math.readLittleEndian!{s32}(bytes, 0)
    if reference <= 0 or cast(u64, reference) > package.exports.count
    {
        return {}
    }

    let item = package.exports[cast(u64, reference - 1)]
    let kind = package.className(item)
    if parameters.skyDirectional and kind == "MaterialExpressionNormalize" and try isSkyDirection(package, item)
    {
        let direction = parameters.skyDirection
        return {factor: {direction.x, direction.y, direction.z, 1}, present: true}
    }

    if kind == "MaterialExpressionVertexColor"
    {
        let output = bytes.count >= 8 ? Math.readLittleEndian!{u32}(bytes, 4) : 0_u32
        return {present: true, vertexColor: true, singleChannel: output >= 1 and output <= 4, channel: output >= 1 and output <= 4 ? output - 1 : 0}
    }

    var reader = try package.objectData(item)
    try package.beginObjectProperties(ref reader)
    var name:    String
    var texture: String
    var factor:  Vector4 = {0, 0, 0, 1}
    let multiply         = kind == "MaterialExpressionMultiply"
    let lerp             = kind == "MaterialExpressionLinearInterpolate"
    let staticSwitch     = kind == "MaterialExpressionStaticSwitchParameter" or kind == "MaterialExpressionStaticSwitch"
    let divide           = kind == "MaterialExpressionDivide"
    let binary           = multiply or
                           divide or
                           lerp or
                           kind == "MaterialExpressionAdd" or
                           kind == "MaterialExpressionSubtract"
    var a, b, alpha, input, coordinates, functionInputs, switchValue, low, high: [..] const u8 = []
    var functionRef:   s32
    var defaultSwitch: bool
    var fromPrimitive: bool
    var primitiveIndex: u32
    var constantA     = 0_f32
    var constantB     = multiply or divide ? 1_f32 : (kind == "MaterialExpressionPower" ? 2_f32 : 0_f32)
    var constantAlpha = 0.5_f32
    var constantLow   = 0_f32
    var constantHigh  = 1_f32
    var channel       = 0_u32
    var channelCount  = 0_u32
    var property      = Property{}
    while try package.readProperty(ref reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "ParameterName":
            name = String.toLower(try package.readNumberedName(ref value), .Unicode)

        case "bUseCustomPrimitiveData": fromPrimitive = property.truth
        case "PrimitiveDataIndex":      primitiveIndex = try value.number!{u8}()

        case "Texture":
            texture = package.importPath(try value.number!{s32}())

        case "DefaultValue", "Constant":
            defaultSwitch = property.truth
            if property.data.count == 16
            {
                factor = try linearColor(ref value)
            }

            if property.data.count == 4 and kind == "MaterialExpressionScalarParameter"
            {
                let amount = try finiteFloat(ref value)
                factor = {amount, amount, amount, amount}
            }

        case "R":
            if property.data.count == 4
            {
                factor.x = try finiteFloat(ref value)
            }
            else if property.truth
            {
                channelCount += 1
            }

        case "G":
            if property.data.count == 4
            {
                factor.y = try finiteFloat(ref value)
            }
            else if property.truth
            {
                channel      = 1
                channelCount += 1
            }

        case "B":
            if binary or staticSwitch
            {
                b = property.data
            }
            else if property.data.count == 4
            {
                factor.z = try finiteFloat(ref value)
            }
            else if property.truth
            {
                channel      = 2
                channelCount += 1
            }

        case "A":
            if binary or staticSwitch
            {
                a = property.data
            }
            else if property.data.count == 4
            {
                factor.w = try finiteFloat(ref value)
            }
            else if property.truth
            {
                channel      = 3
                channelCount += 1
            }

        case "Alpha":
            alpha = property.data

        case "Base":
            input = property.data

        case "Exponent":
            b = property.data

        case "ConstExponent":
            constantB = try finiteFloat(ref value)

        case "Min":
            low = property.data

        case "Max":
            high = property.data

        case "MinDefault":
            constantLow = try finiteFloat(ref value)

        case "MaxDefault":
            constantHigh = try finiteFloat(ref value)

        case "Value":
            switchValue = property.data

        case "MaterialFunction":
            functionRef = try value.number!{s32}()

        case "FunctionInputs":
            functionInputs = property.data

        case "Input", "Declaration":
            input = property.data

        case "Coordinates":
            coordinates = property.data

        case "ConstA":
            constantA = try finiteFloat(ref value)

        case "ConstB":
            constantB = try finiteFloat(ref value)

        case "ConstAlpha":
            constantAlpha = try finiteFloat(ref value)

        default:
            break
        }
    }

    if staticSwitch
    {
        var selected = defaultSwitch
        if let override = findParameter(parameters.switches.toSlice(), name)
        {
            selected = override.value.factor.x != 0
        }
        else if switchValue.count
        {
            let value = try readOperand(package, switchValue, defaultSwitch ? 1 : 0, parameters, depth + 1, steps)
            if not value.present or not value.texture.isEmpty()
            {
                return {}
            }

            selected = value.factor.x != 0
        }

        return try readSignal(package, selected ? a : b, parameters, depth + 1, steps)
    }

    if kind == "MaterialExpressionStaticBool"
    {
        return uniform(defaultSwitch ? 1 : 0)
    }

    if kind == "MaterialExpressionMaterialFunctionCall"
    {
        let output = bytes.count >= 8 ? Math.readLittleEndian!{u32}(bytes, 4) : 0_u32
        return try readFunctionSignal(package, functionRef, functionInputs, output, parameters, depth + 1, steps)
    }

    if kind == "MaterialExpressionPower" or
       kind == "MaterialExpressionClamp" or
       kind == "MaterialExpressionSaturate"
    {
        var result = try readSignal(package, input, parameters, depth + 1, steps)
        if not result.present
        {
            return {}
        }

        if kind == "MaterialExpressionPower"
        {
            let exponent = try readOperand(package, b, constantB, parameters, depth + 1, steps)
            if not exponent.present or not exponent.texture.isEmpty()
            {
                return {}
            }

            applySurfaceOperation(ref result, .Power, exponent.factor)
        }
        else
        {
            let minimum = try readOperand(package, low, constantLow, parameters, depth + 1, steps)
            let maximum = try readOperand(package, high, constantHigh, parameters, depth + 1, steps)
            if not minimum.present or
               not maximum.present or
               not minimum.texture.isEmpty() or
               not maximum.texture.isEmpty()
            {
                return {}
            }

            applySurfaceOperation(ref result, .Clamp, {minimum.factor.x, Math.max(minimum.factor.x, maximum.factor.x), 0, 0})
        }

        return #move result
    }

    if Utf8.startsWith(kind, "MaterialExpressionTextureSample")
    {
        if let override = findParameter(parameters.samples.toSlice(), name)
        {
            texture = override.value.texture
        }

        if not isContentReference(texture)
        {
            return {}
        }

        var result = SurfaceValue{texture: texture, present: true}
        let output = bytes.count >= 8 ? Math.readLittleEndian!{u32}(bytes, 4) : 0_u32
        result.singleChannel = output >= 1 and output <= 4
        result.channel       = result.singleChannel ? output - 1 : 0
        if coordinates.count >= 4 and Math.readLittleEndian!{s32}(coordinates, 0) != 0
        {
            result.approximate = not (try readTextureCoordinates(package, coordinates, parameters, ref result, depth + 1, steps))
        }

        return #move result
    }

    if kind == "MaterialExpressionScalarParameter" or kind == "MaterialExpressionVectorParameter"
    {
        if fromPrimitive and parameters.readPrimitive(primitiveIndex, kind == "MaterialExpressionScalarParameter" ? 1 : 4, ref factor)
        {
            return {factor: factor, present: true}
        }

        let list = kind == "MaterialExpressionScalarParameter" ? parameters.scalars.toSlice() : parameters.colors.toSlice()
        if let override = findParameter(list, name)
        {
            factor = override.value.factor
        }

        return {factor: factor, present: true}
    }

    if kind == "MaterialExpressionConstant" or
       kind == "MaterialExpressionConstant2Vector" or
       kind == "MaterialExpressionConstant3Vector" or
       kind == "MaterialExpressionConstant4Vector"
    {
        if kind == "MaterialExpressionConstant"
        {
            factor = {factor.x, factor.x, factor.x, factor.x}
        }

        return {factor: factor, present: true}
    }

    if kind == "MaterialExpressionChannelMaskParameter"
    {
        var result = try readSignal(package, input, parameters, depth + 1, steps)
        if let override = findParameter(parameters.colors.toSlice(), name)
        {
            factor = override.value.factor
        }

        let channels = [factor.x, factor.y, factor.z, factor.w]
        for amount, channel in channels where amount == 1
        {
            if factor.x + factor.y + factor.z + factor.w == 1 and
               Math.abs(factor.x) + Math.abs(factor.y) + Math.abs(factor.z) + Math.abs(factor.w) == 1
            {
                return surfaceChannel(#move result, cast(u32, channel))
            }
        }

        result.approximate = true
        return #move result
    }

    if kind == "MaterialExpressionComponentMask" or
       kind == "MaterialExpressionReroute" or
       kind == "MaterialExpressionNamedRerouteDeclaration" or
       kind == "MaterialExpressionNamedRerouteUsage" or
       kind == "MaterialExpressionOneMinus"
    {
        var result = try readSignal(package, input, parameters, depth + 1, steps)
        if kind == "MaterialExpressionComponentMask" and channelCount == 1
        {
            return surfaceChannel(#move result, channel)
        }
        else if kind == "MaterialExpressionOneMinus"
        {
            applySurfaceOperation(ref result, .Multiply, {-1, -1, -1, -1})
            applySurfaceOperation(ref result, .Add, {1, 1, 1, 1})
        }

        return #move result
    }

    if binary
    {
        var left  = try readOperand(package, a, constantA, parameters, depth + 1, steps)
        var right = try readOperand(package, b, constantB, parameters, depth + 1, steps)
        if divide
        {
            let d = right.factor
            if left.present and
               right.present and
               right.texture.isEmpty() and
               Math.abs(d.x) >= 1e-5 and
               Math.abs(d.y) >= 1e-5 and
               Math.abs(d.z) >= 1e-5 and
               Math.abs(d.w) >= 1e-5
            {
                left.factor      *= Vector4{1 / d.x, 1 / d.y, 1 / d.z, 1 / d.w}
                left.approximate = left.approximate or right.approximate
                return #move left
            }

            left.approximate = true
            return #move left
        }

        if not lerp and (not left.present or not right.present)
        {
            return representativeSignal(left, right)
        }

        if left.vertexColor or right.vertexColor
        {
            if not multiply or (left.vertexColor and right.vertexColor)
            {
                return representativeSignal(left, right)
            }

            if left.vertexColor
            {
                swap(ref left, ref right)
            }

            if not right.texture.isEmpty() or left.singleChannel or not left.operations.isEmpty()
            {
                return representativeSignal(left, right)
            }

            left.vertexColor   = true
            left.singleChannel = right.singleChannel
            left.channel       = right.channel
            left.factor       *= right.factor
            left.approximate   = left.approximate or right.approximate
            return #move left
        }

        if multiply and (left.texture.isEmpty() or right.texture.isEmpty())
        {
            if left.texture.isEmpty()
            {
                swap(ref left, ref right)
            }

            left.factor      *= right.factor
            left.approximate = left.approximate or right.approximate
            return #move left
        }

        if lerp
        {
            let weight = try readOperand(package, alpha, constantAlpha, parameters, depth + 1, steps)
            if not weight.present or not weight.texture.isEmpty() or weight.vertexColor
            {
                return representativeSignal(left, right)
            }

            if not weight.approximate and
               weight.factor.x == 0 and
               weight.factor.y == 0 and
               weight.factor.z == 0 and
               weight.factor.w == 0
            {
                return #move left
            }

            if not weight.approximate and
               weight.factor.x == 1 and
               weight.factor.y == 1 and
               weight.factor.z == 1 and
               weight.factor.w == 1
            {
                return #move right
            }

            if not left.present or not right.present
            {
                return representativeSignal(left, right)
            }

            if left.texture.isEmpty() and right.texture.isEmpty()
            {
                left.approximate = left.approximate or right.approximate or weight.approximate
                left.factor      += (right.factor - left.factor) * weight.factor
                return #move left
            }

            if left.texture.isEmpty() or right.texture.isEmpty()
            {
                let approximate = left.approximate or right.approximate or weight.approximate
                let one         = Vector4{1, 1, 1, 1}
                if left.texture.isEmpty()
                {
                    applySurfaceOperation(ref right, .Multiply, weight.factor)
                    applySurfaceOperation(ref right, .Add, left.factor * (one - weight.factor))
                    right.approximate = approximate
                    return #move right
                }

                applySurfaceOperation(ref left, .Multiply, one - weight.factor)
                applySurfaceOperation(ref left, .Add, right.factor * weight.factor)
                left.approximate = approximate
                return #move left
            }

            if parameters.blendColor and
               left.coordinate == right.coordinate and
               sameTextureTransform(left.transform, right.transform) and
               not left.approximate and
               not right.approximate and
               not weight.approximate and
               left.blend.isEmpty() and
               right.blend.isEmpty()
            {
                var result = SurfaceValue{present: true, texture: left.texture, coordinate: left.coordinate,
                                          transform: left.transform, blendWeight: weight.factor}
                result.blend.add(#move left)
                result.blend.add(#move right)
                return #move result
            }

            return representativeSignal(left, right)
        }

        if left.texture.isEmpty() and right.texture.isEmpty()
        {
            if kind == "MaterialExpressionAdd"
            {
                left.factor += right.factor
            }
            else
            {
                left.factor -= right.factor
            }

            return #move left
        }

        if not multiply and (left.texture.isEmpty() or right.texture.isEmpty())
        {
            if kind == "MaterialExpressionSubtract"
            {
                applySurfaceOperation(ref right, .Multiply, {-1, -1, -1, -1})
            }

            if left.texture.isEmpty()
            {
                swap(ref left, ref right)
            }

            applySurfaceOperation(ref left, .Add, right.factor)
            return #move left
        }

        return representativeSignal(left, right)
    }

    return {}
}

private func readOperand(package: *const Package, bytes: [..] const u8, defaultValue: f32, parameters: *MaterialParameters, depth: u32, steps: *u32)->SurfaceValue fail
{
    if bytes.count < 4 or not Math.readLittleEndian!{s32}(bytes, 0)
    {
        return uniform(defaultValue)
    }

    return try readSignal(package, bytes, parameters, depth, steps)
}

func readTextureObject(package: *const Package, object: ObjectExport, parameters: *const MaterialParameters)->SurfaceValue fail
{
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    var name, texture: String
    while try package.readProperty(ref reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "Texture": texture = package.importPath(try value.number!{s32}())
        case "ParameterName": name = String.toLower(try package.readNumberedName(ref value), .Unicode)
        default: break
        }
    }

    if let override = findParameter(parameters.samples.toSlice(), name)
    {
        return override.value
    }

    return {texture: texture, present: isContentReference(texture)}
}

// Resolve the parameter identity and its saved default from the collection asset.
func readMaterialCollectionDefault(mounts: *ProjectMounts, package: *const Package, object: ObjectExport)->MaterialCollectionParameter fail
{
    let path = package.importPath(try package.objectReference(object, "Collection"))
    if not isContentReference(path)
    {
        return {}
    }
    var parameter = Archive{bytes: try landscapeExpressionProperty(package, object, "ParameterName")}
    if parameter.bytes.count != 8
    {
        return {}
    }
    let name = try package.readNumberedName(ref parameter)
    let collection = try loadMountedAsset(mounts, path)
    for item in collection.exports where collection.className(item) == "MaterialParameterCollection"
    {
        for field in ["ScalarParameters", "VectorParameters"]
        {
            var reader = Archive{bytes: try landscapeExpressionProperty(ref collection, item, field)}
            if not reader.bytes.count
            {
                continue
            }
            for _ in (try collection.beginStructArray(ref reader))
            {
                var property: Property
                var match = false
                var value: [..] const u8 = []
                while try collection.readProperty(ref reader, ref property)
                {
                    switch collection.name(property.nameIndex)
                    {
                    case "ParameterName":
                        var candidate = Archive{bytes: property.data}
                        match = (try collection.readNumberedName(ref candidate)) == name
                    case "DefaultValue": value = property.data
                    default: break
                    }
                }
                if match
                {
                    var data = Archive{bytes: value}
                    if field == "ScalarParameters" and value.count == 4
                    {
                        let scalar = try finiteFloat(ref data)
                        return {materialCollectionKey(path, name), {scalar, scalar, scalar, scalar}, 1}
                    }
                    if field == "VectorParameters" and value.count == 16
                    {
                        return {materialCollectionKey(path, name),
                                {try finiteFloat(ref data), try finiteFloat(ref data), try finiteFloat(ref data), try finiteFloat(ref data)}, 4}
                    }
                }
            }
        }
        break
    }
    return {}
}

// Recover the default UV0, red-channel height function as a derived normal map. Custom UV,
// sample offsets or channel selection require evaluating the original graph instead.
private func readHeightMapNormal(package: *const Package, bytes: [..] const u8, parameters: *MaterialParameters,
                                 depth: u32, steps: *u32)->SurfaceValue fail
{
    var inputs: [5] [..] const u8 = [[], [], [], [], []]
    try readFunctionInputs(package, bytes, inputs, ["Height Map", "Normal Map Intensity",
                                                  "Height Map UV Offset", "Coordinates", "Height Map Channel Selector"])
    for input in inputs[2 to] where input.count >= 4 and Math.readLittleEndian!{s32}(input, 0) != 0
    {
        return {}
    }

    let texture = landscapeExpression(package, inputs[0])
    if not texture
    {
        return {}
    }

    let object = package.exports[texture - 1]
    let kind = package.className(object)
    if kind != "MaterialExpressionTextureObject" and kind != "MaterialExpressionTextureObjectParameter"
    {
        return {}
    }

    var result = try readTextureObject(package, object, parameters)
    let strength = try readOperand(package, inputs[1], 1, parameters, depth, steps)
    if not result.present or not strength.present or not strength.texture.isEmpty() or strength.vertexColor or strength.approximate
    {
        return {}
    }

    result.factor.x = Math.max(0, strength.factor.x)
    result.heightNormal = true
    result.approximate  = true
    return #move result
}

private func readFunctionSignal(package: *const Package, functionRef: s32, bytes: [..] const u8, output: u32, parameters: *MaterialParameters, depth: u32, steps: *u32)->SurfaceValue fail
{
    let path = package.importPath(functionRef)
    if path == InterchangePhong and output == 0 and bytes.count
    {
        // Base color can retain the connected diffuse input when the Interchange function is missing.
        // The Phong conversion still has to evaluate the other inputs for a faithful result.
        var inputs: [1] [..] const u8 = [[]]
        try readFunctionInputs(package, bytes, inputs, ["DiffuseColor"])
        var diffuse = try readSignal(package, inputs[0], parameters, depth, steps)
        diffuse.approximate = true
        return #move diffuse
    }

    if not Utf8.startsWith(path, "/Engine/Functions/") or not bytes.count
    {
        return {}
    }

    let name = Path.fileName(path) orelse ""
    if name == "NormalFromHeightmap" and output == 0
    {
        return try readHeightMapNormal(package, bytes, parameters, depth, steps)
    }

    switch name
    {
    case "FlattenNormal", "CheapContrast_RGB", "CheapContrast", "BreakOutFloat3Components",
         "HeightLerp", "BlendAngleCorrectedNormals", "Blend_Overlay":
        break

    default: return {}
    }

    var inputs: [2] [..] const u8 = [[], []]
    try readFunctionInputs(package, bytes, inputs)
    var base = try readSignal(package, inputs[0], parameters, depth, steps)
    if name == "BreakOutFloat3Components"
    {
        if output >= 3
        {
            return {}
        }

        return surfaceChannel(base, output)
    }

    if output != 0
    {
        return {}
    }

    if name == "HeightLerp" or name == "BlendAngleCorrectedNormals" or name == "Blend_Overlay"
    {
        let detail = try readSignal(package, inputs[1], parameters, depth, steps)
        return representativeSignal(base, detail)
    }

    if not base.present
    {
        return {}
    }

    let amount = try readOperand(package, inputs[1], 0, parameters, depth, steps)
    if not amount.present or not amount.texture.isEmpty()
    {
        base.approximate = true
        return #move base
    }

    if name == "FlattenNormal"
    {
        if base.texture.isEmpty() or base.flatten != 0
        {
            base.approximate = true
        }
        else
        {
            base.flatten = amount.factor.x
        }
    }
    else
    {
        let scale = 1 + 2 * amount.factor.x
        let bias  = -amount.factor.x
        applySurfaceOperation(ref base, .Multiply, {scale, scale, scale, scale})
        applySurfaceOperation(ref base, .Add, {bias, bias, bias, bias})
        applySurfaceOperation(ref base, .Clamp, {0, 1, 0, 0})
    }

    return #move base
}

func readFunctionInputs(package: *const Package, bytes: [..] const u8, inputs: [..] [..] const u8,
                                names: [..] const string = []) fail
{
    var reader = Archive{bytes: bytes}
    let count  = try package.beginStructArray(ref reader)
    for i in count
    {
        var property: Property
        while try package.readProperty(ref reader, ref property)
        {
            if package.name(property.nameIndex) != "Input"
            {
                continue
            }

            if not names.count
            {
                if i < inputs.count
                {
                    inputs[i] = property.data
                }
            }
            else if property.data.count >= 16
            {
                // A saved FExpressionInput has the expression and output index before the pin name.
                var pin = Archive{bytes: property.data, offset: 8}
                let name = try package.readNumberedName(ref pin)
                for wanted, index in names where name == wanted
                {
                    inputs[index] = property.data
                    break
                }
            }
        }
    }
}

private func representativeSignal(a, b: SurfaceValue)->SurfaceValue
{
    var result = a.present and (not a.texture.isEmpty() or not b.present or b.texture.isEmpty()) ? a : b
    result.approximate = true
    result.vertexColor = false
    return #move result
}

private func surfaceChannel(value: #move SurfaceValue, channel: u32)->SurfaceValue
{
    if value.texture.isEmpty() and value.present
    {
        let factors = [value.factor.x, value.factor.y, value.factor.z, value.factor.w]
        value.factor = uniform(factors[channel]).factor
    }

    if not value.singleChannel
    {
        value.channel       = channel
        value.singleChannel = true
    }

    return #move value
}

private func applySurfaceOperation(value: *SurfaceValue, kind: SurfaceOperator, amount: Vector4)
{
    if not value.present
    {
        return
    }

    if value.vertexColor and kind != .Multiply
    {
        value.vertexColor = false
        value.approximate = true
    }

    if value.texture.isEmpty()
    {
        value.factor = surfaceOperation(value.factor, {kind, amount})
        return
    }

    if kind == .Multiply
    {
        value.factor *= amount
        return
    }

    if value.factor.x != 1 or value.factor.y != 1 or value.factor.z != 1 or value.factor.w != 1
    {
        value.operations.add({.Multiply, value.factor})
        value.factor = {1, 1, 1, 1}
    }

    value.operations.add({kind, amount})
}

func surfaceOperation(value: Vector4, operation: SurfaceOperation)->Vector4
{
    let p = operation.amount
    switch operation.kind
    {
    case .Multiply: return value * p
    case .Add:      return value + p

    case .Power: return {Math.pow(Math.max(value.x, 1e-8), p.x), Math.pow(Math.max(value.y, 1e-8), p.y),
                         Math.pow(Math.max(value.z, 1e-8), p.z), Math.pow(Math.max(value.w, 1e-8), p.w)}

    case .Clamp: return {Math.clamp(value.x, p.x, p.y), Math.clamp(value.y, p.x, p.y),
                         Math.clamp(value.z, p.x, p.y), Math.clamp(value.w, p.x, p.y)}
    }
}

private func readTextureCoordinates(package: *const Package, bytes: [..] const u8, parameters: *MaterialParameters, result: *SurfaceValue, depth: u32, steps: *u32)->bool fail
{
    if bytes.count < 4 or depth >= 32 or deref steps >= 1024
    {
        return false
    }

    let index = Math.readLittleEndian!{s32}(bytes, 0)
    if index <= 0 or cast(u64, index) > package.exports.count
    {
        return false
    }

    deref steps += 1
    let item     = package.exports[cast(u64, index - 1)]
    let kind     = package.className(item)
    let multiply = kind == "MaterialExpressionMultiply"
    let divide   = kind == "MaterialExpressionDivide"
    let subtract = kind == "MaterialExpressionSubtract"
    let reroute  = kind == "MaterialExpressionReroute" or
                   kind == "MaterialExpressionNamedRerouteDeclaration" or
                   kind == "MaterialExpressionNamedRerouteUsage"
    if not multiply and
       not divide and
       not subtract and
       not reroute and
       kind != "MaterialExpressionAdd" and
       kind != "MaterialExpressionTextureCoordinate" and
       kind != "MaterialExpressionMaterialFunctionCall"
    {
        return false
    }

    var source = try package.objectData(item)
    try package.beginObjectProperties(ref source)
    var a, b, input, functionInputs: [..] const u8 = []
    var functionRef: s32
    var constantA = 0_f32
    var constantB = multiply or divide ? 1_f32 : 0_f32
    var exact     = true
    var property  = Property{}
    while try package.readProperty(ref source, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "CoordinateIndex":        result.coordinate = try value.count(63)
        case "UTiling":                result.transform.scale.x = try finiteFloat(ref value)
        case "VTiling":                result.transform.scale.y = try finiteFloat(ref value)
        case "UnMirrorU", "UnMirrorV": exact = exact and not property.truth
        case "MaterialFunction":       functionRef = try value.number!{s32}()
        case "FunctionInputs":         functionInputs = property.data
        case "Input", "Declaration":   input = property.data
        case "A":                      a = property.data
        case "B":                      b = property.data
        case "ConstA":                 constantA = try finiteFloat(ref value)
        case "ConstB":                 constantB = try finiteFloat(ref value)
        default:                       break
        }
    }

    if kind == "MaterialExpressionTextureCoordinate"
    {
        return exact
    }

    if reroute
    {
        return try readTextureCoordinates(package, input, parameters, result, depth + 1, steps)
    }

    if kind == "MaterialExpressionMaterialFunctionCall"
    {
        let path = package.importPath(functionRef)
        if not Utf8.startsWith(path, "/Engine/Functions/") or
           Path.fileName(path) != "CustomRotator" or
           not functionInputs.count or
           bytes.count < 8 or
           Math.readLittleEndian!{u32}(bytes, 4) != 0
        {
            return false
        }

        var inputs: [3] [..] const u8 = [[], [], []]
        try readFunctionInputs(package, functionInputs, inputs)

        // The engine function takes UVs, the center of rotation, then the angle in turns.
        let center = try readOperand(package, inputs[1], 0.5, parameters, depth + 1, steps)
        let angle  = try readOperand(package, inputs[2], 0, parameters, depth + 1, steps)
        if not center.present or
           center.approximate or
           not center.texture.isEmpty() or
           not angle.present or
           angle.approximate or
           not angle.texture.isEmpty() or
           not Math.isFinite(angle.factor.x)
        {
            return false
        }

        if inputs[0].count >= 4 and
           Math.readLittleEndian!{s32}(inputs[0], 0) != 0 and
           not (try readTextureCoordinates(package, inputs[0], parameters, result, depth + 1, steps))
        {
            return false
        }

        rotateTextureCoordinates(ref result.transform, {center.factor.x, center.factor.y}, angle.factor.x)
        return true
    }

    let right = try readOperand(package, b, constantB, parameters, depth + 1, steps)
    if right.present and
       right.texture.isEmpty() and
       (try readTextureCoordinates(package, a, parameters, result, depth + 1, steps))
    {
        var value = Vector2{right.factor.x, right.factor.y}
        if divide
        {
            if Math.abs(value.x) < 1e-5 or Math.abs(value.y) < 1e-5
            {
                return false
            }

            value = {1 / value.x, 1 / value.y}
        }

        if multiply or divide
        {
            if result.transform.rotation.radians != 0 and value.x != value.y
            {
                return false
            }

            result.transform.scale  *= value
            result.transform.offset *= value
        }
        else
        {
            result.transform.offset += subtract ? -value : value
        }

        return true
    }

    if divide
    {
        return false
    }

    let left = try readOperand(package, a, constantA, parameters, depth + 1, steps)
    if left.present and
       left.texture.isEmpty() and
       (try readTextureCoordinates(package, b, parameters, result, depth + 1, steps))
    {
        let value = Vector2{left.factor.x, left.factor.y}
        if multiply
        {
            if result.transform.rotation.radians != 0 and value.x != value.y
            {
                return false
            }

            result.transform.scale  *= value
            result.transform.offset *= value
        }
        else if subtract
        {
            result.transform.scale  = -result.transform.scale
            result.transform.offset = value - result.transform.offset
        }
        else
        {
            result.transform.offset += value
        }

        return true
    }

    return false
}

func rotateTextureCoordinates(transform: *Prism.TextureTransform, center: Vector2, turns: f32)
{
    let rotation    = Angle.fromRadians(Math.fract(turns) * 2 * Math.ConstF32.Pi)
    let aboutOrigin = Prism.TextureTransform{rotation: rotation}
    transform.offset   = center + aboutOrigin.apply(transform.offset - center)
    transform.rotation = transform.rotation + rotation
}

// Recover the saved inputs to stock Interchange templates when the engine plugin is absent.
private func interchangeSurface(path: string, parameters: *const MaterialParameters, settings: *SurfaceSettings, result: *SurfaceSource)->bool
{
    if path == "/InterchangeAssets/Materials/PhongSurfaceMaterial"
    {
        if let diffuse = findParameter(parameters.colors.toSlice(), "diffusecolor")
        {
            result.values[cast(u32, SurfaceInput.BaseColor)] = diffuse.value
            result.approximate = true
            if let specular = findParameter(parameters.colors.toSlice(), "specularcolor")
            {
                if let shininess = findParameter(parameters.scalars.toSlice(), "shininess")
                {
                    let color = specular.value.factor
                    result.phong = {{color.x, color.y, color.z}, Math.max(shininess.value.factor.x, 0), true}
                }
            }

            return true
        }

        return false
    }

    const Prefix = "/Interchange/gltf/MaterialInstances/"
    if not Utf8.startsWith(path, Prefix)
    {
        return false
    }

    let name = path[Prefix.count to]
    var mode: Prism.AlphaMode
    var twoSided = false
    switch name
    {
    case "MI_Default_Opaque", "MI_Default_Opaque_DS":
        mode = .Opaque
        twoSided = name == "MI_Default_Opaque_DS"
    case "MI_Default_Mask", "MI_Default_Mask_DS":
        mode = .Mask
        twoSided = name == "MI_Default_Mask_DS"
    case "MI_Default_Blend", "MI_Default_Blend_DS":
        mode = .Blend
        twoSided = name == "MI_Default_Blend_DS"
    default:
        return false
    }

    if not settings.known.has(.Blend)
    {
        settings.alphaMode = mode
    }

    if not settings.known.has(.TwoSided)
    {
        settings.doubleSided = twoSided
    }

    if not settings.known.has(.Cutoff)
    {
        settings.cutoff = 0.5
        if let cutoff = findParameter(parameters.scalars.toSlice(), "alphacutoff")
        {
            settings.cutoff = Math.saturate(cutoff.value.factor.x)
        }
    }

    let inputs = [SurfaceInput.BaseColor, .Normal, .Occlusion, .Roughness, .Metallic, .Emissive]
    let textures = ["basecolortexture", "normaltexture", "occlusiontexture",
                    "metallicroughnesstexture", "metallicroughnesstexture", "emissivetexture"]
    let factors = ["basecolorfactor", "normalscale", "occlusionstrength",
                   "roughnessfactor", "metallicfactor", "emissivefactor"]
    for input, index in inputs
    {
        let value = ref result.values[cast(u32, input)]
        if let sample = findParameter(parameters.samples.toSlice(), textures[index])
        {
            deref value = sample.value
        }

        if let factor = findParameter(parameters.scalars.toSlice(), factors[index])
        {
            value.factor = factor.value.factor
            value.present = true
        }
        else if let factor = findParameter(parameters.colors.toSlice(), factors[index])
        {
            value.factor = factor.value.factor
            value.present = true
        }

        // The glTF defaults for scalar metallic and roughness are both one.
        if input == .Roughness or input == .Metallic
        {
            value.present = true
            value.channel = input == .Roughness ? 1 : 2
            value.singleChannel = true
        }
    }

    // Only the serialized overrides and documented core glTF inputs are covered.
    result.approximate = true
    return true
}

private func fallbackSurface(parameters: *const MaterialParameters)->SurfaceSource
{
    var result: SurfaceSource
    result.approximate = true
    for slot in SurfaceInputCount
    {
        var best = 0_u32
        for ref parameter in parameters.samples
        {
            let weight = parameter.normalSample ?
                         (slot == cast(u32, SurfaceInput.Normal) ? 90_u32 : 0_u32) :
                         samplePriority(cast(u32, slot), normalized(parameter.name), parameter.value.texture)
            if weight > best
            {
                best = weight
                result.values[slot] = parameter.value
            }
        }
    }

    let packed = ref result.values[cast(u32, SurfaceInput.Packed)]
    if packed.present
    {
        let rmo   = Utf8.endsWith(String.toLower(packed.texture, .Unicode), "_rmo")
        let slots = [SurfaceInput.Occlusion, SurfaceInput.Roughness, SurfaceInput.Metallic]
        for slot, i in slots
        {
            let value = ref result.values[cast(u32, slot)]
            if not value.present
            {
                deref value   = deref packed
                value.channel = cast(u32, rmo ? (i + 2) % 3 : i)
            }
        }
    }

    for ref entry in parameters.scalars
    {
        let name = normalized(entry.name)
        switch name.toString()
        {
        case "metallic", "metalic", "metalness":
            if not result.values[cast(u32, SurfaceInput.Packed)].present
            {
                result.values[cast(u32, SurfaceInput.Metallic)] = entry.value
            }

        case "roughness":
            if not result.values[cast(u32, SurfaceInput.Packed)].present
            {
                result.values[cast(u32, SurfaceInput.Roughness)] = entry.value
            }

        default:
            break
        }
    }

    if not result.values[cast(u32, SurfaceInput.BaseColor)].present
    {
        for ref entry in parameters.colors
        {
            let name = normalized(entry.name)
            if name == "basecolor" or name == "surfacecolor" or name == "tint" or name == "color"
            {
                result.values[cast(u32, SurfaceInput.BaseColor)] = entry.value
                break
            }
        }
    }

    return #move result
}

private func samplePriority(slot: u32, name, path: string)->u32
{
    if not isContentReference(path)
    {
        return 0
    }

    let texture = String.toLower(path, .Unicode)
    let detail  = Utf8.contains(name, "micro") or Utf8.contains(name, "detail") or Utf8.contains(name, "layer2")
    switch slot
    {
    case cast(u32, SurfaceInput.BaseColor):
        if name == "basetexture" or
           name == "basecolor" or
           name == "basecolortexture" or
           name == "albedo" or
           name == "diffuse" or
           name == "diffusecolor" or
           name == "diffusetexture" or
           name == "diffusecolortexture"
        {
            return 100
        }

        if not detail and (Utf8.contains(name, "albedo") or Utf8.contains(name, "basecolor"))
        {
            return 75
        }

        if not detail and
           (Utf8.endsWith(texture, "_bc") or
            Utf8.endsWith(texture, "_b") or
            Utf8.endsWith(texture, "_d") or
            Utf8.endsWith(texture, "_diff") or
            Utf8.endsWith(texture, "_diffuse") or
            Utf8.endsWith(texture, "_albedo"))
        {
            return 30
        }

    case cast(u32, SurfaceInput.Normal):
        if not detail and Utf8.contains(name, "normal")
        {
            return 100
        }

        if not detail and (Utf8.endsWith(texture, "_n") or Utf8.endsWith(texture, "_normal"))
        {
            return 40
        }

    case cast(u32, SurfaceInput.Packed):
        if name == "ormtexture" or name == "orm"
        {
            return 100
        }

        if not detail and (Utf8.endsWith(texture, "_orm") or Utf8.endsWith(texture, "_rmo"))
        {
            return 70
        }

    case cast(u32, SurfaceInput.Roughness):
        if name == "roughnesstexture" or name == "roughnessmap" or name == "roughness"
        {
            return 100
        }

    case cast(u32, SurfaceInput.Metallic):
        if name == "metallictexture" or name == "metallicmap" or name == "metallic"
        {
            return 100
        }

    case cast(u32, SurfaceInput.Occlusion):
        if name == "ambientocclusion" or name == "aotexture" or name == "occlusiontexture"
        {
            return 100
        }

    case cast(u32, SurfaceInput.Emissive):
        if name == "emissive" or name == "emissivetexture" or name == "emissiontexture"
        {
            return 100
        }

        if not detail and Utf8.endsWith(texture, "_e")
        {
            return 30
        }

    case cast(u32, SurfaceInput.Opacity):
        if name == "opacitymask" or name == "opacitytexture" or name == "alphamap"
        {
            return 100
        }

    default:
        break
    }

    return 0
}

func findParameter(list: [..] const Parameter, name: string)->maybe *const Parameter
{
    for ref parameter in list where parameter.name == name
    {
        return parameter
    }

    return null
}

private func normalized(name: string)->String
{
    var result: String
    for byte in cast([..] const u8, name)
    {
        if byte >= 'A'_u8 and byte <= 'Z'_u8
        {
            result += byte + ('a'_u8 - 'A'_u8)
        }
        else if (byte >= 'a'_u8 and byte <= 'z'_u8) or (byte >= '0'_u8 and byte <= '9'_u8)
        {
            result += byte
        }
    }

    return #move result
}

private func uniform(value: f32)->SurfaceValue => {factor: {value, value, value, value}, present: true}

func finiteFloat(reader: *Archive)->f32 fail
{
    let value = try reader.float32()
    if not Math.isFinite(value)
    {
        fail InvalidFormatError{"Non-finite Unreal material parameter."}
    }

    return value
}

private func linearColor(reader: *Archive)->Vector4 fail
{
    return {try finiteFloat(reader), try finiteFloat(reader), try finiteFloat(reader), try finiteFloat(reader)}
}
