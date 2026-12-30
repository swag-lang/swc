#global #[Swag.StrictSafety]
#global private

using Swag

func expectCurveVec(actual, expected: Math.Vector2)
{
    Swag.require(actual.isEqualEpsilon(expected, 0.001))
}

func expectCurveRect(actual, expected: Math.Rectangle)
{
    Swag.require(actual.isEqualEpsilon(expected, 0.001))
}

#test
{
    let p0 = Math.Vector2{1, 2}
    let p1 = Math.Vector2{-3, 4}
    let p2 = Math.Vector2{5, -6}
    let p3 = Math.Vector2{7, 8}

    expectCurveVec(Math.Curve.evaluatePolynomial(p0, p1, p2, p3, 0), p3)
    expectCurveVec(Math.Curve.evaluatePolynomial(p0, p1, p2, p3, 1), {10, 8})
    expectCurveVec(Math.Curve.evaluatePolynomial(p0, p1, p2, p3, 2), {13, 28})
}

#test
{
    let start = Math.Vector2{0, 0}
    let ctrl  = Math.Vector2{10, 10}
    let end   = Math.Vector2{10, 0}

    expectCurveVec(Math.Curve.evaluateBezier(start, end, ctrl, 0), start)
    expectCurveVec(Math.Curve.evaluateBezier(start, end, ctrl, 0.5), {7.5, 5})
    expectCurveVec(Math.Curve.evaluateBezier(start, end, ctrl, 1), end)

    expectCurveRect(Math.Curve.bezierBounds(start, end, ctrl), {0, 0, 10, 5})
}

#test
{
    let start = Math.Vector2{0, 0}
    let ctrl  = Math.Vector2{5, -10}
    let end   = Math.Vector2{10, 0}

    expectCurveVec(Math.Curve.evaluateBezier(start, end, ctrl, 0.5), {5, -5})
    expectCurveRect(Math.Curve.bezierBounds(start, end, ctrl), {0, -5, 10, 5})
}

#test
{
    let start = Math.Vector2{0, 0}
    let ctrl1 = Math.Vector2{0, 10}
    let ctrl2 = Math.Vector2{10, 10}
    let end   = Math.Vector2{10, 0}

    expectCurveVec(Math.Curve.evaluateBezier(start, end, ctrl1, ctrl2, 0), start)
    expectCurveVec(Math.Curve.evaluateBezier(start, end, ctrl1, ctrl2, 0.5), {5, 7.5})
    expectCurveVec(Math.Curve.evaluateBezier(start, end, ctrl1, ctrl2, 1), end)

    expectCurveRect(Math.Curve.bezierBounds(start, end, ctrl1, ctrl2), {0, 0, 10, 7.5})
}

// Captured from a translated SVG contour, before tessellation and rasterization.
// Keep the input bits fixed so the check measures cubic accumulation, not coordinate transforms.
#[Swag.NoInline]
func capturedCubicPoint(start, end, ctrl1, ctrl2: Math.Vector2, t: f32)->Math.Vector2 => Math.Curve.evaluateBezier(start, end, ctrl1, ctrl2, t)

