#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

enum LightComponentKind
{
    None
    Directional
    Point
    Spot
    Rect
}

enum LightUnits
{
    Unitless
    Candelas
    Lumens
    Nits
    Exposure
}

// FortniteMainBranchObjectVersion::RectLightFixedEVUnitConversion, which ends a product that Unreal keeps for older files.
private const RectLightExposureFixed = 203

struct LightSource
{
    component:       Component
    light:           Prism.Light
    units:           LightUnits
    legacyExposure:  bool     // Unreal multiplies the intensity of this rectangle by its exposure value.
    usesTemperature: bool
    temperature:     f32 = 6500     // Kelvins.
    atmosphereSun:   bool
    atmosphereIndex: u32
    bakedGuid:       Guid128
}

struct SkyAppearance
{
    present:   bool
    luminance: Vector3 = Vector3.One
}

impl SkyAppearance
{
    mtd const apply(settings: *Prism.RenderSettings)
    {
        if .present
        {
            // The atmospheric sky is drawn independently of the SkyLight capture multiplier.
            settings.environmentBackgroundIntensity = 1
            settings.environmentBackgroundTint = .luminance
        }
    }
}

struct ColorGrade
{
    lut:       Prism.ColorLut
    intensity: f32
    filmCurve: Vector3
    look:      PostProcessLook
}

impl ColorGrade
{
    mtd const apply(settings: *Prism.RenderSettings)
    {
        if .filmCurve.x > 0
        {
            settings.autoExposure.filmCurve = .filmCurve
            // Unreal weighs all pixels of its meter alike, and exposes their average as 18% gray.
            settings.autoExposure.meterFocus    = 0
            settings.autoExposure.middleGray    = 0.18
            settings.autoExposure.localStrength = 0
            settings.autoExposure.localContrast = .look.localContrast
        }
        if .look.written & .Saturation
        {
            settings.autoExposure.saturation *= .look.saturation
        }
        // The look of Unreal has three ranges of luminance. The main correction of Prism takes the
        // middle one, and its shadow correction the darkest.
        let meter = ref settings.autoExposure
        let white = whiteBalance(.look.temperature, .look.tint)
        let gain  = meter.colorGain
        let power = meter.colorPower
        if .look.written & ShadowLook
        {
            let dark = gradeRange(white, .look.contrast * .look.shadowContrast, .look.gamma * .look.shadowGamma, .look.gain * .look.shadowGain)
            meter.shadowPower = power * dark.power
            meter.shadowGain  = gain * dark.gain
            meter.shadowRange = .look.shadowsMax
            meter.shadowSaturation *= .look.shadowSaturation
        }
        if .look.written & MainLook
        {
            let middle = gradeRange(white, .look.contrast * .look.middleContrast, .look.gamma * .look.middleGamma, .look.gain * .look.middleGain)
            meter.colorPower = power * middle.power
            meter.colorGain  = gain * middle.gain
        }

        // Every view of an Unreal level has the bloom and the vignette of its defaults.
        let hasLevel = .filmCurve.x > 0
        if hasLevel or .look.written & .Bloom
        {
            settings.bloom = {intensity: .look.bloom * BloomShare, adds: true, lobes: BloomLobes}
        }
        if hasLevel or .look.written & .Vignette
        {
            // Unreal darkens a corner by the fourth power of a cosine whose squared tangent is twice the squared intensity.
            settings.vignetteStops = 2 * Math.log2(1 + 2 * .look.vignette * .look.vignette)
        }
    }

    // Writes the settings of a volume or a camera over this grade.
    mtd layer(look: PostProcessLook, film: FilmCurveOverride)
    {
        .look.blend(look)
        var curve = [.filmCurve.x, .filmCurve.y, .filmCurve.z]
        for i in curve.count where film.written[i]
        {
            curve[i] += (film.values[i] - curve[i]) * film.weight
        }

        .filmCurve = supportedFilmCurve(curve)
    }

    // Returns the color correction that gives this grade to a view which already applies `shared`.
    mtd const relativeTo(shared: Prism.AutoExposure)->Prism.AutoExposure
    {
        var settings: Prism.RenderSettings
        .apply(ref settings)
        var result = settings.autoExposure
        result.colorGain        /= shared.colorGain
        result.colorPower       /= shared.colorPower
        result.shadowGain       /= shared.colorGain
        result.shadowPower      /= shared.colorPower
        result.saturation       /= Math.max(shared.saturation, 1e-3)
        result.shadowSaturation /= Math.max(shared.shadowSaturation, 1e-3)
        return result
    }
}

#[Swag.EnumFlags]
enum LookField: u32
{
    None             = 0
    Temperature      = 1 << 0
    Tint             = 1 << 1
    Saturation       = 1 << 2
    Gain             = 1 << 3
    Gamma            = 1 << 4
    Contrast         = 1 << 5
    MiddleGain       = 1 << 6
    MiddleGamma      = 1 << 7
    MiddleContrast   = 1 << 8
    ShadowGain       = 1 << 9
    ShadowGamma      = 1 << 10
    ShadowContrast   = 1 << 11
    ShadowSaturation = 1 << 12
    ShadowsMax       = 1 << 13
    Bloom            = 1 << 14
    Vignette         = 1 << 15
    LocalShadows     = 1 << 16
    LocalHighlights  = 1 << 17
    LocalDetail      = 1 << 18
}

// The properties that the main correction of Prism takes, and those of its shadow correction.
private const MainLook   = LookField.Temperature | LookField.Tint | LookField.Gain | LookField.Gamma | LookField.Contrast |
                           LookField.MiddleGain | LookField.MiddleGamma | LookField.MiddleContrast
private const ShadowLook = LookField.ShadowGain | LookField.ShadowGamma | LookField.ShadowContrast | LookField.ShadowSaturation

struct PostProcessLook
{
    written:     LookField
    saturation:  f32 = 1
    gain:        Vector3 = Vector3.One
    gamma:       Vector3 = Vector3.One
    contrast:    Vector3 = Vector3.One
    temperature: f32     = 6500
    tint:        f32
    middleGain:     Vector3 = Vector3.One
    middleGamma:    Vector3 = Vector3.One
    middleContrast: Vector3 = Vector3.One
    shadowGain:     Vector3 = Vector3.One
    shadowGamma:    Vector3 = Vector3.One
    shadowContrast: Vector3 = Vector3.One
    shadowSaturation: f32 = 1
    shadowsMax:  f32 = 0.09
    bloom:       f32 = 0.675
    vignette:    f32 = 0.4
    localContrast: Vector3 = Vector3.One     // Contrast of the shadows, of the highlights and of the details.
    weight:      f32
    priority:    f32
    order:       u64
}

private impl PostProcessLook
{
    mtd blend(source: PostProcessLook)
    {
        // A volume can keep a value that it does not apply. Only the overridden ones change the picture.
        let w     = source.weight
        let flags = source.written
        .written |= flags
        if flags & .Temperature { .temperature += (source.temperature - .temperature) * w }
        if flags & .Tint { .tint += (source.tint - .tint) * w }
        if flags & .Saturation { .saturation += (source.saturation - .saturation) * w }
        if flags & .Gain { .gain += (source.gain - .gain) * w }
        if flags & .Gamma { .gamma += (source.gamma - .gamma) * w }
        if flags & .Contrast { .contrast += (source.contrast - .contrast) * w }
        if flags & .MiddleGain { .middleGain += (source.middleGain - .middleGain) * w }
        if flags & .MiddleGamma { .middleGamma += (source.middleGamma - .middleGamma) * w }
        if flags & .MiddleContrast { .middleContrast += (source.middleContrast - .middleContrast) * w }
        if flags & .ShadowGain { .shadowGain += (source.shadowGain - .shadowGain) * w }
        if flags & .ShadowGamma { .shadowGamma += (source.shadowGamma - .shadowGamma) * w }
        if flags & .ShadowContrast { .shadowContrast += (source.shadowContrast - .shadowContrast) * w }
        if flags & .ShadowSaturation { .shadowSaturation += (source.shadowSaturation - .shadowSaturation) * w }
        if flags & .ShadowsMax { .shadowsMax += (source.shadowsMax - .shadowsMax) * w }
        if flags & .Bloom { .bloom += (source.bloom - .bloom) * w }
        if flags & .Vignette { .vignette += (source.vignette - .vignette) * w }
        if flags & .LocalShadows { .localContrast.x += (source.localContrast.x - .localContrast.x) * w }
        if flags & .LocalHighlights { .localContrast.y += (source.localContrast.y - .localContrast.y) * w }
        if flags & .LocalDetail { .localContrast.z += (source.localContrast.z - .localContrast.z) * w }
    }
}

