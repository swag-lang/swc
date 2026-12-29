#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// Rotations between two keyframes stay under these angles, in degrees. A turn about one axis is
// what a spherical blend follows, up to half a turn; any other motion is only approximated by it.
private const AxisStep      = 90_f64
private const CompositeStep = 5_f64

// Keyframes added between the samples of one transform at most.
private const MaxAddedKeys = 65536_u64

private enum XformKind: u8
{
    Translate
    Rotate
    Orient
    Scale
    Matrix
}

// One operation of a transform stack.
private struct XformOp
{
    #[Swag.View]
    property: *const Property
    kind:     XformKind
    axes:     string     // Axes of a translation, rotation or scale, in their order in the value.
    inverted: bool
}

private impl XformOp
{
    // Returns the three factors or offsets at `code`, `neutral` on the axes the operation leaves.
    mtd const components(code, neutral: f64)->[3] f64
    {
        var result: #returntype = [neutral, neutral, neutral]
        let numbers = .property.numbersAt(code)
        if numbers.count != .axes.count
        {
            return result
        }

        for axis, index in cast([..] const u8, .axes) where Math.isFinite(numbers[index])
        {
            result[axis - 'X'] = numbers[index]
        }

        return result
    }

    mtd const translation(code: f64)->[3] f64
    {
        var result = .components(code, 0)
        for ref offset in result where .inverted
        {
            deref offset = -deref offset
        }

        return result
    }

    mtd const scale(code: f64)->[3] f64
    {
        var result = .components(code, 1)
        for ref factor in result where .inverted and deref factor != 0
        {
            deref factor = 1 / deref factor
        }

        return result
    }

    mtd const rotation(code: f64)->Rotation
    {
        var result: Rotation
        let numbers = .property.numbersAt(code)
        if .kind == .Orient and numbers.count == 4
        {
            result = Rotation{numbers[0], numbers[1], numbers[2], numbers[3]}.normalized()
        }
        else if .kind == .Rotate and numbers.count == .axes.count
        {
            // `rotateXYZ` turns about X first.
            for axis, index in cast([..] const u8, .axes) where Math.isFinite(numbers[index])
            {
                let angle = numbers[.axes.count == 3 ? axis - 'X' : index]
                result = Rotation.ofAxis(axis - 'X', angle).multiplied(result)
            }
        }

        return .inverted ? result.conjugate() : result
    }

    mtd const matrix(code: f64)->Affine
    {
        switch .kind
        {
        case .Translate:       return Affine.ofPlacement({translation: .translation(code)})
        case .Scale:           return Affine.ofPlacement({scale: .scale(code)})
        case .Rotate, .Orient: return Affine.ofPlacement({rotation: .rotation(code)})
        case .Matrix:          break
        }

        var result  = Affine.Identity
        let numbers = .property.numbersAt(code)
        for row in 4 where numbers.count == 16
        {
            for column in 3
            {
                result.m[row, column] = numbers[row * 4 + column]
            }
        }

        return .inverted ? result.inverted() : result
    }

    // Returns the angle in degrees the operation turns by between two times, whole turns included.
    mtd const sweep(start, end: f64)->f64
    {
        if .kind != .Rotate
        {
            return .kind == .Orient ? .rotation(start).degreesTo(.rotation(end)) : 0
        }

        let first  = .property.numbersAt(start)
        let last   = .property.numbersAt(end)
        var result = 0_f64
        for angle, index in first where index < last.count
        {
            result += Math.abs(last[index] - angle)
        }

        return Math.isFinite(result) ? result : 0
    }
}

// The transform a prim gives itself, relative to its parent.
struct LocalTransform
{
    private ops:         Array!{XformOp}     // Outermost first: the last one applies to points first.
    resetsStack:         bool     // Whether the prim ignores the transforms of its ancestors.
    private isPlacement: bool     // Whether the operations are translations, then rotations, then scales.
}

// The keyframes of a transform, for the channels it needs.
struct TransformKeys
{
    translation: AnimationSampler     // Each one without keyframes when nothing drives it.
    rotation:    AnimationSampler
    scale:       AnimationSampler
}

