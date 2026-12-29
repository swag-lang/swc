#global namespace Blender

using Core, Core.Math

// Conversion from radiometric watts to a nominal photometric power at the standard
// 555 nm reference. Blender light colors are still kept independently as linear RGB.
private const LumensPerWatt = 683_f32

struct ViewObjects
{
    document:        *const Document
    unit:            f32 = 1
    aspect:          f32 = 1
    private cameras: HashTable!{u64, u32}
    private lights:  HashTable!{u64, u32}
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

        let fit        = try .document.numberIf(data, "sensor_fit")
        let horizontal = fit == 1 or (fit == 0 and .aspect >= 1)
        let xFit       = horizontal ? 1_f32 : 1 / .aspect
        let yFit       = horizontal ? .aspect : 1_f32
        var camera     = Camera{name: try .document.idName(data), aspect: .aspect}
        camera.nearPlane = try .document.floatIf(data, "clipsta", 0.1) * .unit
        camera.farPlane  = try .document.floatIf(data, "clipend", 1000) * .unit
        if camera.nearPlane <= 0 or camera.farPlane <= camera.nearPlane
        {
            fail invalidError("Blender camera has invalid clipping planes")
        }

        camera.xShift = try .document.floatIf(data, "shiftx", 0) * 2 * xFit
        camera.yShift = try .document.floatIf(data, "shifty", 0) * 2 * yFit
        if kind == 1
        {
            let scale = try .document.floatIf(data, "ortho_scale", 6) * .unit / 2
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
            let lens   = try .document.floatIf(data, "lens", 50)
            let sensor = fit == 2 ? try .document.floatIf(data, "sensor_y", 24)
                         : try .document.floatIf(data, "sensor_x", 36)
            if lens <= 0 or sensor <= 0
            {
                fail invalidError("Blender perspective camera has an invalid lens or sensor")
            }

            camera.verticalFov = Angle.fromRadians(2 * Math.atan(sensor / (2 * lens * yFit)))
        }

        let index = cast(u32, scene.cameras.count)
        scene.cameras.add(#move camera)
        .cameras.add(address, index)
        return index
    }

    mtd light(address: u64, scene: *Scene)->u32 fail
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

        let data  = try .document.record(block, "Lamp")
        let kind  = try .document.numberIf(data, "type")
        let mode  = try .document.numberIf(data, "mode")
        var light = Light{name: try .document.idName(data)}
        light.color = {Math.max(0, try .document.floatIf(data, "r", 1)),
                       Math.max(0, try .document.floatIf(data, "g", 1)),
                       Math.max(0, try .document.floatIf(data, "b", 1))}
        let storedEnergy = try .document.floatIf(data, "energy_new", try .document.floatIf(data, "energy", 10))
        let exposure     = Math.clamp(try .document.floatIf(data, "exposure", 0), -32, 32)
        let power        = Math.max(0, storedEnergy) * Math.pow(2_f32, exposure) * LumensPerWatt
        if not Math.isFinite(power)
        {
            fail invalidError("Blender light power is not finite")
        }

        if mode & (1 << 20)
        {
            light.range = Math.max(0, try .document.floatIf(data, "att_dist", try .document.floatIf(data, "dist", 0))) * .unit
        }

        let radius = Math.max(0, try .document.floatIf(data, "radius", 0)) * .unit
        switch kind
        {
        case 0:
            light.radius = radius

        case 1:
            light.kind            = .Directional
            light.intensity       = power
            light.angularDiameter = Angle.fromRadians(Math.max(0, try .document.floatIf(data, "sun_angle", 0)))

        case 2:
            light.kind   = .Spot
            light.radius = radius
            let outer = Math.clamp(try .document.floatIf(data, "spotsize", Math.ConstF32.Pi / 4) / 2,
                                   1e-4,
                                   Math.ConstF32.Pi / 2)
            let blend = Math.clamp(try .document.floatIf(data, "spotblend", 0.15), 0, 1)
            light.outerConeAngle = Angle.fromRadians(outer)
            light.innerConeAngle = Angle.fromRadians(outer * (1 - blend))

        case 4:
            let shape  = try .document.numberIf(data, "area_shape")
            let width  = Math.max(0, try .document.floatIf(data, "area_size", 0.25)) * .unit
            let height = shape == 1 or shape == 5 ?
                         Math.max(0, try .document.floatIf(data, "area_sizey", 0.25)) * .unit : width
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

        default:
            scene.noteIgnored("Blender legacy light types")
            return NoLight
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

        let index = cast(u32, scene.lights.count)
        scene.lights.add(#move light)
        .lights.add(address, index)
        return index
    }
}