private func reciprocalGamma(gamma: Vector3)->Vector3 =>
    {1 / Math.max(gamma.x, 0.01), 1 / Math.max(gamma.y, 0.01), 1 / Math.max(gamma.z, 0.01)}

// Unreal turns its contrast around 18% gray, before the gamma and the gain. Prism has no pivot: the gain takes it,
// with the white balance, which comes first.
private func gradeRange(white, contrast, gamma, gain: Vector3)->struct {power, gain: Vector3}
{
    const Pivot = 0.18_f32
    let inverse = reciprocalGamma(gamma)
    let pivot   = Vector3{Math.pow(Pivot, (1 - contrast.x) * inverse.x), Math.pow(Pivot, (1 - contrast.y) * inverse.y),
                          Math.pow(Pivot, (1 - contrast.z) * inverse.z)}
    let power   = contrast * inverse
    let balance = Vector3{Math.pow(white.x, power.x), Math.pow(white.y, power.y), Math.pow(white.z, power.z)}
    return {power, gain * pivot * balance}
}

// Returns the gains that turn a light of `temperature` kelvins and `tint` into the white of sRGB, as the white balance of
// Unreal does: the daylight locus, or the Planckian one below 4000 K, moved along the isotherm by the tint, then the
// Bradford adaptation to D65. Prism scales each channel alone, so what the adaptation leaks from one to another
// counts for a gray.
func whiteBalance(temperature, tint: f32)->Vector3
{
    let t      = temperature
    let square = t * t
    var u      = (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * square) / (1 + 8.42420235e-4 * t + 7.08145163e-7 * square)
    var v      = (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * square) / (1 - 2.89741816e-5 * t + 1.61456053e-7 * square)
    let locus  = chromaticity(u, v)
    let du     = (-1.13758118e9 - 1.91615621e6 * t - 1.53177 * square) / Math.pow(1.41213984e6 + 1189.62 * t + square, 2)
    let dv     = (1.97471536e9 - 705674.0 * t - 308.607 * square) / Math.pow(6.19363586e6 - 179.456 * t + square, 2)
    let length = Math.sqrt(du * du + dv * dv)
    u += dv / length * tint * 0.05
    v -= du / length * tint * 0.05
    var white = chromaticity(u, v)
    if t >= 4000
    {
        // The constant of Planck changed since the daylight locus was measured.
        let inverse = 1.438_f32 / (1.4388 * t)
        let x       = 1 / inverse <= 7000 ?
                      0.244063 + (99.11 + (2.9678e6 - 4.6070e9 * inverse) * inverse) * inverse :
                      0.237040 + (247.48 + (1.9018e6 - 2.0064e9 * inverse) * inverse) * inverse
        white += Vector2{x, -3 * x * x + 2.87 * x - 0.275} - locus
    }

    let source = coneResponse(white)
    let target = coneResponse({0.3127, 0.3290})
    let gray   = coneResponse({0.3127, 0.3290}) * target / source
    let x      = 0.9869929 * gray.x - 0.1470543 * gray.y + 0.1599627 * gray.z
    let y      = 0.4323053 * gray.x + 0.5183603 * gray.y + 0.0492912 * gray.z
    let z      = -0.0085287 * gray.x + 0.0400428 * gray.y + 0.9684867 * gray.z
    return {Math.max(0, 3.2404542 * x - 1.5371385 * y - 0.4985314 * z),
            Math.max(0, -0.9692660 * x + 1.8760108 * y + 0.0415560 * z),
            Math.max(0, 0.0556434 * x - 0.2040259 * y + 1.0572252 * z)}
}

// Returns the CIE 1931 chromaticity of a CIE 1960 one.
private func chromaticity(u, v: f32)->Vector2
{
    let scale = 1 / (2 * u - 8 * v + 4)
    return {3 * u * scale, 2 * v * scale}
}

// Returns the cone response of Bradford to a white of this chromaticity and a luminance of one.
private func coneResponse(white: Vector2)->Vector3
{
    let x = white.x / white.y
    let z = (1 - white.x - white.y) / white.y
    return {0.8951 * x + 0.2664 - 0.1614 * z, -0.7502 * x + 1.7135 + 0.0367 * z, 0.0389 * x - 0.0685 + 1.0296 * z}
}

// Share of the frame that the six blurs of Unreal add at an intensity of one: a sixth of the sum of their default tints.
private const BloomShare = 0.1325_f32

// The default blurs of Unreal. The radius of a size in percent is that of the window of the blur, 5.78 times its standard deviation, for a
// diameter scaled by four.
private const BloomLobes = [Prism.BloomLobe{0.00104, 0.3465}, Prism.BloomLobe{0.00346, 0.138}, Prism.BloomLobe{0.00692, 0.1176},
                            Prism.BloomLobe{0.0346, 0.066}, Prism.BloomLobe{0.1038, 0.066}, Prism.BloomLobe{0.2215, 0.061}]

private const DefaultDirectionalIntensity = 10_f32
private const DefaultFilmCurve = [0.88_f32, 0.55, 0.26]

struct FilmCurveOverride
{
    values:   [3] f32 = DefaultFilmCurve
    written:  [3] bool
    weight:   f32
    priority: f32
    order:    u64
}

struct PostProcessVolume
{
    meter:             Prism.AutoExposure
    priority:          f32
    manualExposure:    bool
    exposureMin:       bool
    exposureMax:       bool
    gradeIntensity:    f32
    gradeReference:    s32
    overridesGrade:    bool
    exposureBias:      bool
    film:              FilmCurveOverride
    look:              PostProcessLook
    bounded:           bool             // Whether the volume acts in its brush alone.
    bounds:            Prism.Bounds     // The brush, in the space of `node`.
    node:              u32
    blend:             f32              // Width of the transition around the brush, in meters.
}

// The look that a camera component writes over that of the level.
struct CameraLook
{
    node: u32     // Node of the camera in the scene.
    look: PostProcessLook
    film: FilmCurveOverride
}

// A sky light that belongs to data layers, kept until the level tells which of them it activates.
struct LayerSky
{
    intensity: f32
    cube:      Pixel.Image
    layers:    Array!{String}
}

struct LightingReader
{
    templates:        HashTable!{String, LightSource}
    skyIntensity:     f32     = -1
    skyLights:        u32
    layerSkies:       Array!{LayerSky}
    idleLayers:       Array!{String}     // Data layers of the level that are not active when it starts.
    exposurePriority: f32     = -Swag.F32.Max
    extendedExposure: bool
    projectLook:      PostProcessLook               // Look of the project, under that of the volumes.
    gradePriority:    f32     = -Swag.F32.Max
    gradeReference:   s32
    gradeIntensity:   f32
    gradePackage:     String
    gradeAsset:       String
    filmOverrides:   Array!{FilmCurveOverride}
    lookOverrides:   Array!{PostProcessLook}
    cameraLooks:     Array!{CameraLook}
    localVolumes:     Array!{PostProcessVolume}     // The volumes that act in their brush alone, in the order of the level.
    sky:              SkyGradient
    atmosphere:       SkyAppearance
    bakedSky:         Pixel.Image     // The sky that the level shows.
    skyCube:          Pixel.Image     // The cubemap of the brightest sky light, which lights the level and stays unseen.
    hdriBackdrop:     bool
    atmosphereSuns:   [2] u32 = [Prism.NoLight, Prism.NoLight]
    bakedLights:      HashTable!{Guid128, u32}
}

