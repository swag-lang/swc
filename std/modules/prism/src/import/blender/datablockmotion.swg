#global namespace Blender

using Core, Core.Math

// Where an animated data-block property lands in the scene.
enum DatablockKind
{
    Camera
    Light
    Material
    Visibility
}

// The values of a material socket or viewport field that a curve can drive.
enum MaterialParam: u32
{
    BaseRed
    BaseGreen
    BaseBlue
    Alpha
    Metallic
    Roughness
    Ior
    EmissionRed
    EmissionGreen
    EmissionBlue
    EmissionStrength
    Transmission
    Clearcoat
    ClearcoatRoughness
    Specular
    NormalStrength
}

struct DatablockTrack
{
    param: u32     // A [[ViewParam]] or a [[MaterialParam]], according to the kind of the motion.
    curve: FCurve
}

// The curves of one camera, light, material or node visibility in one clip.
struct DatablockMotion
{
    kind:    DatablockKind
    target:  u32               // Index in the list of its kind; a node for visibility.
    tracks:  Array!{DatablockTrack}
    paths:   Array!{AnimationPath}     // Scene properties the tracks change.
}

impl DatablockMotion
{
    mtd addPath(path: AnimationPath)
    {
        for existing in .paths where existing == path
        {
            return
        }

        .paths.add(path)
    }

