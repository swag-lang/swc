#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math

// Blender's stored interpolation and easing codes of a keyframe.
const BackInterpolation    = 3_u64
const BounceInterpolation  = 4_u64
const CircInterpolation    = 5_u64
const CubicInterpolation   = 6_u64
const ElasticInterpolation = 7_u64
const ExpoInterpolation    = 8_u64
const QuadInterpolation    = 9_u64
const QuartInterpolation   = 10_u64
const QuintInterpolation   = 11_u64
const SineInterpolation    = 12_u64

private const EaseIn    = 1_u64
private const EaseOut   = 2_u64
private const EaseInOut = 3_u64

// Evaluates one eased segment as Blender does: an unspecified easing picks the direction that
// Blender chooses for each curve shape.
func easedValue(left, right: CurveKey, frame: f64)->f64
{
    let kind     = left.interpolation
    let duration = right.point.frame - left.point.frame
    let change   = right.point.value - left.point.value
    let begin    = left.point.value
    let time     = frame - left.point.frame
    var easing   = left.easing
    if easing < EaseIn or easing > EaseInOut
    {
        easing = (kind == BackInterpolation or kind == BounceInterpolation or kind == ElasticInterpolation)
                 ? EaseOut : EaseIn
    }

    if kind == ElasticInterpolation
    {
        return elastic(easing, time, begin, change, duration, left.amplitude, left.period)
    }

    let x = time / duration
    switch easing
    {
    case EaseIn:  return begin + change * easeIn(kind, x, left.back)
    case EaseOut: return begin + change * (1 - easeIn(kind, 1 - x, left.back))
    default:
        let overshoot = kind == BackInterpolation ? left.back * 1.525 : left.back
        let half      = x * 2
        return begin + change * (half < 1 ? easeIn(kind, half, overshoot) / 2
                                          : 1 - easeIn(kind, 2 - half, overshoot) / 2)
    }
}

// The accelerating shape of a curve over [0, 1]. The other directions mirror it.
private func easeIn(kind: u64, x, back: f64)->f64
{
    switch kind
    {
    case BackInterpolation:   return x * x * ((back + 1) * x - back)
    case BounceInterpolation: return 1 - bounceOut(1 - x)
    case CircInterpolation:   return 1 - Math.sqrt(Math.max(0, 1 - x * x))
    case CubicInterpolation:  return x * x * x
    case ExpoInterpolation:   return expo(x)
    case QuadInterpolation:   return x * x
    case QuartInterpolation:  return x * x * x * x
    case QuintInterpolation:  return x * x * x * x * x
    case SineInterpolation:   return 1 - Math.cos(x * Math.ConstF64.Pi / 2)
    default:                  return x
    }
}

// Blender rescales the exponential so it starts and ends exactly on its keys.
private func expo(x: f64)->f64
{
    if x <= 0
    {
        return 0
    }

    let floor = Math.pow(2_f64, -10.0)
    return (Math.pow(2_f64, 10 * (x - 1)) - floor) / (1 - floor)
}

private func bounceOut(value: f64)->f64
{
    var x = value
    if x < 1 / 2.75
    {
        return 7.5625 * x * x
    }

    if x < 2 / 2.75
    {
        x -= 1.5 / 2.75
        return 7.5625 * x * x + 0.75
    }

    if x < 2.5 / 2.75
    {
        x -= 2.25 / 2.75
        return 7.5625 * x * x + 0.9375
    }

    x -= 2.625 / 2.75
    return 7.5625 * x * x + 0.984375
}

// Blender fades a too small amplitude into the segment over the first quarter wave.
private func elasticBlend(time, change, duration, amplitude, shift: f64)->f64
{
    if change == 0
    {
        return 1
    }

    let limit  = Math.abs(shift)
    var factor = amplitude != 0 ? amplitude / Math.abs(change) : 0.0
    let offset = Math.abs(time * duration)
    if offset < limit
    {
        let ratio = offset / limit
        factor = factor * ratio + (1 - ratio)
    }

    return factor
}

private func elastic(easing: u64, time, begin, change, duration, authoredAmplitude, authoredPeriod: f64)->f64
{
    if time == 0
    {
        return begin
    }

    var t = time / (easing == EaseInOut ? duration / 2 : duration)
    if t == (easing == EaseInOut ? 2.0 : 1.0)
    {
        return begin + change
    }

    if easing != EaseOut
    {
        t -= 1
    }

    var period = authoredPeriod
    if period == 0
    {
        period = duration * (easing == EaseInOut ? 0.3 * 1.5 : 0.3)
    }

    var amplitude = authoredAmplitude
    var shift     = 0_f64
    var factor    = 1_f64
    if amplitude == 0 or amplitude < Math.abs(change)
    {
        shift     = period / 4
        factor    = elasticBlend(t, change, duration, amplitude, shift)
        amplitude = change
    }
    else
    {
        shift = period / (2 * Math.ConstF64.Pi) * Math.asin(change / amplitude)
    }

    // The fading half runs the wave backward in time.
    var sign = -1_f64
    var goal = begin
    if easing == EaseOut or (easing == EaseInOut and t >= 0)
    {
        t    = -t
        sign = 1
        goal = begin + change
    }

    let half = easing == EaseInOut ? 0.5 : 1.0
    let wave = Math.sin((t * duration - shift) * (2 * Math.ConstF64.Pi) / period)
    return goal + sign * half * factor * (amplitude * Math.pow(2_f64, 10 * t) * wave)
}