// Use the same photometric conversion for the saved component and its keyframes.
func lightIntensity(source: *const LightSource, intensity: f32)->f32 fail
{
    var light = source.light
    light.intensity = intensity
    if light.kind != .Directional
    {
        switch source.units
        {
        case .Lumens:
            light.setPower(intensity)

        case .Exposure:
            // The exposure value is the luminance of one square meter, so a candela count whatever
            // the size of the light, and Unreal takes 1 cd/m2 at zero.
            light.intensity = Math.exp2(intensity)
            if source.legacyExposure
            {
                light.intensity *= Math.max(intensity, 0)
            }

        case .Nits:
            // Unreal turns the luminance of a round light into candelas through its whole area.
            if light.kind != .Rect
            {
                light.intensity *= light.area()
            }

        case .Unitless, .Candelas:
            // Unreal uses 625 unitless intensity units per candela for inverse-square lights.
            if source.units == .Unitless
            {
                light.intensity /= 625
            }
        }

        if light.kind == .Rect
        {
            if source.units == .Exposure or source.units == .Unitless or source.units == .Candelas
            {
                light.intensity /= light.area()
            }

            // The scene proxy of Unreal divides by half the area, in every unit.
            light.intensity *= 2
        }
    }

    if not Math.isFinite(light.intensity)
    {
        fail InvalidFormatError{"Invalid Unreal light intensity."}
    }

    return light.intensity
}

func linearLightIntensity(source: *const LightSource)->bool => source.light.kind == .Directional or source.units != .Exposure

// What a sky light says of its own cubemap. Editor packages omit the engine defaults.
private struct SkyCubeSource
{
    cubemap:        s32
    specified:      bool
    replacesGround: bool    = true
    ground:         Vector3
    color:          Vector3 = Vector3.One
    degrees:        f32
}

private impl SkyCubeSource
{
    mtd read(package: *const Package, object: ObjectExport) fail
    {
        var reader = try package.objectData(object)
        try package.beginObjectProperties(ref reader)
        var property: Property
        while try package.readProperty(ref reader, ref property)
        {
            var value = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "SourceType":              .specified = (try package.readNumberedName(ref value)) == "SLS_SpecifiedCubemap"
            case "Cubemap":                 .cubemap = try value.number!{s32}()
            case "SourceCubemapAngle":      .degrees = try lightFloat(property.data)
            case "bLowerHemisphereIsBlack": .replacesGround = property.truth
            case "LowerHemisphereColor":    .ground = try fogColor(property.data)
            case "LightColor":              .color = try lightColor(ref value)
            default: break
            }
        }
    }
}

private func lightColor(value: *Archive)->Vector3 fail
{
    let blue  = try value.number!{u8}()
    let green = try value.number!{u8}()
    let red   = try value.number!{u8}()
    let color = Pixel.Color{r: red, g: green, b: blue, a: 255}.toLinear()
    return {color.x, color.y, color.z}
}

// Returns a panorama that gives no light.
private func blackSky()->Pixel.Image
{
    var result = Pixel.Image.create(16, 8, .RGBF32)
    Slice.fill(Swag.makeSlice(cast([*] Vector3, result.pixels.storage()), 16 * 8), {})
    return #move result
}

// Returns the radiance of a texture cube as a longitude-latitude panorama of Prism.
private func readTextureCube(mounts: *ProjectMounts, package: *const Package, reference: s32)->Pixel.Image fail
{
    var source: Package
    var owner = package
    var index = cast(s64, reference) - 1
    if reference < 0
    {
        source = try loadMountedAsset(mounts, package.importPath(reference))
        owner = ref source
        let name = Path.fileNameWithoutExtension(source.path) orelse ""
        for object, i in source.exports where source.className(object) == "TextureCube" and
                                             source.name(object.nameIndex) == name
        {
            index = cast(s64, i)
            break
        }
    }

    if index < 0 or cast(u64, index) >= owner.exports.count or owner.className(owner.exports[cast(u64, index)]) != "TextureCube"
    {
        fail UnsupportedFormatError{"The sky does not refer to a local texture cube."}
    }

    var decoded = try readTexture(owner, owner.exports[cast(u64, index)], cube: true)
    if Prism.Environment.isCubeImage(decoded.image)
    {
        // The second and third axes of Unreal are the third and second of Prism.
        return try Prism.Environment.cubePanorama(decoded.image, {right: {1, 0, 0}, top: {0, 0, 1}, front: {0, 1, 0}})
    }

    if cast(s64, decoded.image.width) != cast(s64, decoded.image.height) * 2
    {
        fail UnsupportedFormatError{"The texture cube of a sky needs six faces or longitude-latitude source pixels."}
    }

    return decoded.image.pixelFormat == .RGBF32 ? #move decoded.image : decoded.image.convertedSamplesTo(.RGBF32)
}

func skyLightIntensity(package: *const Package, object: ObjectExport)->f32 fail
{
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var intensity = 1_f32
    var visible = true
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        switch package.name(property.nameIndex)
        {
        case "Intensity": intensity = try lightFloat(property.data)
        case "bVisible":  visible = property.truth
        default: break
        }
    }

    return visible ? Math.max(intensity, 0) : -1
}

func lightComponentKind(name: string)->LightComponentKind
{
    switch name
    {
    case "DirectionalLightComponent": return .Directional
    case "PointLightComponent":       return .Point
    case "SpotLightComponent":        return .Spot
    case "RectLightComponent":        return .Rect
    default: return .None
    }
}

impl LightingReader
{
    mtd readLight(mounts: *ProjectMounts, package: *const Package, object: ObjectExport, kind: LightComponentKind)->LightSource fail
    {
        var source = defaultLight(kind)
        // UE5's directional-light component enables atmosphere participation in its class
        // defaults. An instance saves the flag only when it overrides those defaults.
        source.atmosphereSun = kind == .Directional and package.version != 0
        if object.outer > 0 and cast(u64, object.outer) <= package.exports.count
        {
            let actor = package.exports[cast(u64, object.outer - 1)]
            let path  = package.importPath(actor.classIndex)
            if isContentReference(path)
            {
                let name = package.name(object.nameIndex)
                let key  = Format.toString("%#%", path, name)
                if let template = .templates.tryFind(key)
                {
                    source = template.value
                }
                else
                {
                    catch
                    {
                        let asset        = try loadMountedAsset(mounts, path)
                        let templateName = Format.toString("%_GEN_VARIABLE", name)
                        for item in asset.exports where asset.className(item) == package.className(object) and
                                                        asset.name(item.nameIndex) == templateName
                        {
                            try readLightProperties(ref asset, item, ref source)
                            try readComponent(ref asset, item, ref source.component)
                            source.component.parent = 0
                            break
                        }
                    }

                    .templates[key] = source
                }
            }
            else if package.name(object.nameIndex) == "LightComponent0"
            {
                // The light actors of Unreal turn their own component, and an editor package omits that rotation.
                switch package.className(actor)
                {
                case "SpotLight":        source.component.rotation = {-90, 0, 0}
                case "DirectionalLight": source.component.rotation = {-46, 0, 0}
                default: break
                }
            }
        }

        try readLightProperties(package, object, ref source)
        try readComponent(package, object, ref source.component)
        source.light.name = String.from(package.name(object.nameIndex))
        return #move source
    }

