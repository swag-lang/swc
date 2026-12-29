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

private enum LightUnits
{
    Unitless
    Candelas
    Lumens
    Luminance
}

struct LightSource
{
    component:       Component
    light:           Prism.Light
    units:           LightUnits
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
        }
        if .look.written & .Saturation
        {
            settings.autoExposure.saturation *= .look.saturation
        }
        if .look.written & .Gain
        {
            settings.autoExposure.colorGain *= .look.gain
        }
        if .look.written & .Gamma
        {
            settings.autoExposure.colorPower *= reciprocalGamma(.look.gamma)
        }
        if .look.written & (.ShadowGamma | .ShadowSaturation)
        {
            settings.autoExposure.shadowPower = settings.autoExposure.colorPower * reciprocalGamma(.look.shadowGamma)
            settings.autoExposure.shadowGain = settings.autoExposure.colorGain
            settings.autoExposure.shadowRange = .look.shadowsMax
            settings.autoExposure.shadowSaturation *= .look.shadowSaturation
        }
        if .look.written & .Bloom
        {
            settings.bloom.intensity = .look.bloom
        }
        if .look.written & .Vignette
        {
            // Prism measures the corner falloff in stops. Convert the surviving exposure.
            settings.vignetteStops = -Math.log2(Math.max(1 - .look.vignette, 0.0625))
        }
    }
}

#[Swag.EnumFlags]
enum LookField: u8
{
    None        = 0
    Saturation  = 1 << 0
    Gain        = 1 << 1
    Gamma       = 1 << 2
    ShadowGamma = 1 << 3
    ShadowsMax  = 1 << 4
    Bloom       = 1 << 5
    Vignette    = 1 << 6
    ShadowSaturation = 1 << 7
}

struct PostProcessLook
{
    written:     LookField
    saturation:  f32 = 1
    gain:        Vector3 = Vector3.One
    gamma:       Vector3 = Vector3.One
    shadowGamma: Vector3 = Vector3.One
    shadowSaturation: f32 = 1
    shadowsMax:  f32 = 0.09
    bloom:       f32 = 0.675
    vignette:    f32 = 0.4
    weight:      f32
    priority:    f32
    order:       u64
}

private impl PostProcessLook
{
    mtd blend(source: PostProcessLook)
    {
        let w = source.weight
        let flags = source.written
        .written |= flags
        if flags & .Saturation  { .saturation  = Math.lerp(.saturation, source.saturation, w) }
        if flags & .Gain        { .gain        += (source.gain - .gain) * w }
        if flags & .Gamma       { .gamma       += (source.gamma - .gamma) * w }
        if flags & .ShadowGamma { .shadowGamma += (source.shadowGamma - .shadowGamma) * w }
        if flags & .ShadowSaturation { .shadowSaturation = Math.lerp(.shadowSaturation, source.shadowSaturation, w) }
        if flags & .ShadowsMax  { .shadowsMax  = Math.lerp(.shadowsMax, source.shadowsMax, w) }
        if flags & .Bloom       { .bloom       = Math.lerp(.bloom, source.bloom, w) }
        if flags & .Vignette    { .vignette    = Math.lerp(.vignette, source.vignette, w) }
    }
}

private func reciprocalGamma(gamma: Vector3)->Vector3 =>
    {1 / Math.max(gamma.x, 0.01), 1 / Math.max(gamma.y, 0.01), 1 / Math.max(gamma.z, 0.01)}

private const DefaultDirectionalIntensity = 10_f32
private const DefaultFilmCurve = [0.88_f32, 0.55, 0.26]

private struct FilmCurveOverride
{
    values:   [3] f32 = DefaultFilmCurve
    written:  [3] bool
    weight:   f32
    priority: f32
    order:    u64
}

private struct PostProcessVolume
{
    meter:             Prism.AutoExposure
    priority:          f32
    manualExposure:    bool
    exposureMin:       bool
    exposureMax:       bool
    gradeIntensity:    f32
    gradeReference:    s32
    overridesGrade:    bool
    film:              FilmCurveOverride
    look:              PostProcessLook
}

struct LightingReader
{
    templates:        HashTable!{String, LightSource}
    skyIntensity:     f32     = -1
    skyLights:        u32
    exposurePriority: f32     = -Swag.F32.Max
    extendedExposure: bool
    gradePriority:    f32     = -Swag.F32.Max
    gradeReference:   s32
    gradeIntensity:   f32
    gradePackage:     String
    gradeAsset:       String
    filmOverrides:   Array!{FilmCurveOverride}
    lookOverrides:   Array!{PostProcessLook}
    sky:              SkyGradient
    atmosphere:       SkyAppearance
    bakedSky:         Pixel.Image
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