private struct XformType
{
    name: string
    kind: XformKind
    axes: string
}

private const XformTypes: [19] XformType = [
    {"translate", .Translate, "XYZ"}, {"translateX", .Translate, "X"}, {"translateY", .Translate, "Y"},
    {"translateZ", .Translate, "Z"}, {"scale", .Scale, "XYZ"}, {"scaleX", .Scale, "X"},
    {"scaleY", .Scale, "Y"}, {"scaleZ", .Scale, "Z"}, {"rotateX", .Rotate, "X"},
    {"rotateY", .Rotate, "Y"}, {"rotateZ", .Rotate, "Z"}, {"rotateXYZ", .Rotate, "XYZ"},
    {"rotateXZY", .Rotate, "XZY"}, {"rotateYXZ", .Rotate, "YXZ"}, {"rotateYZX", .Rotate, "YZX"},
    {"rotateZXY", .Rotate, "ZXY"}, {"rotateZYX", .Rotate, "ZYX"}, {"orient", .Orient, ""},
    {"transform", .Matrix, ""}]

impl LocalTransform
{
    // Reads the transform stack of `prim`. An operation without a value or of an unknown type does
    // nothing, as in OpenUSD.
    func read(prim: *const Prim)->LocalTransform
    {
        const Prefix  = "xformOp:"
        const Inverse = "!invert!"
        var result: #returntype
        let order = prim.property("xformOpOrder")?.valueAt(0)
        if order == null
        {
            result.isPlacement = true
            return result
        }

        for ref entry in order.strings
        {
            var name = entry.toString()
            if name == "!resetXformStack!"
            {
                result.resetsStack = true
                result.ops.clear()
                continue
            }

            let inverted = Utf8.startsWith(name, Inverse)
            if inverted
            {
                name = name[Inverse.count to]
            }

            let property = prim.property(name)
            if property == null or not Utf8.startsWith(name, Prefix)
            {
                continue
            }

            var end = cast(u64, Prefix.count)
            while end < name.count and name[end] != ':'
            {
                end += 1
            }

            for type in XformTypes where type.name == name[Prefix.count until end]
            {
                result.ops.add(XformOp{property, type.kind, type.axes, inverted})
                break
            }
        }

        // Rotations and orientations count as one stage.
        var stage = 0_u32
        result.isPlacement = true
        for op in result.ops
        {
            let next = op.kind == .Translate ? 0_u32 : op.kind == .Scale ? 2_u32 : 1_u32
            if op.kind == .Matrix or next < stage
            {
                result.isPlacement = false
            }

            stage = next
        }

        return result
    }

    mtd const isIdentity()->bool => .ops.isEmpty()

    mtd const matrixAt(code: f64)->Affine
    {
        var result = Affine.Identity
        for op in .ops
        {
            result = op.matrix(code).multiplied(result)
        }

        return result
    }

    // Returns the transform at `code` as a translation, a rotation and a scale. `isExact` is false
    // when they cannot hold it.
    mtd const placementAt(code: f64)->struct { placement: Placement, isExact: bool }
    {
        if not .isPlacement
        {
            return .matrixAt(code).decomposed()
        }

        var result: #returntype
        result.isExact = true
        for op in .ops
        {
            switch op.kind
            {
            case .Translate:
                let offset = op.translation(code)
                for axis in 3
                {
                    result.placement.translation[axis] += offset[axis]
                }

            case .Scale:
                let factor = op.scale(code)
                for axis in 3
                {
                    result.placement.scale[axis] *= factor[axis]
                }

            default:
                result.placement.rotation = result.placement.rotation.multiplied(op.rotation(code))
            }
        }

        return result
    }

    mtd const isAnimated()->bool
    {
        for op in .ops where op.property.sampleCount() > 1
        {
            return true
        }

        return false
    }