    // Reads the radiance that a sky light takes from its own cubemap instead of the sky of the level.
    // A light weaker than one that [[readSceneLighting]] has read changes nothing.
    mtd readSkyCube(mounts: *ProjectMounts, package: *const Package, object: ObjectExport) fail
    {
        let intensity = try skyLightIntensity(package, object)
        if intensity < 0 or (.skyLights and intensity <= .skyIntensity)
        {
            return
        }

        .skyCube = {}
        var source: SkyCubeSource
        try source.read(package, object)
        if not source.specified or not source.cubemap
        {
            return
        }

        // The level counts on this cubemap, never on a sky: when a project lacks it, as it does those of the engine, a
        // panorama of the outdoors in its place would flood the rooms that it fills. The light then gives nothing.
        defer #fail .skyCube = blackSky()

        var image  = try readTextureCube(mounts, package, source.cubemap)
        let width  = cast(u64, image.width)
        let height = cast(u64, image.height)
        let pixels = Swag.makeSlice(cast([*] Vector3, image.pixels.storage()), width * height)
        for ref color in pixels
        {
            deref color = {color.x * source.color.x, color.y * source.color.y, color.z * source.color.z}
        }

        // The bottom half comes first in memory.
        if source.replacesGround
        {
            Slice.fill(pixels[until width * (height / 2)], source.ground)
        }

        let turn = cast(s64, Math.round(source.degrees / 360 * cast(f32, image.width))) % cast(s64, width)
        if turn
        {
            let shift = cast(u64, turn < 0 ? turn + cast(s64, width) : turn)
            var saved: Array!{Vector3}
            saved.add(pixels)
            for ref color, index in pixels
            {
                let column = (index % width + shift) % width
                deref color = saved[index - index % width + column]
            }
        }

        .skyCube = #move image
    }

    mtd readHdriBackdrop(mounts: *ProjectMounts, package: *const Package, actor: ObjectExport) fail
    {
        if .bakedSky.isValid()
        {
            return
        }

        let reference = try package.objectReference(actor, "Cubemap")
        if not reference
        {
            return
        }

        var image     = try readTextureCube(mounts, package, reference)
        var intensity = 1_f32
        var reader = try package.objectData(actor)
        try package.beginObjectProperties(ref reader)
        var property: Property
        while try package.readProperty(ref reader, ref property)
        {
            if package.name(property.nameIndex) == "Intensity"
            {
                intensity = Math.max(0, try lightFloat(property.data))
            }
        }

        .bakedSky = #move image
        if intensity != 1
        {
            let pixels = Swag.makeSlice(cast([*] Vector3, .bakedSky.pixels.storage()), cast(u64, .bakedSky.width) * cast(u64, .bakedSky.height))
            for ref color in pixels
            {
                deref color *= intensity
            }
        }
        .hdriBackdrop = true
    }

    // Sets aside the sky light that was just read, which belongs to the data layers `layers`. `cube`, `intensity`
    // and `count` are those of the lights read before it.
    mtd deferSky(layers: Array!{String}, cube: Pixel.Image, intensity: f32, count: u32)
    {
        if .skyIntensity >= 0
        {
            .layerSkies.add({.skyIntensity, .skyCube, layers})
        }

        .skyCube      = cube
        .skyIntensity = intensity
        .skyLights    = count
    }

    // Adds the sky lights of the data layers that the level activates.
    //
    // A level can keep several places in layers that it shows in turn. The sky light of one lights nothing of the
    // others, which the import shows too: when none is active, no sky lights the level.
    mtd settleLayerSkies()
    {
        for ref sky in .layerSkies
        {
            var idle = true
            for layer in sky.layers
            {
                idle = idle and .idleLayers.contains(layer)
            }

            if not idle and sky.intensity > .skyIntensity
            {
                .skyIntensity = sky.intensity
                .skyCube      = sky.cube
            }

            .skyLights += idle ? 0 : 1
        }

        if not .layerSkies.isEmpty() and .skyIntensity < 0
        {
            .skyIntensity = 0
            .skyCube      = blackSky()
        }

        .layerSkies.clear()
    }

    mtd readSceneLighting(scene: *Prism.Scene, package: *const Package, object: ObjectExport, kind: string) fail
    {
        if kind == "SkyLightComponent"
        {
            let intensity = try skyLightIntensity(package, object)
            if intensity >= 0
            {
                .skyIntensity = Math.max(.skyIntensity, intensity)
                .skyLights += 1
            }
            return
        }

        var reader = try package.objectData(object)
        try package.beginObjectProperties(ref reader)
        if kind == "SkyAtmosphereComponent"
        {
            var visible = true
            var luminance = Vector3.One
            var property = Property{}
            while try package.readProperty(ref reader, ref property)
            {
                switch package.name(property.nameIndex)
                {
                case "bVisible": visible = property.truth
                case "SkyLuminanceFactor": luminance = try fogColor(property.data)
                default: break
                }
            }

            if visible and not .atmosphere.present
            {
                .atmosphere = {present: true, luminance: luminance}
            }
        }
        else if kind == "ExponentialHeightFogComponent"
        {
            let fog = try readHeightFog(package, ref reader)
            if fog.density > scene.fog.density
            {
                scene.fog = fog
            }
        }
        else if kind == "BP_Sky_Sphere_C"
        {
            var property = Property{}
            while try package.readProperty(ref reader, ref property)
            {
                if package.name(property.nameIndex) == "Sky material"
                {
                    var value = Archive{bytes: property.data}
                    let index = try value.number!{s32}()
                    if index > 0 and cast(u64, index) <= package.exports.count
                    {
                        .sky = try readSkyGradient(package, package.exports[cast(u64, index - 1)])
                    }

                    return
                }
            }
        }
        else
        {
            var volume = try readPostProcessVolume(package, ref reader, .extendedExposure)
            if volume.bounded
            {
                return
            }

            if volume.film.written[0] or volume.film.written[1] or volume.film.written[2]
            {
                volume.film.order = .filmOverrides.count
                .filmOverrides.add(volume.film)
            }

            if volume.look.written != .None
            {
                volume.look.order = .lookOverrides.count
                .lookOverrides.add(volume.look)
            }

            if volume.meter.enabled and volume.priority >= .exposurePriority
            {
                .exposurePriority = volume.priority
                scene.metering    = volume.meter
                scene.metering.compensation += volume.exposureBias ? 0 : DefaultExposureBias
            }

            if volume.overridesGrade and volume.priority >= .gradePriority
            {
                .gradePriority  = volume.priority
                .gradeReference = volume.gradeReference
                .gradeIntensity = volume.gradeIntensity
                .gradePackage   = package.path
                .gradeAsset     = volume.gradeReference < 0 ? package.importPath(volume.gradeReference) :
                                  Format.toString("%#%", package.path, volume.gradeReference)
            }
        }
    }

    mtd readColorGrade(mounts: *ProjectMounts, report: *ImportReport, hasLevel = true)->ColorGrade fail
    {
        var result: ColorGrade
        if hasLevel
        {
            // Unreal 4.26+ uses these defaults even when the editor omits all film tags.
            var values = DefaultFilmCurve
            .filmOverrides.sort(func(a, b) => a.priority != b.priority ? a.priority <=> b.priority : a.order <=> b.order)
            for ref volume in .filmOverrides
            {
                for i in values.count where volume.written[i]
                {
                    values[i] += (volume.values[i] - values[i]) * volume.weight
                }
            }

            result.filmCurve = supportedFilmCurve(values)
            result.look      = .projectLook
        }

        .lookOverrides.sort(func(a, b) => a.priority != b.priority ? a.priority <=> b.priority : a.order <=> b.order)
        for ref volume in .lookOverrides
        {
            result.look.blend(volume)
        }

        if not .gradeReference or not .gradeIntensity
        {
            return #move result
        }

        catch
        {
            let path = .gradeReference < 0 ? try projectAsset(mounts, .gradeAsset) : .gradePackage
            let source = try Package.load(path)
            for export, index in source.exports where source.className(export) == "Texture2D"
            {
                if .gradeReference > 0 and index + 1 != cast(u64, .gradeReference)
                {
                    continue
                }

                let texture = try readTexture(ref source, export, 65 * 65 * 65)
                result.lut       = try Prism.ColorLut.fromStrip(ref texture.image)
                result.intensity = .gradeIntensity
                return #move result
            }

            fail UnsupportedFormatError{"The color grading asset has no supported Unreal Texture2D."}
        } as error
        {
            try checkCancellation()
            report.add(.gradeAsset, .Lighting, .Unavailable,
                       Format.toString("Unreal color grading LUT unavailable. %", Errors.message(error)))
        }

        return #move result
    }