        case .Luminance:
            light.intensity = Math.exp2(intensity - 3)

        case .Unitless, .Candelas:
            // Unreal uses 625 unitless intensity units per candela for inverse-square lights.
            if source.units == .Unitless
            {
                light.intensity /= 625
            }

            if light.kind == .Rect
            {
                light.intensity /= light.area()
            }
        }
    }

    if not Math.isFinite(light.intensity)
    {
        fail InvalidFormatError{"Invalid Unreal light intensity."}
    }

    return light.intensity
}

func linearLightIntensity(source: *const LightSource)->bool => source.light.kind == .Directional or source.units != .Luminance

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
        }

        try readLightProperties(package, object, ref source)
        try readComponent(package, object, ref source.component)
        source.light.name = String.from(package.name(object.nameIndex))
        return #move source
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
            fail UnsupportedFormatError{"The HDRIBackdrop does not refer to a local texture cube."}
        }

        var decoded = try readTexture(owner, owner.exports[cast(u64, index)])
        if cast(s64, decoded.image.width) != cast(s64, decoded.image.height) * 2
        {
            fail UnsupportedFormatError{"The HDRIBackdrop texture needs longitude-latitude source pixels."}
        }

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

        .bakedSky = decoded.image.pixelFormat == .RGBF32 ? #move decoded.image : decoded.image.convertedSamplesTo(.RGBF32)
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

            // Prism's film response anchors 18% gray and has fixed black and white clips.
            result.filmCurve = {Math.max(values[0], 1e-4), Math.clamp(values[1], 0, 0.82), Math.clamp(values[2], 0.18, 1)}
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

    mtd addLight(scene: *Prism.Scene, component: u32, source: LightSource, keepUnlit = false) fail
    {
        if not source.component.visible or (not keepUnlit and source.light.intensity <= 0 and
                                            (source.units != .Luminance or source.light.kind == .Directional))
        {
            return
        }

        var light = source.light
        light.intensity = try lightIntensity(ref source, light.intensity)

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

private func defaultLight(kind: LightComponentKind)->LightSource
{
    var result: LightSource
    result.light.intensity = 5000
    result.light.range     = 10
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
            let blue  = try value.number!{u8}()
            let green = try value.number!{u8}()
            let red   = try value.number!{u8}()
            let color = Pixel.Color{r: red, g: green, b: blue, a: 255}.toLinear()
            result.light.color = {color.x, color.y, color.z}

        case "IntensityUnits": var value = Archive{bytes: property.data}
            let name = try package.readNumberedName(ref value)
            switch name.toString()
            {
            case "ELightUnits::Candelas": result.units = .Candelas
            case "ELightUnits::Lumens":   result.units = .Lumens
            case "ELightUnits::EV":       result.units = .Luminance
            default: result.units = .Unitless
            }

        default: break
        }
    }
}

