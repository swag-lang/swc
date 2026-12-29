#global namespace Blender

using Core, Core.Math

// Conversion from radiometric watts to a nominal photometric power at the standard
// 555 nm reference. Blender light colors are still kept independently as linear RGB.
const LumensPerWatt = 683_f32

// The stored values of a camera or light data-block that its conversion reads. Animation
// overwrites some of them and converts again, so both follow the same rules.
enum ViewParam
{
    Lens
    SensorWidth
    SensorHeight
    ShiftX
    ShiftY
    ClipStart
    ClipEnd
    OrthoScale
    Red
    Green
    Blue
    Energy
    Exposure
    Radius
    SpotSize
    SpotBlend
    AreaSize
    AreaSizeY
    SunAngle
    Cutoff
}

const ViewParamCount = 20_u64

struct ViewSource
{
    address:   u64
    values:    [ViewParamCount] f32
    kind:      u64
    sensorFit: u64
    areaShape: u64
    mode:      u64
    name:      String
    areaScale: [2] f32 = [1, 1]     // Scale of the objects that place an area light, along its two sides.
}

struct ViewObjects
{
    #[Swag.View]
    document:        *const Document
    unit:            f32 = 1
    aspect:          f32 = 1
    cameraSources:   Array!{ViewSource}     // One per camera of the scene, in its order.
    lightSources:    Array!{ViewSource}
    private cameras: HashTable!{u64, u32}
    private lights:  HashTable!{u64, u32}
    private claimed: Array!{bool}     // Lights whose scale an object has set.
}

impl ViewObjects
{
    mtd sceneAspect(scene: Record) fail
    {
        if let field = .document.schema.find(scene.structure, "r")
        {
            let render      = try .document.embedded(scene, deref field)
            let width       = try .document.numberIf(render, "xsch", 1920)
            let height      = try .document.numberIf(render, "ysch", 1080)
            let pixelWidth  = try .document.floatIf(render, "xasp", 1)
            let pixelHeight = try .document.floatIf(render, "yasp", 1)
            let ratio       = (cast(f64, width) * pixelWidth) / (cast(f64, height) * pixelHeight)
            if ratio > 0 and ratio <= Swag.F32.Max
            {
                .aspect = cast(f32, ratio)
            }
        }
    }