    // Keeps the volume `actor` when it acts in its brush alone, which `node` places.
    mtd readLocalVolume(package: *const Package, actor, brush: ObjectExport, node: u32) fail
    {
        var reader = try package.objectData(actor)
        try package.beginObjectProperties(ref reader)
        var volume = try readPostProcessVolume(package, ref reader, .extendedExposure)
        if volume.bounded
        {
            volume.bounds = try readBrushBounds(package, brush)
            volume.node   = node
            if not volume.bounds.isEmpty()
            {
                .localVolumes.add(volume)
            }
        }
    }

    // Meters `scene` as Unreal does without any setting, and gives it the volumes that act in their brush alone. Each one writes its own settings over those of the
    // whole level: `grade`, which the view already applies, and the metering of the scene.
    mtd finishMetering(scene: *Prism.Scene, grade: *const ColorGrade)
    {
        if not scene.metering.enabled
        {
            scene.metering = {enabled: true, compensation: DefaultExposureBias}
        }

        let transforms = scene.worldTransforms()
        var level: Prism.RenderSettings
        grade.apply(ref level)
        let shared = level.autoExposure
        let meter  = scene.metering
        .localVolumes.sort(func(a, b) => a.priority <=> b.priority)
        for ref volume in .localVolumes
        {
            var local = ColorGrade{filmCurve: grade.filmCurve, look: grade.look}
            local.layer(volume.look, volume.film)
            var result = local.relativeTo(shared)
            result.enabled           = true
            result.minEv100          = volume.exposureMin or volume.manualExposure ? volume.meter.minEv100 : meter.minEv100
            result.maxEv100          = Math.max(result.minEv100, volume.exposureMax or volume.manualExposure ? volume.meter.maxEv100 : meter.maxEv100)
            result.compensation      = volume.exposureBias ? volume.meter.compensation : meter.compensation
            scene.meteringVolumes.add({volume.bounds.transformed(transforms[volume.node]), volume.blend, result})
        }

        // A camera writes its own look over that of the volumes around it.
        for ref camera in .cameraLooks
        {
            let place = transforms[camera.node]
            let eye   = Vector3{place.m[3, 0], place.m[3, 1], place.m[3, 2]}
            var local = ColorGrade{filmCurve: grade.filmCurve, look: grade.look}
            for ref volume, index in .localVolumes
            {
                let share = scene.meteringVolumes[index].weightAt(eye)
                var look  = volume.look
                var film  = volume.film
                look.weight *= share
                film.weight *= share
                local.layer(look, film)
            }

            local.layer(camera.look, camera.film)
            let metering = ref scene.cameras[scene.nodes[camera.node].camera].metering
            metering.overrideGrade = true
            metering.grade         = local.relativeTo(shared)
        }
    }

    // Keeps the look that the camera component `object` writes over that of the level. `node` is its node in the scene.
    mtd readCameraLook(package: *const Package, object: ObjectExport, node: u32) fail
    {
        var reader = try package.objectData(object)
        try package.beginObjectProperties(ref reader)
        var settings: [..] const u8 = []
        var weight   = 1_f32
        var property: Property
        while try package.readProperty(ref reader, ref property)
        {
            switch package.name(property.nameIndex)
            {
            case "PostProcessSettings":    settings = property.data
            case "PostProcessBlendWeight": weight = Math.saturate(try lightFloat(property.data))
            default: break
            }
        }

        if not settings.count or not weight
        {
            return
        }

        let post = try readPostProcessSettings(package, settings, .extendedExposure, weight, 0)
        if post.look.written & (MainLook | ShadowLook | .Saturation | .ShadowsMax) or
           post.film.written[0] or post.film.written[1] or post.film.written[2]
        {
            .cameraLooks.add({node, post.look, post.film})
        }
    }