private func readHeightFog(package: *const Package, reader: *Archive)->Prism.VolumetricFogSettings fail
{
    // Unreal stores density and falloff in thousandths per centimeter and uses exp2.
    const ToNaturalPerMeter = 0.069314718_f32
    var fog = Prism.VolumetricFogSettings{density: 0.02 * ToNaturalPerMeter,
                                          heightFalloff: 0.2 * ToNaturalPerMeter, noiseStrength: 0}

    // Editor packages omit properties equal to the engine defaults.
    fog.inscattering = {enabled: true, color: {0.447, 0.638, 1}, directionalColor: {0.25, 0.25, 0.125},
                        directionalExponent: 4, directionalStartDistance: 100}
    var visible  = true
    var property = Property{}
    while try package.readProperty(reader, ref property)
    {
        switch package.name(property.nameIndex)
        {
        case "FogDensity":                           fog.density = Math.max(0, try lightFloat(property.data)) * ToNaturalPerMeter
        case "FogHeightFalloff":                     fog.heightFalloff = Math.max(0, try lightFloat(property.data)) * ToNaturalPerMeter
        case "FogInscatteringColor":                 fog.inscattering.color = try fogColor(property.data)
        case "DirectionalInscatteringColor":         fog.inscattering.directionalColor = try fogColor(property.data)
        case "DirectionalInscatteringExponent":      fog.inscattering.directionalExponent = try lightFloat(property.data)
        case "DirectionalInscatteringStartDistance": fog.inscattering.directionalStartDistance = Math.max(0, try lightFloat(property.data)) * 0.01

        case "RelativeLocation": var value = Archive{bytes: property.data}
            fog.baseHeight = (try readVector(ref value)).z * 0.01

        case "bVisible": visible = property.truth
        default:         break
        }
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
    var priority: f32
    var settings: [..] const u8 = []
    var property = Property{}
    while try package.readProperty(reader, ref property)
    {
        switch package.name(property.nameIndex)
        {
        case "bEnabled":    enabled = property.truth
        case "bUnbound":    unbound = property.truth
        case "BlendWeight": weight = Math.saturate(try lightFloat(property.data))
        case "Priority":    priority = try lightFloat(property.data)
        case "Settings":    settings = property.data
        default:            break
        }
    }

    if not enabled or not unbound or not weight or not settings.count
    {
        return {}
    }

    return try readPostProcessSettings(package, settings, extended, weight, priority)
}

func readCameraMetering(package: *const Package, settings: [..] const u8, extended: bool, weight: f32)->Prism.CameraMetering fail
{
    if not weight or not settings.count
    {
        return {}
    }

    let post = try readPostProcessSettings(package, settings, extended, 1, 0)
    return {compensation: post.meter.compensation * weight, fixed: post.manualExposure,
            minEv100: post.meter.minEv100, maxEv100: post.meter.maxEv100,
            rangeWeights: {post.exposureMin ? weight : 0, post.exposureMax ? weight : 0}}
}

private func readPostProcessSettings(package: *const Package, settings: [..] const u8,
                                     extended: bool, weight, priority: f32)->PostProcessVolume fail
{
    var result = PostProcessVolume{priority: priority}
    var data = Archive{bytes: settings}
    var property: Property
    var minimum, maximum, bias: f32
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
        case "bOverride_ColorSaturation":   if property.truth { look.written |= .Saturation }
        case "bOverride_ColorGain":         if property.truth { look.written |= .Gain }
        case "bOverride_ColorGamma":        if property.truth { look.written |= .Gamma }
        case "bOverride_ColorGammaShadows": if property.truth { look.written |= .ShadowGamma }
        case "bOverride_ColorSaturationShadows": if property.truth { look.written |= .ShadowSaturation }
        case "bOverride_ColorCorrectionShadowsMax": if property.truth { look.written |= .ShadowsMax }
        case "bOverride_BloomIntensity":    if property.truth { look.written |= .Bloom }
        case "bOverride_VignetteIntensity": if property.truth { look.written |= .Vignette }
        case "ColorSaturation":
            let color = try gradeVector(property.data)
            look.saturation = color.dot({0.2126, 0.7152, 0.0722})
        case "ColorSaturationShadows":
            let color = try gradeVector(property.data)
            look.shadowSaturation = color.dot({0.2126, 0.7152, 0.0722})
        case "ColorGain":                   look.gain = try gradeVector(property.data)
        case "ColorGamma":                  look.gamma = try gradeVector(property.data)
        case "ColorGammaShadows":           look.shadowGamma = try gradeVector(property.data)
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
        meter.minEv100 = ev
        meter.maxEv100 = ev
        meter.compensation = useBias ? bias * weight : 0
        meter.enabled = true
        return result
    }

    if useMinimum
    {
        let value = extended ? minimum : Math.log2(Math.max(minimum, 1e-4) * 8)
        meter.minEv100 += (value - meter.minEv100) * weight
    }

    if useMaximum
    {
        let value = extended ? maximum : Math.log2(Math.max(maximum, 1e-4) * 8)
        meter.maxEv100 += (value - meter.maxEv100) * weight
    }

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

func extendedExposure(root: string, defaultValue: bool)->bool
{
    let folder = Path.directoryName(root) orelse ""
    if not folder.count
    {
        return defaultValue
    }

    let path   = Path.combine(folder, "Config/DefaultEngine.ini")
    let source = catch File.readAllText(path) { return defaultValue }
    const Key = "r.DefaultFeature.AutoExposure.ExtendDefaultLuminanceRange"
    for line in Tokenize.split(source, '\n'_u8)
    {
        let setting = Tokenize.split(line, '='_u8)
        if setting.count == 2 and Latin1.compare(Latin1.trim(setting[0]), Key, ignoreCase: true) == 0
        {
            let value = Latin1.trim(setting[1])
            return Latin1.compare(value, "true", ignoreCase: true) == 0 or value == "1"
        }
    }

    return defaultValue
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
