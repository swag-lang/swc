#global namespace Blender

using Core, Core.Math

enum MotionProperty
{
    Location
    DeltaLocation
    Rotation
    DeltaRotation
    Scale
    DeltaScale
    Shape
}

struct MotionTrack
{
    property: MotionProperty
    curve: FCurve
}

struct NodeMotion
{
    node: u32
    path: AnimationPath
    tracks: Array!{MotionTrack}
}

impl NodeMotion
{
    mtd const bake(basis: TransformValues, weights: [..] const f32, start, stop, secondsPerFrame: f64,
                   budget: *u64)->AnimationSampler fail
    {
        let components = .path == .Weights ? cast(u32, weights.count) : .path.components()
        var result = AnimationSampler{components: components}
        if not components
        {
            return result
        }

        var frames: Array!{f64}
        frames.add(start)
        frames.add(stop)
        var holds, varies, hasBezier: bool
        for ref track in .tracks
        {
            for ref key, index in track.curve.keys
            {
                frames.add(key.point.frame)
                if index + 1 < track.curve.keys.count
                {
                    if key.interpolation == HoldInterpolation
                    {
                        holds = true
                    }
                    else
                    {
                        varies = true
                        hasBezier = hasBezier or key.interpolation == BezierInterpolation
                    }
                }
            }
        }

        frames.sort()
        // True held curves can use Prism's Step interpolation. A mixed sampler instead has
        // samples immediately on either side of a discontinuity.
        result.interpolation = varies ? .Linear : .Step
        var previous = start
        try .appendSample(ref result, basis, weights, start, 0, budget)
        for frame in frames where frame > previous
        {
            let time = cast(f32, (frame - start) * secondsPerFrame)
            if not Math.isFinite(time)
            {
                fail invalidError("Blender animation duration is not finite")
            }

            var steps = hasBezier or (.path == .Rotation and varies) ? Math.ceil((frame - previous) * 2) : 1_f64
            if .path == .Rotation and basis.rotationMode != 0 and varies
            {
                var swing = 0_f64
                for ref track in .tracks
                {
                    if basis.rotationMode != -1 or track.curve.component == 0
                    {
                        swing += Math.abs(track.curve.sample(frame) - track.curve.sample(previous))
                    }
                }

                steps = Math.max(steps, Math.ceil(swing / (Math.ConstF64.Pi / 4)))
            }

            if steps > cast(f64, deref budget / components)
            {
                fail limitError("Blender animation exceeds the baked value limit")
            }

            for step in 1 until cast(u64, steps)
            {
                let key = previous + (frame - previous) * (cast(f64, step) / steps)
                let seconds = cast(f32, (key - start) * secondsPerFrame)
                try .appendSample(ref result, basis, weights, key, seconds, budget)
            }

            if holds and varies and time > 0
            {
                let predecessor = cast #bit(f32, cast #bit(u32, time) - 1)
                let before = Math.min(start + cast(f64, predecessor) / secondsPerFrame,
                                      frame - Math.abs(frame - previous) * 1e-12)
                try .appendSample(ref result, basis, weights, before, predecessor, budget)
            }

            try .appendSample(ref result, basis, weights, frame, time, budget)
            previous = frame
        }

        return result
    }

    private mtd const appendSample(output: *AnimationSampler, basis: TransformValues, weights: [..] const f32,
                                  frame: f64, time: f32, budget: *u64) fail
    {
        if output.times.count and time <= output.times.back()
        {
            return
        }

        if output.components > deref budget
        {
            fail limitError("Blender animation exceeds the baked value limit")
        }

        deref budget -= output.components
        output.times.add(time)
        if .path == .Weights
        {
            let offset = output.values.count
            output.values.add(weights)
            for ref track in .tracks
            {
                output.values[offset + track.curve.component] = try valueAt(ref track.curve, frame)
            }
        }
        else
        {
            var values = basis
            for ref track in .tracks
            {
                let value = try valueAt(ref track.curve, frame)
                let index = track.curve.component
                switch track.property
                {
                case .Location:      assignComponent(ref values.location, index, value)
                case .DeltaLocation: assignComponent(ref values.deltaLocation, index, value)
                case .Scale:         assignComponent(ref values.scale, index, value)
                case .DeltaScale:    assignComponent(ref values.deltaScale, index, value)
                case .Rotation:      values.orientation[index] = value
                case .DeltaRotation: values.deltaRotation[index] = value
                case .Shape:         Swag.assert(false, "shape weights use a separate sampler")
                }
            }

            if .path == .Rotation
            {
                let result = values.rotation()
                output.values.add([result.x, result.y, result.z, result.w])
            }
            else
            {
                let result = .path == .Translation ? values.translation() : values.scaled()
                if not result.isFinite()
                {
                    fail invalidError("Blender animated transform is not finite")
                }

                output.values.add([result.x, result.y, result.z])
            }
        }

        if output.times.count % 4096 == 0
        {
            try checkImportCancellation("Blender")
        }
    }
}

private func valueAt(curve: *const FCurve, frame: f64)->f32 fail
{
    let value = cast(f32, curve.sample(frame))
    if not Math.isFinite(value)
    {
        fail invalidError("Blender animation value is outside the finite float range")
    }

    return value
}

private func assignComponent(vector: *Vector3, index: u64, value: f32)
{
    switch index
    {
    case 0: vector.x = value
    case 1: vector.y = value
    case 2: vector.z = value
    }
}