    mtd addLight(scene: *Prism.Scene, component: u32, source: LightSource, keepUnlit = false) fail
    {
        if not source.component.visible or (not keepUnlit and source.light.intensity <= 0 and
                                            (source.units != .Exposure or source.light.kind == .Directional))
        {
            return
        }

        var light = source.light
        light.intensity = try lightIntensity(ref source, light.intensity)
        if source.usesTemperature
        {
            light.color *= temperatureColor(source.temperature)
        }

        // Components face +X in Unreal. The child leaves their attachment axes unchanged.
        let node = Prism.Node{name: light.name, light: cast(u32, scene.lights.count),
                              rotation: Quaternion.fromAxisAngle({0, 1, 0}, -Math.ConstF32.Pi / 2)}
        let index = cast(u32, scene.nodes.count)
        scene.nodes[component].children.add(index)
        scene.nodes.add(node)
        scene.lights.add(#move light)
        if source.bakedGuid != (Guid128{})
        {
            // A duplicated GUID cannot safely identify one baked light.
            .bakedLights[source.bakedGuid] = .bakedLights.contains(source.bakedGuid) ? Prism.NoLight : node.light
        }

        if source.light.kind == .Directional and
           source.atmosphereSun and
           source.atmosphereIndex < .atmosphereSuns.count and
           .atmosphereSuns[source.atmosphereIndex] == Prism.NoLight
        {
            .atmosphereSuns[source.atmosphereIndex] = index
        }
    }

    mtd addDaylight(scene: *Prism.Scene) fail
    {
        if .bakedSky.isValid()
        {
            scene.environment = #move .bakedSky
            return
        }

        if .atmosphere.present and not .sky.present and not scene.animations.isEmpty()
        {
            for node, slot in .atmosphereSuns where node != Prism.NoLight
            {
                scene.lights[scene.nodes[node].light].atmosphereSlot = cast(u8, slot + 1)
                scene.drawAtmosphere = true
            }
        }

        var lightIndex: u32
        let toward = .daylightDirection(scene, ref lightIndex)
        if toward.y > 0
        {
            scene.environment = try Prism.Environment.daylightImage(toward)
            if .sky.present
            {
                applySkyGradient(ref scene.environment, .sky)
            }
            else if .atmosphere.present
            {
                // Atmospheric radiance follows the incident light. The procedural
                // panorama uses the default directional light as its reference.
                let sun = ref scene.lights[lightIndex]
                let scale = sun.color * (sun.intensity / DefaultDirectionalIntensity)
                let image = ref scene.environment
                let pixels = Swag.makeSlice(cast([*] Vector3, image.pixels.storage()), cast(u64, image.width) * cast(u64, image.height))
                for ref pixel in pixels
                {
                    pixel.x *= scale.x
                    pixel.y *= scale.y
                    pixel.z *= scale.z
                }
            }
        }
    }

    mtd const daylightDirection(scene: *const Prism.Scene, lightIndex: maybe *u32 = null)->Vector3
    {
        let transforms = scene.worldTransforms()
        var authored   = false
        for index in .atmosphereSuns where index != Prism.NoLight
        {
            authored = true
            let toward = transforms[index].transformDirection({0, 0, 1})
            if toward.y > 0
            {
                if lightIndex
                {
                    deref lightIndex = scene.nodes[index].light
                }
                return toward
            }
        }

        if not authored
        {
            for ref node, index in scene.nodes where node.light != Prism.NoLight and scene.lights[node.light].kind == .Directional
            {
                let toward = transforms[index].transformDirection({0, 0, 1})
                if toward.y > 0
                {
                    if lightIndex
                    {
                        deref lightIndex = node.light
                    }
                    return toward
                }
            }
        }

        return {}
    }
}

private func applySkyGradient(image: *Pixel.Image, gradient: SkyGradient)
{
    let width  = cast(u64, image.width)
    let height = cast(u64, image.height)
    let pixels = cast([*] Vector3, image.pixels.storage())
    let luma   = Vector3{0.2126, 0.7152, 0.0722}
    for row in height
    {
        let start   = row * width
        let up      = -Math.cos((cast(f32, row) + 0.5) * Math.ConstF32.Pi / cast(f32, height))
        let horizon = Math.pow(1 - Math.abs(up), gradient.falloff)
        let ground  = 0.15_f32 + 0.85 * Math.smoothstep(-0.12, 0, up)
        let color   = (gradient.zenith + (gradient.horizon - gradient.zenith) * horizon) * ground

        // Keep the azimuthal variation from the daylight model at the authored sky colors.
        var average = 0_f32
        for column in width
        {
            average += pixels[start + column].dot(luma)
        }

        average = Math.max(average / cast(f32, width), 1e-4)
        for column in width
        {
            let scale = Math.clamp(pixels[start + column].dot(luma) / average, 0.25, 4)
            pixels[start + column] = color * scale
        }
    }
}

// Returns the linear Rec. 709 color of luminance one that Unreal gives to a temperature in kelvins.
private func temperatureColor(kelvin: f32)->Vector3
{
    let t    = cast(f64, Math.clamp(kelvin, 1000, 15000))
    let u    = (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * t * t) / (1 + 8.42420235e-4 * t + 7.08145163e-7 * t * t)
    let v    = (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * t * t) / (1 - 2.89741816e-5 * t + 1.61456053e-7 * t * t)
    let size = 2 * u - 8 * v + 4
    let x    = 3 * u / size
    let y    = 2 * v / size
    let bigX = x / y
    let bigZ = (1 - x - y) / y
    return Vector3.max({cast(f32, 3.2404542 * bigX - 1.5371385 - 0.4985314 * bigZ),
                        cast(f32, -0.9692660 * bigX + 1.8760108 + 0.0415560 * bigZ),
                        cast(f32, 0.0556434 * bigX - 0.2040259 + 1.0572252 * bigZ)}, Vector3.Zero)
}

private func defaultLight(kind: LightComponentKind)->LightSource
{
    var result: LightSource
    result.light.intensity = 5000
    result.light.range     = 10
    result.light.squaredRange = true
    switch kind
    {
    case .Directional:
        result.light.kind            = .Directional
        result.light.intensity       = DefaultDirectionalIntensity
        result.light.range           = 0
        result.light.angularDiameter = Angle.fromDegrees(0.5357)

    case .Spot:
        result.light.kind = .Spot
        result.light.outerConeAngle = Angle.fromDegrees(44)

    case .Rect:
        result.light.kind   = .Rect
        result.light.width  = 0.64
        result.light.height = 0.64
        result.light.barnDoorAngle  = Angle.fromDegrees(88)
        result.light.barnDoorLength = 0.2

    case .Point, .None:
        break
    }

    return #move result
}

private func readLightProperties(package: *const Package, object: ObjectExport, result: *LightSource) fail
{
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property = Property{}
    while try package.readProperty(ref reader, ref property)
    {
        switch package.name(property.nameIndex)
        {
        case "Intensity":
            result.light.intensity = try lightFloat(property.data)

        case "LightGuid":
            if property.data.count == 16
            {
                result.bakedGuid = Guid128.fromBytes(property.data)
            }

        case "bAtmosphereSunLight", "bUsedAsAtmosphereSunLight":
            result.atmosphereSun = property.truth

        case "AtmosphereSunLightIndex":
            var value = Archive{bytes: property.data}
            result.atmosphereIndex = try value.number!{u32}()

        case "AttenuationRadius":
            result.light.range = Math.max(0, try lightFloat(property.data)) * 0.01

        case "SourceRadius":
            result.light.radius = Math.max(0, try lightFloat(property.data)) * 0.01

        case "SourceWidth":
            result.light.width = Math.max(0.01, try lightFloat(property.data)) * 0.01

        case "SourceHeight":
            result.light.height = Math.max(0.01, try lightFloat(property.data)) * 0.01

        case "BarnDoorAngle":
            result.light.barnDoorAngle = Angle.fromDegrees(Math.clamp(try lightFloat(property.data), 0, 88))

        case "BarnDoorLength":
            result.light.barnDoorLength = Math.max(0.1, try lightFloat(property.data)) * 0.01

        case "bUseTemperature":
            result.usesTemperature = property.truth

        case "Temperature":
            result.temperature = try lightFloat(property.data)

        case "LightSourceAngle":
            result.light.angularDiameter = Angle.fromDegrees(try lightFloat(property.data))

        case "InnerConeAngle":
            result.light.innerConeAngle = Angle.fromDegrees(try lightFloat(property.data))

        case "OuterConeAngle":
            result.light.outerConeAngle = Angle.fromDegrees(try lightFloat(property.data))

        case "IndirectLightingIntensity":
            result.light.indirectScale = Math.max(0, try lightFloat(property.data))

        case "VolumetricScatteringIntensity":
            result.light.scatteringScale = Math.max(0, try lightFloat(property.data))

        case "LightColor":
            var value = Archive{bytes: property.data}
            result.light.color = try lightColor(ref value)

        case "bLightRequiresBrokenEVMath":
            result.legacyExposure = property.truth

        case "IntensityUnits": var value = Archive{bytes: property.data}
            let name = try package.readNumberedName(ref value)
            switch name.toString()
            {
            case "ELightUnits::Candelas": result.units = .Candelas
            case "ELightUnits::Lumens":   result.units = .Lumens
            case "ELightUnits::Nits":     result.units = .Nits
            case "ELightUnits::EV":       result.units = .Exposure
            default: result.units = .Unitless
            }

        default: break
        }
    }

    if result.light.kind == .Rect and result.units == .Exposure and package.fortniteVersion < RectLightExposureFixed
    {
        result.legacyExposure = true
    }
}

// SkyAtmosphereAffectsHeightFogWithBetterDefault of FUE5MainStreamObjectVersion.
private const BlackFogColor = 47_s32

private func readHeightFog(package: *const Package, reader: *Archive)->Prism.VolumetricFogSettings fail
{
    // Unreal stores density and falloff in thousandths per centimeter and uses exp2.
    const ToNaturalPerMeter = 0.069314718_f32
    var fog = Prism.VolumetricFogSettings{density: 0.02 * ToNaturalPerMeter,
                                          heightFalloff: 0.2 * ToNaturalPerMeter, noiseStrength: 0,
                                          albedo: 1, anisotropy: 0.2, maxDistance: 60}

    // Editor packages omit properties equal to the engine defaults.
    // Recent versions start from a black color, and the older ones from a blue one.
    fog.inscattering = {enabled: true, directionalExponent: 4, directionalStartDistance: 100}
    let isRecent = package.mainStreamVersion >= BlackFogColor
    if not isRecent
    {
        fog.inscattering.color            = {0.447, 0.638, 1}
        fog.inscattering.directionalColor = {0.25, 0.25, 0.125}
    }

    var visible  = true
    var volumetric: bool
    var extinction = 1_f32
    var property = Property{}
    while try package.readProperty(reader, ref property)
    {
        switch package.name(property.nameIndex)
        {
        case "FogDensity":                           fog.density = Math.max(0, try lightFloat(property.data)) * ToNaturalPerMeter
        case "FogHeightFalloff":                     fog.heightFalloff = Math.max(0, try lightFloat(property.data)) * ToNaturalPerMeter
        case "FogInscatteringColor" where not isRecent:         fog.inscattering.color = try fogColor(property.data)
        case "DirectionalInscatteringColor" where not isRecent: fog.inscattering.directionalColor = try fogColor(property.data)
        case "FogInscatteringLuminance":             fog.inscattering.color = try fogColor(property.data)
        case "DirectionalInscatteringLuminance":     fog.inscattering.directionalColor = try fogColor(property.data)
        case "DirectionalInscatteringExponent":      fog.inscattering.directionalExponent = try lightFloat(property.data)
        case "DirectionalInscatteringStartDistance": fog.inscattering.directionalStartDistance = Math.max(0, try lightFloat(property.data)) * 0.01

        case "RelativeLocation": var value = Archive{bytes: property.data}
            fog.baseHeight = (try readVector(ref value)).z * 0.01

        case "bEnableVolumetricFog":                volumetric = property.truth
        case "VolumetricFogScatteringDistribution": fog.anisotropy = Math.clamp(try lightFloat(property.data), -0.95, 0.95)
        case "VolumetricFogDistance":               fog.maxDistance = Math.max(1, try lightFloat(property.data) * 0.01)
        case "VolumetricFogExtinctionScale":        extinction = Math.max(0, try lightFloat(property.data))
        case "VolumetricFogAlbedo" where property.data.count == 4:
            var value = Archive{bytes: property.data}
            let color = try lightColor(ref value)
            fog.albedo = color.dot({0.2126, 0.7152, 0.0722})

        case "bVisible": visible = property.truth
        default:         break
        }
    }

    if volumetric
    {
        // The volume halves the density, where the height fog falls with powers of two.
        fog.density *= 0.5 / Math.ConstF32.Ln2 * extinction
    }

    if not visible
    {
        fog.density = 0
    }

    return fog
}

private func fogColor(bytes: [..] const u8)->Vector3 fail
{
    var value = Archive{bytes: bytes}
    let color = Vector3{try value.float32(), try value.float32(), try value.float32()}
    if not color.isFinite()
    {
        fail InvalidFormatError{"Non-finite Unreal fog color."}
    }

    return color
}

private func readPostProcessVolume(package: *const Package, reader: *Archive, extended: bool)->PostProcessVolume fail
{
    var enabled  = true
    var unbound  = false
    var weight   = 1_f32
    var radius   = 100_f32
    var priority: f32
    var settings: [..] const u8 = []
    var property = Property{}
    while try package.readProperty(reader, ref property)
    {
        switch package.name(property.nameIndex)
        {
        case "bEnabled":    enabled = property.truth
        case "bUnbound":    unbound = property.truth
        case "BlendRadius": radius = Math.max(0, try lightFloat(property.data))
        case "BlendWeight": weight = Math.saturate(try lightFloat(property.data))
        case "Priority":    priority = try lightFloat(property.data)
        case "Settings":    settings = property.data
        default:            break
        }
    }

    if not enabled or not weight or not settings.count
    {
        return {}
    }

    var result = try readPostProcessSettings(package, settings, extended, weight, priority)
    result.bounded = not unbound
    result.blend   = radius / 100
    return result
}

// Unreal exposes a luminance of one as white at EV100 zero, where Prism keeps the headroom of 1.2 of a
// saturation based speed. These stops turn an exposure value of Unreal into one of Prism.
private const DefaultExposureBias = 1_f32          // Stops that Unreal adds when nothing overrides its exposure compensation.
private const MeterLimitStops     = -0.263034_f32     // -log2(1.2)

// Prism's film response anchors 18% gray and has fixed black and white clips.
private func supportedFilmCurve(values: [3] f32)->Vector3 => {Math.max(values[0], 1e-4), Math.clamp(values[1], 0, 0.82), Math.clamp(values[2], 0.18, 1)}

func readCameraMetering(package: *const Package, settings: [..] const u8, extended: bool, weight: f32)->Prism.CameraMetering fail
{
    if not weight or not settings.count
    {
        return {}
    }

    let post = try readPostProcessSettings(package, settings, extended, 1, 0)
    let bias         = post.exposureBias ? post.meter.compensation : DefaultExposureBias
    let compensation = post.manualExposure ? bias * weight : (bias - DefaultExposureBias) * weight
    return {compensation: compensation, fixed: post.manualExposure,
            minEv100: post.meter.minEv100, maxEv100: post.meter.maxEv100,
            rangeWeights: {post.exposureMin ? weight : 0, post.exposureMax ? weight : 0}}
}

private func readPostProcessSettings(package: *const Package, settings: [..] const u8,
                                     extended: bool, weight, priority: f32)->PostProcessVolume fail
{
    var result = PostProcessVolume{priority: priority}
    var data = Archive{bytes: settings}
    var property: Property

    // A package omits an overridden value that equals the default of Unreal.
    var bias    = DefaultExposureBias
    var minimum = extended ? -10_f32 : 0.03_f32
    var maximum = extended ? 20_f32 : 8_f32
    var shutter = 60_f32
    var aperture = 4_f32
    var iso = 100_f32
    var useMinimum, useMaximum, useBias: bool
    var useMethod, manual: bool
    var physical = true
    var usePhysical, useShutter, useAperture, useIso: bool
    var gradeIntensity = 1_f32
    var useGradeIntensity: bool
    let look = ref result.look
    while try package.readProperty(ref data, ref property)
    {
        switch package.name(property.nameIndex)
        {
        case "bOverride_AutoExposureMinBrightness": useMinimum = property.truth
        case "bOverride_AutoExposureMaxBrightness": useMaximum = property.truth
        case "bOverride_AutoExposureBias":          useBias = property.truth
        case "bOverride_AutoExposureMethod":        useMethod = property.truth
        case "bOverride_AutoExposureApplyPhysicalCameraExposure": usePhysical = property.truth
        case "bOverride_CameraShutterSpeed":        useShutter = property.truth
        case "bOverride_DepthOfFieldFstop":         useAperture = property.truth
        case "bOverride_CameraISO":                 useIso = property.truth
        case "AutoExposureMethod":
            var value = Archive{bytes: property.data}
            manual = property.data.count == 1 ? (try value.number!{u8}()) == 2 :
                     (try package.readNumberedName(ref value)) == "AEM_Manual"
        case "AutoExposureApplyPhysicalCameraExposure": physical = property.truth
        case "CameraShutterSpeed": shutter = try lightFloat(property.data)
        case "DepthOfFieldFstop":  aperture = try lightFloat(property.data)
        case "CameraISO":          iso = try lightFloat(property.data)
        case "AutoExposureMinBrightness":           minimum = try lightFloat(property.data)
        case "AutoExposureMaxBrightness":           maximum = try lightFloat(property.data)
        case "AutoExposureBias": bias = try lightFloat(property.data)
        case "bOverride_ColorGradingLUT":       result.overridesGrade = property.truth
        case "bOverride_ColorGradingIntensity": useGradeIntensity = property.truth
        case "ColorGradingIntensity":          gradeIntensity = Math.saturate(try lightFloat(property.data))
        case "bOverride_WhiteTemp": if property.truth { look.written |= .Temperature }
        case "bOverride_WhiteTint": if property.truth { look.written |= .Tint }
        case "bOverride_ColorSaturation": if property.truth { look.written |= .Saturation }
        case "bOverride_ColorGain": if property.truth { look.written |= .Gain }
        case "bOverride_ColorGamma": if property.truth { look.written |= .Gamma }
        case "bOverride_ColorContrast": if property.truth { look.written |= .Contrast }
        case "bOverride_ColorGainMidtones": if property.truth { look.written |= .MiddleGain }
        case "bOverride_ColorGammaMidtones": if property.truth { look.written |= .MiddleGamma }
        case "bOverride_ColorContrastMidtones": if property.truth { look.written |= .MiddleContrast }
        case "bOverride_ColorGainShadows": if property.truth { look.written |= .ShadowGain }
        case "bOverride_ColorGammaShadows": if property.truth { look.written |= .ShadowGamma }
        case "bOverride_ColorContrastShadows": if property.truth { look.written |= .ShadowContrast }
        case "bOverride_ColorSaturationShadows": if property.truth { look.written |= .ShadowSaturation }
        case "bOverride_ColorCorrectionShadowsMax": if property.truth { look.written |= .ShadowsMax }
        case "bOverride_BloomIntensity": if property.truth { look.written |= .Bloom }
        case "bOverride_VignetteIntensity": if property.truth { look.written |= .Vignette }
        case "bOverride_LocalExposureShadowContrastScale": if property.truth { look.written |= .LocalShadows }
        case "bOverride_LocalExposureHighlightContrastScale": if property.truth { look.written |= .LocalHighlights }
        case "bOverride_LocalExposureDetailStrength": if property.truth { look.written |= .LocalDetail }
        case "LocalExposureShadowContrastScale":    look.localContrast.x = Math.max(0, try lightFloat(property.data))
        case "LocalExposureHighlightContrastScale": look.localContrast.y = Math.max(0, try lightFloat(property.data))
        case "LocalExposureDetailStrength":         look.localContrast.z = Math.max(0, try lightFloat(property.data))
        case "ColorSaturation":
            let color = try gradeVector(property.data)
            look.saturation = color.dot({0.2126, 0.7152, 0.0722})
        case "ColorSaturationShadows":
            let color = try gradeVector(property.data)
            look.shadowSaturation = color.dot({0.2126, 0.7152, 0.0722})
        case "ColorGain":                   look.gain = try gradeVector(property.data)
        case "ColorGamma":                  look.gamma = try gradeVector(property.data)
        case "WhiteTemp":                   look.temperature = Math.clamp(try lightFloat(property.data), 1500, 15000)
        case "WhiteTint":                   look.tint = Math.clamp(try lightFloat(property.data), -1, 1)
        case "ColorContrast":               look.contrast = try gradeVector(property.data)
        case "ColorGainMidtones":           look.middleGain = try gradeVector(property.data)
        case "ColorGammaMidtones":          look.middleGamma = try gradeVector(property.data)
        case "ColorContrastMidtones":       look.middleContrast = try gradeVector(property.data)
        case "ColorGainShadows":            look.shadowGain = try gradeVector(property.data)
        case "ColorGammaShadows":           look.shadowGamma = try gradeVector(property.data)
        case "ColorContrastShadows":        look.shadowContrast = try gradeVector(property.data)
        case "ColorCorrectionShadowsMax":   look.shadowsMax = Math.max(0, try lightFloat(property.data))
        case "BloomIntensity":              look.bloom = Math.saturate(try lightFloat(property.data))
        case "VignetteIntensity":           look.vignette = Math.saturate(try lightFloat(property.data))
        case "bOverride_FilmSlope":    result.film.written[0] = property.truth
        case "bOverride_FilmToe":      result.film.written[1] = property.truth
        case "bOverride_FilmShoulder": result.film.written[2] = property.truth
        case "FilmSlope":             result.film.values[0] = Math.saturate(try lightFloat(property.data))
        case "FilmToe":               result.film.values[1] = Math.saturate(try lightFloat(property.data))
        case "FilmShoulder":          result.film.values[2] = Math.saturate(try lightFloat(property.data))
        case "ColorGradingLUT":
            var value = Archive{bytes: property.data}
            result.gradeReference = try value.number!{s32}()
        default: break
        }
    }

    result.gradeIntensity = weight * (useGradeIntensity ? gradeIntensity : 1)
    result.film.weight    = weight
    result.film.priority  = result.priority
    look.weight           = weight
    look.priority         = result.priority
    let meter = ref result.meter
    if useMethod and manual
    {
        // Unreal saves the reciprocal exposure time. Missing overrides keep the
        // engine defaults for the manual post-process camera.
        let time = useShutter ? Math.max(shutter, 1e-4) : 60
        let stop = useAperture ? Math.max(aperture, 1e-4) : 4
        let sensitivity = useIso ? Math.max(iso, 1e-4) : 100
        let ev = not usePhysical or physical ? Math.log2(stop * stop * time * 100 / sensitivity) : 0
        if not Math.isFinite(ev)
        {
            fail InvalidFormatError{"Invalid Unreal manual exposure."}
        }

        result.manualExposure = true
        meter.minEv100 = ev + MeterLimitStops
        meter.maxEv100 = meter.minEv100
        result.exposureBias = useBias
        meter.compensation = useBias ? bias * weight : 0
        meter.enabled = true
        return result
    }

    if useMinimum
    {
        let value = (extended ? minimum : Math.log2(Math.max(minimum, 1e-4))) + MeterLimitStops
        meter.minEv100 += (value - meter.minEv100) * weight
    }

    if useMaximum
    {
        let value = (extended ? maximum : Math.log2(Math.max(maximum, 1e-4))) + MeterLimitStops
        meter.maxEv100 += (value - meter.maxEv100) * weight
    }

    result.exposureBias = useBias
    result.exposureMin = useMinimum
    result.exposureMax = useMaximum
    meter.maxEv100     = Math.max(meter.maxEv100, meter.minEv100)
    meter.compensation = useBias ? bias * weight : 0
    meter.enabled      = useMinimum or useMaximum or useBias
    return result
}

// FVector4 defaults to doubles in UE5. Color grading multiplies RGB by the fourth lane.
private func gradeVector(bytes: [..] const u8)->Vector3 fail
{
    var value = Archive{bytes: bytes}
    var lanes: [4] f32
    for i in lanes.count
    {
        lanes[i] = bytes.count == 32 ? cast(f32, try value.float64()) : try value.float32()
    }
    let result = Vector3{lanes[0], lanes[1], lanes[2]} * lanes[3]
    if not result.isFinite()
    {
        fail InvalidFormatError{"Non-finite Unreal color grading value."}
    }
    return result
}

// Returns the engine configuration of the project at `root`, empty for none.
private func projectSettings(root: string)->String
{
    let folder = Path.directoryName(root) orelse ""
    if not folder.count
    {
        return {}
    }

    return catch File.readAllText(Path.combine(folder, "Config/DefaultEngine.ini")) { return {} }
}

// Returns the value that the engine configuration `source` gives to the setting `key`, empty for none.
private func settingValue(source, key: string)->string
{
    for line in Tokenize.split(source, '\n'_u8)
    {
        let setting = Tokenize.split(line, '='_u8)
        if setting.count == 2 and Latin1.compare(Latin1.trim(setting[0]), key, ignoreCase: true) == 0
        {
            return Latin1.trim(setting[1])
        }
    }

    return ""
}

// Tells whether the engine configuration `source` turns the setting `key` on, `defaultValue` when it does not say.
private func settingEnabled(source, key: string, defaultValue = false)->bool
{
    let value = settingValue(source, key)
    return not value.count ? defaultValue : Latin1.compare(value, "true", ignoreCase: true) == 0 or value == "1"
}

func extendedExposure(root: string, defaultValue: bool)->bool
{
    return settingEnabled(projectSettings(root), "r.DefaultFeature.AutoExposure.ExtendDefaultLuminanceRange", defaultValue)
}

// Tells whether the local lights of the project at `root` trace their shadows through the scene.
func projectTracesShadows(root: string)->bool
{
    return configuredTracedShadows(projectSettings(root))
}

// Tells whether the engine configuration `source` makes local lights trace their shadows. They then pass
// what its authors keep out of the traced scene, such as the frame of a window in front of its light.
func configuredTracedShadows(source: string)->bool
{
    return settingEnabled(source, "r.MegaLights.EnableForProject") and
           settingEnabled(source, "r.RayTracing") and
           settingValue(source, "r.MegaLights.DefaultShadowMethod") != "1"
}

// Returns the look that the project at `root` gives to every view before its volumes and its cameras.
func projectLook(root: string)->PostProcessLook
{
    let source = projectSettings(root)
    return configuredLook(source)
}

// Returns the look that the engine configuration `source` sets.
func configuredLook(source: string)->PostProcessLook
{
    var result: PostProcessLook
    let shadows    = settingValue(source, "r.DefaultFeature.LocalExposure.ShadowContrastScale")
    let highlights = settingValue(source, "r.DefaultFeature.LocalExposure.HighlightContrastScale")
    result.localContrast.x = Math.saturate(catch StrConv.toF32(shadows) orelse 1)
    result.localContrast.y = Math.saturate(catch StrConv.toF32(highlights) orelse 1)
    return result
}

private func lightFloat(bytes: [..] const u8)->f32 fail
{
    var value  = Archive{bytes: bytes}
    let number = try value.float32()
    if not Math.isFinite(number)
    {
        fail InvalidFormatError{"Non-finite Unreal lighting property."}
    }

    return number
}