    // Converts the data-block at every sample of the clip and appends one channel per property.
    mtd const bake(views: *const ViewObjects, scene: *const Scene, clip: *Animation,
                   start, stop, secondsPerFrame: f64, budget: *u64) fail
    {
        var curves: Array!{*const FCurve}
        for ref track in .tracks
        {
            curves.add(ref track.curve)
        }

        var components = 0_u64
        for path in .paths
        {
            components += path.components()
        }

        if not components
        {
            return
        }

        let schedule = try SampleSchedule.create(curves.toSlice(), [], start, stop, secondsPerFrame,
                                                 false, deref budget / components)
        var samplers: Array!{AnimationSampler}
        for path in .paths
        {
            samplers.add({components: path.components(),
                          interpolation: schedule.holdsOnly or .kind == .Visibility ? .Step : .Linear})
        }

        try .appendSample(views, scene, ref samplers, {start, 0}, budget)
        var last = 0_f32
        for sample in schedule.samples where sample.time > last
        {
            try .appendSample(views, scene, ref samplers, sample, budget)
            last = sample.time
        }

        for ref sampler, index in samplers
        {
            clip.channels.add({target: .target, path: .paths[index], sampler: cast(u32, clip.samplers.count)})
            clip.samplers.add(#move sampler)
        }
    }

    private mtd const appendSample(views: *const ViewObjects, scene: *const Scene, samplers: *Array!{AnimationSampler},
                                   sample: FrameSample, budget: *u64) fail
    {
        var visible = 1_f32
        var camera: Camera
        var light:  Light
        var material: Material
        switch .kind
        {
        case .Camera:
            var source = views.cameraSources[.target]
            for ref track in .tracks
            {
                source.values[track.param] = try valueAt(ref track.curve, sample.frame)
            }

            camera = try views.convertCamera(source)

        case .Light:
            var source = views.lightSources[.target]
            for ref track in .tracks
            {
                source.values[track.param] = try valueAt(ref track.curve, sample.frame)
            }

            light = try views.convertLight(source)

        case .Material:
            material = scene.materials[.target]
            for ref track in .tracks
            {
                assignMaterial(ref material, cast #bit(MaterialParam, track.param), try valueAt(ref track.curve, sample.frame))
            }

        case .Visibility:
            for ref track in .tracks
            {
                visible = (try valueAt(ref track.curve, sample.frame)) >= 0.5 ? 0 : 1
            }
        }

        for ref sampler, index in samplers
        {
            if sampler.components > deref budget
            {
                fail limitError("Blender animation exceeds the baked value limit")
            }

            deref budget -= sampler.components
            sampler.times.add(sample.time)
            let path = .paths[index]
            switch path
            {
            case .Visibility:       sampler.values.add(visible)
            case .VerticalFov:      sampler.values.add(camera.verticalFov.radians)
            case .NearPlane:        sampler.values.add(camera.nearPlane)
            case .FarPlane:         sampler.values.add(camera.farPlane)
            case .XMagnify:         sampler.values.add(camera.xMagnify)
            case .YMagnify:         sampler.values.add(camera.yMagnify)
            case .XShift:           sampler.values.add(camera.xShift)
            case .YShift:           sampler.values.add(camera.yShift)
            case .LightColor:       sampler.values.add([light.color.x, light.color.y, light.color.z])
            case .LightIntensity:   sampler.values.add(light.intensity)
            case .LightRange:       sampler.values.add(light.range)
            case .LightRadius:      sampler.values.add(light.radius)
            case .LightWidth:       sampler.values.add(light.width)
            case .LightHeight:      sampler.values.add(light.height)
            case .InnerConeAngle:   sampler.values.add(light.innerConeAngle.radians)
            case .OuterConeAngle:   sampler.values.add(light.outerConeAngle.radians)
            case .AngularDiameter:  sampler.values.add(light.angularDiameter.radians)
            case .BaseColor:
                sampler.values.add([material.baseColor.x, material.baseColor.y,
                                    material.baseColor.z, material.baseColor.w])

            case .Emissive:
                sampler.values.add([material.emissive.x, material.emissive.y, material.emissive.z])

            case .Metallic:           sampler.values.add(material.metallic)
            case .Roughness:          sampler.values.add(material.roughness)
            case .Ior:                sampler.values.add(material.ior)
            case .EmissiveStrength:   sampler.values.add(material.emissiveStrength)
            case .Transmission:       sampler.values.add(material.transmission)
            case .Clearcoat:          sampler.values.add(material.clearcoat.factor)
            case .ClearcoatRoughness: sampler.values.add(material.clearcoat.roughness)
            case .Specular:           sampler.values.add(material.specular.factor)
            case .NormalScale:        sampler.values.add(material.normalScale)
            default:                  Swag.assert(false, "a data-block motion drives no such property")
            }
        }
    }
}

// Follows the same clamps and scales as the static conversion of the Principled socket.
private func assignMaterial(material: *Material, param: MaterialParam, value: f32)
{
    // An Emission shader imports as an unlit material whose emission is its color.
    let unlit = material.unlit
    switch param
    {
    case .BaseRed:
        material.baseColor.x = value
        if unlit
        {
            material.emissive.x = value
        }

    case .BaseGreen:
        material.baseColor.y = value
        if unlit
        {
            material.emissive.y = value
        }

    case .BaseBlue:
        material.baseColor.z = value
        if unlit
        {
            material.emissive.z = value
        }

    case .Alpha:              material.baseColor.w = Math.clamp(value, 0, 1)
    case .Metallic:           material.metallic = Math.clamp(value, 0, 1)
    case .Roughness:          material.roughness = Math.clamp(value, 0, 1)
    case .Ior:                material.ior = Math.max(1, value)
    case .EmissionRed:        material.emissive.x = value
    case .EmissionGreen:      material.emissive.y = value
    case .EmissionBlue:       material.emissive.z = value
    case .EmissionStrength:   material.emissiveStrength = Math.max(0, value)
    case .Transmission:       material.transmission = Math.clamp(value, 0, 1)
    case .Clearcoat:          material.clearcoat.factor = Math.clamp(value, 0, 1)
    case .ClearcoatRoughness: material.clearcoat.roughness = Math.clamp(value, 0, 1)
    case .Specular:           material.specular.factor = Math.clamp(value, 0, 1) * 2
    case .NormalStrength:     material.normalScale = Math.max(0, value)
    }
}