    // Returns the keyframes that reproduce the animated operations, in the seconds of `builder`.
    //
    // A stack of the scene's own form keeps the samples of each operation in its channel. Any other
    // one is evaluated whole wherever one of its operations has a sample. Rotations get keyframes in
    // between, as USD blends angles and matrices where the scene blends rotations.
    mtd const keys(builder: *const SceneBuilder)->TransformKeys fail
    {
        var result: #returntype
        if .isPlacement
        {
            let moves = .keyTimes(.Translate, .Translate)
            let turns = .keyTimes(.Rotate, .Orient)
            let grows = .keyTimes(.Scale, .Scale)
            try .addKeys(builder, moves, ref result.translation, .Translation)
            try .addKeys(builder, turns, ref result.rotation, .Rotation)
            try .addKeys(builder, grows, ref result.scale, .Scale)
            return result
        }

        let times = .keyTimes(.Translate, .Matrix)
        try .addKeys(builder, times, ref result.translation, .Translation)
        try .addKeys(builder, times, ref result.rotation, .Rotation)
        try .addKeys(builder, times, ref result.scale, .Scale)
        return result
    }

    // Returns the time codes, increasing, where the operations of kinds `first` to `last` need a
    // keyframe; empty when none of them is animated.
    private mtd const keyTimes(first, last: XformKind)->Array!{f64}
    {
        var samples: Array!{f64}
        var axisOps = 0_u64
        var others  = 0_u64
        for op in .ops where op.kind >= first and op.kind <= last
        {
            if op.kind == .Rotate and op.axes.count == 1
            {
                axisOps += 1
            }
            else if op.kind != .Orient or not .isPlacement
            {
                others += 1
            }

            if op.property.sampleCount() > 1
            {
                samples.add(op.property.samples.times[0 until op.property.sampleCount()])
            }
        }

        samples.sort()
        let step  = .isPlacement and others == 0 and axisOps <= 1 ? AxisStep : CompositeStep
        var result: #returntype
        var added = 0_u64
        for time in samples where Math.isFinite(time) and (result.isEmpty() or time > result.back())
        {
            if not result.isEmpty()
            {
                let previous = result.back()
                var sweep    = 0_f64
                for op in .ops where op.kind >= first and op.kind <= last
                {
                    sweep += op.sweep(previous, time)
                }

                let budget = MaxAddedKeys - added
                let parts  = cast(u64, Math.clamp(Math.ceil(sweep / step), 1_f64, cast(f64, budget + 1)))
                for part in 1 until parts
                {
                    result.add(previous + (time - previous) * cast(f64, part) / cast(f64, parts))
                }

                added += parts - 1
            }

            result.add(time)
        }

        return result
    }

    // Evaluates one channel at `codes` into `sampler`, left empty when the value never changes.
    private mtd const addKeys(builder: *const SceneBuilder, codes: Array!{f64}, sampler: *AnimationSampler, path: AnimationPath) fail
    {
        if codes.isEmpty()
        {
            return
        }

        var previous: Rotation
        var varies:   bool
        sampler.components = path == .Rotation ? 4 : 3
        for code, index in codes
        {
            if index % 1024 == 1023
            {
                try checkImportCancellation("USD")
            }

            // Two time codes can round to the same second.
            let seconds = builder.seconds(code)
            if not Math.isFinite(seconds) or (not sampler.times.isEmpty() and seconds <= sampler.times.back())
            {
                continue
            }

            let placement = .placementAt(code).placement
            if path == .Rotation
            {
                // The sign of a quaternion is free: keep it on the side of the previous keyframe.
                let aligned = placement.rotation.dot(previous) < 0 ? placement.rotation.negated() : placement.rotation
                previous = aligned
                for value in [aligned.x, aligned.y, aligned.z, aligned.w]
                {
                    sampler.values.add(cast(f32, value))
                }
            }
            else
            {
                let vector = path == .Scale ? placement.scaleVector() : placement.translationVector()
                if not vector.isFinite()
                {
                    continue
                }

                sampler.values.add(vector.x)
                sampler.values.add(vector.y)
                sampler.values.add(vector.z)
            }

            sampler.times.add(seconds)
            let last = sampler.values.count - sampler.components
            for component in sampler.components where sampler.values[last + component] != sampler.values[component]
            {
                varies = true
            }
        }

        if not varies
        {
            sampler.times.clear()
            sampler.values.clear()
        }
    }
}