#test
{
    let start = Math.Vector2{cast #bit (f32, 0x42480000_u32), cast #bit (f32, 0x42A8004F_u32)}
    let end   = Math.Vector2{cast #bit (f32, 0x427001A4_u32), cast #bit (f32, 0x4293FF80_u32)}
    let ctrl1 = Math.Vector2{cast #bit (f32, 0x42480000_u32), cast #bit (f32, 0x429CF428_u32)}
    let ctrl2 = Math.Vector2{cast #bit (f32, 0x4259E952_u32), cast #bit (f32, 0x4293FF80_u32)}

    // The third and eighth of nine samples, with each product and sum rounded to f32.
    let third = capturedCubicPoint(start, end, ctrl1, ctrl2, cast #bit (f32, 0x3EAAAAAB_u32))
    Swag.require(cast #bit (u32, third.x) == 0x424D7647)
    Swag.require(cast #bit (u32, third.y) == 0x429DE7BC)

    let eighth = capturedCubicPoint(start, end, ctrl1, ctrl2, cast #bit (f32, 0x3F638E39_u32))
    Swag.require(cast #bit (u32, eighth.x) == 0x4268D0B0)
    Swag.require(cast #bit (u32, eighth.y) == 0x42945200)
}

// The closed form of every classic curve, kept here as the reference the preset table is checked
// against. These are the exact expressions the toolkit evaluated before curves became keys, so a
// preset that drifts from its published shape fails this file rather than a screen.
func referencePreset(preset: Math.CurvePreset, p: f32)->f32
{
    const Back      = 1.70158_f32
    const BackInOut = Back * 1.525

    const BounceSteepness = 7.5625_f32
    const BounceSegment   = 1 / 2.75_f32

    switch #complete preset
    {
    case .Linear:
        return p

    case .EaseIn:
        return p * p * p

    case .EaseOut:
        let q = 1 - p
        return 1 - q * q * q

    case .EaseInOut:
        return p * p * (3 - 2 * p)

    case .EaseInBack:
        return p * p * ((Back + 1) * p - Back)

    case .EaseOutBack:
        let q = p - 1
        return 1 + q * q * ((Back + 1) * q + Back)

    case .EaseInOutBack:
        if p < 0.5
        {
            let q = 2 * p
            return q * q * ((BackInOut + 1) * q - BackInOut) * 0.5
        }

        let q = 2 * p - 2
        return (q * q * ((BackInOut + 1) * q + BackInOut) + 2) * 0.5

    case .EaseOutElastic:
        if p <= 0 or p >= 1
        {
            return p
        }

        return Math.pow(2_f32, -10 * p) * Math.sin((10 * p - 0.75) * Math.ConstF32.TwoPi / 3) + 1

    case .EaseOutBounce:
        if p < BounceSegment
        {
            return BounceSteepness * p * p
        }

        if p < 2 * BounceSegment
        {
            let q = p - 1.5 * BounceSegment
            return BounceSteepness * q * q + 0.75
        }

        if p < 2.5 * BounceSegment
        {
            let q = p - 2.25 * BounceSegment
            return BounceSteepness * q * q + 0.9375
        }

        let q = p - 2.625 * BounceSegment
        return BounceSteepness * q * q + 0.984375
    }
}

// Every preset but the spring is piecewise polynomial of degree three or less, so the key form
// reproduces it exactly; the spring is sampled and only has to stay under a thousandth.
func presetTolerance(preset: Math.CurvePreset)->f32 => preset == .EaseOutElastic ? 0.001_f32 : 0.0001_f32

// Each preset draws the shape it is named for, all the way along.
#test
{
    const Samples = 256

    for preset in Math.CurvePreset
    {
        var named     = preset
        let tolerance = presetTolerance(preset)
        for step in Samples + 1
        {
            let p = cast(f32, step) / cast(f32, Samples)
            Swag.require(Math.isEqualEpsilon(named.evaluate(p), referencePreset(preset, p), tolerance))
        }
    }
}

// Every preset starts on zero, lands on one, and clamps rather than extrapolating outside.
#test
{
    for preset in Math.CurvePreset
    {
        let curve = Math.Curve.shared(preset)
        Swag.require(Math.isEqualEpsilon(curve.evaluateNormalized(0), 0, 0.0001))
        Swag.require(Math.isEqualEpsilon(curve.evaluateNormalized(1), 1, 0.0001))
        Swag.require(curve.evaluateNormalized(-4) == curve.evaluateNormalized(0))
        Swag.require(curve.evaluateNormalized(9) == curve.evaluateNormalized(1))
    }
}

// The curves chosen for overshoot really leave the unit interval, and the bounce really does not.
#test
{
    var back = Math.CurvePreset.EaseOutBack
    Swag.require(back.evaluate(0.7) > 1)

    var anticipate = Math.CurvePreset.EaseInBack
    Swag.require(anticipate.evaluate(0.3) < 0)

    var bounce = Math.CurvePreset.EaseOutBounce
    for step in 101
    {
        let value = bounce.evaluate(cast(f32, step) / 100)
        Swag.require(value >= 0 and value <= 1.0001)
    }
}

// A copy of a preset is an editable curve of its own, and editing it leaves the shared one alone.
#test
{
    var owned = Math.Curve.create(.Linear)
    Swag.require(owned.keys.count == 2)

    owned.keys[1].y = 4
    Swag.require(Math.isEqualEpsilon(owned.evaluateNormalized(0.5), 2, 0.0001))
    Swag.require(Math.isEqualEpsilon(Math.Curve.shared(.Linear).evaluateNormalized(0.5), 0.5, 0.0001))
}

// Keys land in abscissa order however they are added, and the returned index says where.
#test
{
    var curve: Math.Curve
    Swag.require(curve.isEmpty())
    Swag.require(curve.evaluateNormalized(0.5) == 0)

    let endIndex    = curve.addKey(1, 1)
    let startIndex  = curve.addKey(0, 0)
    let middleIndex = curve.addKey(0.5, 0.25)
    Swag.require(endIndex == 0)
    Swag.require(startIndex == 0)
    Swag.require(middleIndex == 1)
    Swag.require(curve.keys.count == 3)
    Swag.require(curve.keys[0].x == 0)
    Swag.require(curve.keys[1].x == 0.5)
    Swag.require(curve.keys[2].x == 1)

    // An abscissa edited past its neighbour is what 'sortKeys' exists for.
    curve.keys[0].x = 0.75
    curve.sortKeys()
    Swag.require(curve.keys[0].x == 0.5)
    Swag.require(curve.keys[2].x == 1)

    curve.removeKeyAt(1)
    Swag.require(curve.keys.count == 2)
    Swag.require(curve.keys[1].x == 1)

    curve.clear()
    Swag.require(curve.isEmpty())
}

// One curve carries several interpolations at once: a hold, a ramp, then a smooth arrival.
#test
{
    var curve: Math.Curve
    discard curve.addKey(0, 0, .Constant)
    discard curve.addKey(0.25, 0, .Linear)
    discard curve.addKey(0.75, 1, .Smooth)
    discard curve.addKey(1, 2)

    // The constant segment holds its own ordinate right up to the next key.
    Swag.require(curve.evaluateNormalized(0) == 0)
    Swag.require(curve.evaluateNormalized(0.2) == 0)

    // The straight segment is read by its chord.
    Swag.require(Math.isEqualEpsilon(curve.evaluateNormalized(0.5), 0.5, 0.0001))

    // The smoothstep segment is symmetric about its middle and flat at both of its ends, so it
    // leaves the first key behind its own chord and reaches the second one ahead of it.
    Swag.require(Math.isEqualEpsilon(curve.evaluateNormalized(0.875), 1.5, 0.0001))
    Swag.require(curve.evaluateNormalized(0.8) < 1.2)
    Swag.require(curve.evaluateNormalized(0.95) > 1.8)
    Swag.require(curve.evaluateNormalized(1) == 2)
}

// A key holding two different slopes breaks the curve into a corner instead of rounding it.
#test
{
    var broken: Math.Curve
    discard broken.addKey(0, 0)
    discard broken.addKey(0.5, 1)
    discard broken.addKey(1, 0)
    broken.setTangents(1, 4, -4)

    // The corner is the point both segments reach, and neither flattens onto it.
    Swag.require(Math.isEqualEpsilon(broken.evaluateNormalized(0.5), 1, 0.0001))
    let rising  = broken.evaluateNormalized(0.5) - broken.evaluateNormalized(0.45)
    let falling = broken.evaluateNormalized(0.55) - broken.evaluateNormalized(0.5)
    Swag.require(rising > 0.1)
    Swag.require(falling < -0.1)

    // Smoothing the same key replaces the corner with the chord slope of its neighbours, which is
    // flat here, so the middle key becomes the top of a rounded arch.
    broken.smoothTangents()
    Swag.require(broken.keys[1].inTangent == broken.keys[1].outTangent)
    Swag.require(Math.isEqualEpsilon(broken.keys[1].inTangent, 0, 0.0001))
    Swag.require(broken.evaluateNormalized(0.55) > broken.evaluateNormalized(0.65))
}

// Two keys at one abscissa are a vertical jump: the later one takes over from there on.
#test
{
    var stepped: Math.Curve
    discard stepped.addKey(0, 0, .Constant)
    discard stepped.addKey(0.5, 0, .Constant)
    discard stepped.addKey(0.5, 1, .Constant)
    discard stepped.addKey(1, 1, .Constant)

    Swag.require(stepped.evaluateNormalized(0.49) == 0)
    Swag.require(stepped.evaluateNormalized(0.5) == 1)
    Swag.require(stepped.evaluateNormalized(1) == 1)
}

// Retiming a key onto an existing vertical jump keeps the jump's insertion order.
#test
{
    var stepped: Math.Curve
    discard stepped.addKey(0, -1, .Constant)
    for value in 11
    {
        discard stepped.addKey(0.5, cast(f32, value), .Constant)
    }

    discard stepped.addKey(1, 11, .Constant)
    stepped.keys[12].x = 0.5

    stepped.sortKeys()

    Swag.require(stepped.keys.count == 13)
    Swag.require(stepped.keys[0].x == 0 and stepped.keys[0].y == -1)
    for value in 11
    {
        Swag.require(stepped.keys[value + 1].x == 0.5)
        Swag.require(stepped.keys[value + 1].y == cast(f32, value))
    }

    Swag.require(stepped.keys[12].x == 0.5 and stepped.keys[12].y == 11)
    Swag.require(stepped.evaluateNormalized(0.5) == 11)
}

// A Bézier segment at the neutral weight draws exactly the Hermite segment of the same tangents.
#test
{
    var hermite: Math.Curve
    discard hermite.addKey(0, 0)
    discard hermite.addKey(1, 1)
    hermite.setTangent(0, 2)
    hermite.setTangent(1, 0.5)

    var bezier = hermite
    bezier.keys[0].interpolation = .Bezier

    for step in 65
    {
        let x = cast(f32, step) / 64
        Swag.require(Math.isEqualEpsilon(bezier.evaluateNormalized(x), hermite.evaluateNormalized(x), 0.0005))
    }

    // Lengthening the leaving handle keeps the endpoints and pushes the curve toward its tangent.
    bezier.setWeights(0, Math.Curve.NeutralWeight, 0.9)
    Swag.require(Math.isEqualEpsilon(bezier.evaluateNormalized(0), 0, 0.0001))
    Swag.require(Math.isEqualEpsilon(bezier.evaluateNormalized(1), 1, 0.0001))
    Swag.require(bezier.evaluateNormalized(0.25) > hermite.evaluateNormalized(0.25))
}

// The style-sheet form maps onto the same keys, straight line included.
#test
{
    let straight = Math.Curve.createBezier(1 / 3.0, 1 / 3.0, 2 / 3.0, 2 / 3.0)
    for step in 33
    {
        let x = cast(f32, step) / 32
        Swag.require(Math.isEqualEpsilon(straight.evaluateNormalized(x), x, 0.001))
    }

    // The classic 'ease' of a style sheet starts fast and settles slowly.
    let ease = Math.Curve.createBezier(0.25, 0.1, 0.25, 1)
    Swag.require(Math.isEqualEpsilon(ease.evaluateNormalized(0), 0, 0.001))
    Swag.require(Math.isEqualEpsilon(ease.evaluateNormalized(1), 1, 0.001))
    Swag.require(ease.evaluateNormalized(0.5) > 0.5)

    var previous = 0_f32
    for step in 65
    {
        let value = ease.evaluateNormalized(cast(f32, step) / 64)
        Swag.require(value >= previous - 0.0001)
        previous = value
    }
}

// The user-space window rescales an authored shape without touching its keys.
#test
{
    var curve = Math.Curve.create(.Linear)
    curve.setRange(0, 2, 10, 20)

    Swag.require(Math.isEqualEpsilon(curve.evaluate(0), 10, 0.0001))
    Swag.require(Math.isEqualEpsilon(curve.evaluate(1), 15, 0.0001))
    Swag.require(Math.isEqualEpsilon(curve.evaluate(2), 20, 0.0001))

    // Outside the window the curve still clamps onto its end keys.
    Swag.require(Math.isEqualEpsilon(curve.evaluate(-5), 10, 0.0001))
    Swag.require(Math.isEqualEpsilon(curve.evaluate(7), 20, 0.0001))

    // An end below its start mirrors that axis, and the keys are unchanged either way.
    curve.setRange(0, 1, 1, 0)
    Swag.require(Math.isEqualEpsilon(curve.evaluate(0), 1, 0.0001))
    Swag.require(Math.isEqualEpsilon(curve.evaluate(0.25), 0.75, 0.0001))
    Swag.require(Math.isEqualEpsilon(curve.evaluate(1), 0, 0.0001))
    Swag.require(Math.isEqualEpsilon(curve.evaluateNormalized(0.25), 0.25, 0.0001))

    // An overshooting shape overshoots the window too, which is the point of choosing one.
    var back = Math.Curve.create(.EaseOutBack)
    back.setRange(0, 1, 0, 100)
    Swag.require(back.evaluate(0.7) > 100)
}

// A curve survives a serialization round trip, keys, tangents, modes and window alike.
#test
{
    var curve: Math.Curve
    discard curve.addKey(0, 0, .Constant)
    discard curve.addKey(0.4, 0.25, .Bezier)
    discard curve.addKey(1, 1)
    curve.setTangents(1, 3, -1)
    curve.setWeights(1, 0.2, 0.8)
    curve.setRange(-1, 3, 5, -5)

    let schema = expect Guid128.parse("06798653-6498-45b0-a319-2f96d3434fd2")
    let bytes  = expect Serialization.TagBin.encodeNamed(ref curve, Math.Curve, schema)
    var decoded: Math.Curve
    #[Swag.Trusted("The TagBin decoder writes the Math.Curve described by the supplied type into a live Math.Curve")]
    {
        expect Serialization.TagBin.decodeNamed(bytes.toSlice(), ref decoded, Math.Curve, schema)
    }

    Swag.require(decoded.keys.count == curve.keys.count)
    Swag.require(decoded.startX == curve.startX and decoded.endX == curve.endX)
    Swag.require(decoded.startY == curve.startY and decoded.endY == curve.endY)
    Swag.require(decoded.keys[0].interpolation == .Constant)
    Swag.require(decoded.keys[1].interpolation == .Bezier)
    Swag.require(decoded.keys[1].inTangent == 3 and decoded.keys[1].outTangent == -1)
    Swag.require(Math.isEqualEpsilon(decoded.keys[1].inWeight, 0.2, 0.0001))
    Swag.require(Math.isEqualEpsilon(decoded.keys[1].outWeight, 0.8, 0.0001))

    for step in 33
    {
        let x = -1 + cast(f32, step) / 8
        Swag.require(Math.isEqualEpsilon(decoded.evaluate(x), curve.evaluate(x), 0.0001))
    }
}