    mtd camera(address: u64, scene: *Scene)->u32 fail
        where ends .cameraSources
        where ends scene.cameras
        where ends scene.ignoredExtensions
    {
        if let known = .cameras.tryFind(address)
        {
            return known.value
        }

        let block = try .document.requireBlock(address)
        if block.code == #run blockCode("ID")
        {
            scene.noteIgnored("Blender linked libraries")
            return NoCamera
        }

        let data = try .document.record(block, "Camera")
        let kind = try .document.numberIf(data, "type")
        if kind > 1
        {
            scene.noteIgnored("Blender panoramic and custom cameras")
            return NoCamera
        }

        var source = ViewSource{address: address,
                                kind: kind,
                                sensorFit: try .document.numberIf(data, "sensor_fit"),
                                name: try .document.idName(data)}
        try .readParam(ref source, data, .Lens, "lens", 50)
        try .readParam(ref source, data, .SensorWidth, "sensor_x", 36)
        try .readParam(ref source, data, .SensorHeight, "sensor_y", 24)
        try .readParam(ref source, data, .ShiftX, "shiftx", 0)
        try .readParam(ref source, data, .ShiftY, "shifty", 0)
        try .readParam(ref source, data, .ClipStart, "clipsta", 0.1)
        try .readParam(ref source, data, .ClipEnd, "clipend", 1000)
        try .readParam(ref source, data, .OrthoScale, "ortho_scale", 6)

        let camera = try .convertCamera(source)
        let index  = cast(u32, scene.cameras.count)
        scene.cameras.add(camera)
        .cameras.add(address, index)
        .cameraSources.add(#move source)
        return index
    }

    mtd const convertCamera(source: ViewSource)->Camera fail
    {
        func value(source: ViewSource, param: ViewParam)->f32 => source.values[cast(u64, param)]

        let fit        = source.sensorFit
        let horizontal = fit == 1 or (fit == 0 and .aspect >= 1)
        let xFit       = horizontal ? 1_f32 : 1 / .aspect
        let yFit       = horizontal ? .aspect : 1_f32
        var camera     = Camera{name: source.name, aspect: .aspect}
        camera.nearPlane = value(source, .ClipStart) * .unit
        camera.farPlane  = value(source, .ClipEnd) * .unit
        if camera.nearPlane <= 0 or camera.farPlane <= camera.nearPlane
        {
            fail invalidError("Blender camera has invalid clipping planes")
        }

        camera.xShift = value(source, .ShiftX) * 2 * xFit
        camera.yShift = value(source, .ShiftY) * 2 * yFit
        if source.kind == 1
        {
            let scale = value(source, .OrthoScale) * .unit / 2
            if scale <= 0
            {
                fail invalidError("Blender orthographic camera has an invalid scale")
            }

            camera.kind     = .Orthographic
            camera.xMagnify = scale / xFit
            camera.yMagnify = scale / yFit
        }
        else
        {
            let lens   = value(source, .Lens)
            let sensor = fit == 2 ? value(source, .SensorHeight) : value(source, .SensorWidth)
            if lens <= 0 or sensor <= 0
            {
                fail invalidError("Blender perspective camera has an invalid lens or sensor")
            }

            camera.verticalFov = Angle.fromRadians(2 * Math.atan(sensor / (2 * lens * yFit)))
        }

        return camera
    }

    mtd light(address: u64, scene: *Scene)->u32 fail
        where ends .lightSources
        where ends scene.ignoredExtensions
        where ends scene.lights
    {
        if let known = .lights.tryFind(address)
        {
            return known.value
        }

        let block = try .document.requireBlock(address)
        if block.code == #run blockCode("ID")
        {
            scene.noteIgnored("Blender linked libraries")
            return NoLight
        }

        let data = try .document.record(block, "Lamp")
        var source = ViewSource{address: address,
                                kind: try .document.numberIf(data, "type"),
                                mode: try .document.numberIf(data, "mode"),
                                areaShape: try .document.numberIf(data, "area_shape"),
                                name: try .document.idName(data)}
        try .readParam(ref source, data, .Red, "r", 1)
        try .readParam(ref source, data, .Green, "g", 1)
        try .readParam(ref source, data, .Blue, "b", 1)
        try .readParam(ref source, data, .Energy, "energy_new", try .document.floatIf(data, "energy", 10))
        try .readParam(ref source, data, .Exposure, "exposure", 0)
        try .readParam(ref source, data, .Radius, "radius", 0)
        try .readParam(ref source, data, .SpotSize, "spotsize", Math.ConstF32.Pi / 4)
        try .readParam(ref source, data, .SpotBlend, "spotblend", 0.15)
        try .readParam(ref source, data, .AreaSize, "area_size", 0.25)
        try .readParam(ref source, data, .AreaSizeY, "area_sizey", 0.25)
        try .readParam(ref source, data, .SunAngle, "sun_angle", 0)
        if source.kind == 4 and try .document.floatIf(data, "area_spread", Math.ConstF32.Pi) < Math.ConstF32.Pi - 0.01
        {
            scene.noteIgnored("Blender area light spread")
        }
        try .readParam(ref source, data, .Cutoff, "att_dist", try .document.floatIf(data, "dist", 0))
        if .document.versionOf(data) < 280
        {
            modernizeLamp(ref source)
        }

        if source.kind != 0 and source.kind != 1 and source.kind != 2 and source.kind != 4
        {
            scene.noteIgnored("Blender legacy light types")
            return NoLight
        }

        let light = try .convertLight(source)
        let index = cast(u32, scene.lights.count)
        scene.lights.add(light)
        .lights.add(address, index)
        .lightSources.add(#move source)
        return index
    }

    mtd const convertLight(source: ViewSource)->Light fail
    {
        func value(source: ViewSource, param: ViewParam)->f32 => source.values[cast(u64, param)]

        var light = Light{name: source.name}
        light.color = {Math.max(0, value(source, .Red)),
                       Math.max(0, value(source, .Green)),
                       Math.max(0, value(source, .Blue))}
        let exposure = Math.clamp(value(source, .Exposure), -32, 32)
        let power    = Math.max(0, value(source, .Energy)) * Math.pow(2_f32, exposure) * LumensPerWatt
        if not Math.isFinite(power)
        {
            fail invalidError("Blender light power is not finite")
        }

        if source.mode & (1 << 20)
        {
            light.range = Math.max(0, value(source, .Cutoff)) * .unit
        }

        let radius = Math.max(0, value(source, .Radius)) * .unit
        switch source.kind
        {
        case 0:
            light.radius = radius

        case 1:
            light.kind            = .Directional
            light.intensity       = power
            light.angularDiameter = Angle.fromRadians(Math.max(0, value(source, .SunAngle)))

        case 2:
            light.kind   = .Spot
            light.radius = radius
            let outer = Math.clamp(value(source, .SpotSize) / 2, 1e-4, Math.ConstF32.Pi / 2)
            let blend = Math.clamp(value(source, .SpotBlend), 0, 1)
            light.outerConeAngle = Angle.fromRadians(outer)
            light.innerConeAngle = Angle.fromRadians(outer * (1 - blend))

        default:
            let shape  = source.areaShape
            let sizeX  = Math.max(0, value(source, .AreaSize))
            let sizeY  = shape == 1 or shape == 5 ? Math.max(0, value(source, .AreaSizeY)) : sizeX
            let width  = sizeX * source.areaScale[0] * .unit
            let height = sizeY * source.areaScale[1] * .unit
            if shape == 4 or shape == 5
            {
                light.kind   = .Disk
                light.radius = Math.sqrt(width * height) / 2
            }
            else
            {
                light.kind   = .Rect
                light.width  = width
                light.height = height
            }
        }

        // Blender renders in its own units whatever the scene's unit scale says. Lengths are
        // scaled by `unit`, so the flux of a light at a distance follows its square. The
        // illuminance of a sun does not depend on any length.
        if light.kind == .Spot
        {
            // Blender's cone only masks a point light: it does not concentrate the flux.
            light.intensity = power * .unit * .unit / (4 * Math.ConstF32.Pi)
        }
        else if light.kind != .Directional
        {
            light.setPower(power * .unit * .unit)
        }

        if not Math.isFinite(light.intensity)
        {
            fail invalidError("Blender light intensity is not finite")
        }

        return light
    }

    // Lamps before 2.80 hold an energy without unit, which Blender turns into watts when it
    // opens the file. A hemisphere lamp, which no longer exists, becomes a sun.
    private func modernizeLamp(source: *ViewSource)
    {
        if source.kind == 3
        {
            source.kind = 1
        }

        let energy = cast(u64, ViewParam.Energy)
        switch source.kind
        {
        case 0:  source.values[energy] *= 100
        case 2:  source.values[energy] *= 100
        case 4:  source.values[energy] *= 25 * Math.ConstF32.Pi
        default: break
        }
    }

    private mtd const readParam(source: *ViewSource, data: Record, param: ViewParam, field: string, fallback: f32) fail
    {
        source.values[cast(u64, param)] = try .document.floatIf(data, field, fallback)
    }

    // Blender multiplies the sides of an area light by the scale of its object, and keeps its
    // power. Returns the light that has the given scale: `light` itself for its first object, and
    // one more light for each other scale of the same data-block.
    mtd scaledLight(light: u32, width, height: f32, scene: *Scene)->u32 fail
    {
        // A rotation leaves a unit scale a rounding away from one.
        func snapped(value: f32)->f32 => Math.abs(value - 1) <= 1e-5 ? 1_f32 : value
        .claimed.resize(scene.lights.count)
        let scale: [2] f32 = [snapped(width), snapped(height)]
        func same(left, right: [2] f32)->bool
            => Math.abs(left[0] - right[0]) <= 1e-4 * Math.abs(left[0]) and Math.abs(left[1] - right[1]) <= 1e-4 * Math.abs(left[1])

        if .claimed[light]
        {
            for ref source, index in .lightSources
            {
                if source.address == .lightSources[light].address and same(source.areaScale, scale)
                {
                    return cast(u32, index)
                }
            }
        }

        var source = .lightSources[light]
        source.areaScale = scale
        let converted = try .convertLight(source)
        if not .claimed[light]
        {
            .claimed[light]      = true
            .lightSources[light] = #move source
            scene.lights[light]  = converted
            return light
        }

        scene.lights.add(converted)
        .lightSources.add(#move source)
        .claimed.add(true)
        return cast(u32, scene.lights.count - 1)
    }
}
