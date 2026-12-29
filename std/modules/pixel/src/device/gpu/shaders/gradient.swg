#global #[Swag.StrictSafety]
#global internal
#global namespace DeviceShaders

using Swag, Core.Math.Simd

enum BrushSource: u32
{
    Solid
    Texture
    AtlasRect
    Linear
    Radial
    Sweep
    GrayTexture
    GrayAtlasRect
    Hatch
}

enum SpreadMode: u32
{
    Clamp
    Repeat
    Mirror
}

struct GradientStop
{
    offset: f32
    argb:   u32
}

struct GradientData
{
    radialTransform: F32x4
    start:  F32x2
    end:    F32x2
    radii:  F32x2
    angles: F32x2
    focus:  F32x3
    stops:  u32
    first:  u32
    count:  u32
    spread: SpreadMode
}

private struct GradientPosition
{
    position: f32
    visible:  bool = true
}

private const GradientEpsilon = 1e-6_f32
private const FullTurn        = 6.28318530718_f32

private func radialFocalPosition(radial: GradientData, point: F32x2)->GradientPosition
{
    let ray  = point / radial.radii.y - radial.focus.xy
    let size = Swag.vecDot(ray, ray)
    if size == 0
    {
        return {position: 0}
    }

    let radius  = radial.focus.z
    let product = Swag.vecDot(ray, radial.focus.xy)
    if radius <= 0 and product >= 0
    {
        return {visible: false}
    }

    if radius == 0
    {
        return {position: -0.5 * size / product}
    }

    let perpendicular = ray.x * radial.focus.y - ray.y * radial.focus.x
    let discriminant  = size - perpendicular * perpendicular
    if discriminant < 0
    {
        return {visible: false}
    }

    let root = Swag.sqrt(discriminant)
    if radius < 0
    {
        let t = (product - root) / radius
        return {position: t, visible: t >= 0}
    }

    let t = product < 0 ? size / (root - product) : (product + root) / radius
    return {position: t, visible: t >= 0}
}

private func radialConePosition(radial: GradientData, point: F32x2)->GradientPosition
{
    let ray       = point / radial.radii.y - radial.focus.xy
    let inner     = radial.radii.x / radial.radii.y
    let growth    = 1 - inner
    let quadratic = Swag.vecDot(radial.focus.xy, radial.focus.xy) - growth * growth
    let linear    = inner * growth - Swag.vecDot(ray, radial.focus.xy)
    let constant  = Swag.vecDot(ray, ray) - inner * inner
    if Swag.abs(quadratic) < GradientEpsilon
    {
        if linear == 0
        {
            return {visible: false}
        }

        let t = 0.5 * constant / linear
        return {position: t, visible: inner + t * growth >= 0}
    }

    let discriminant = linear * linear - quadratic * constant
    if discriminant < 0
    {
        return {visible: false}
    }

    let root   = Swag.sqrt(discriminant)
    let first  = (linear + root) / quadratic
    let second = (linear - root) / quadratic
    let high   = Swag.max(first, second)
    if inner + high * growth >= 0
    {
        return {position: high}
    }

    let low = Swag.min(first, second)
    return {position: low, visible: inner + low * growth >= 0}
}

private func gradientPosition(gradient: GradientData, source: BrushSource, point: F32x2)->GradientPosition
{
    let delta = point - gradient.start
    switch source
    {
    case .Linear:
        let axis = gradient.end - gradient.start
        let span = Swag.vecDot(axis, axis)
        return {position: span <= GradientEpsilon ? 0 : Swag.vecDot(delta, axis) / span}

    case .Radial:
        let local: F32x2 = [Swag.vecDot(delta, gradient.radialTransform.xy), Swag.vecDot(delta, gradient.radialTransform.zw)]
        if gradient.focus.x != 0 or gradient.focus.y != 0
        {
            if gradient.radii.x > 0
            {
                return radialConePosition(gradient, local)
            }

            return radialFocalPosition(gradient, local)
        }

        let span   = gradient.radii.y - gradient.radii.x
        let radius = Swag.abs(span) < GradientEpsilon ? GradientEpsilon : span
        return {position: (Swag.vecLength(local) - gradient.radii.x) / radius}

    default:
        let span = gradient.angles.y - gradient.angles.x
        let turn = Swag.abs(span) <= GradientEpsilon ? FullTurn : span
        return {position: (Swag.atan2(delta.y, delta.x) - gradient.angles.x) / turn}
    }
}

private func spreadPosition(t: f32, spread: SpreadMode)->f32
{
    switch #complete spread
    {
    case .Clamp:
        return clampUnit(t)

    case .Repeat:
        return t - Swag.floor(t)

    case .Mirror:
        let half = t * 0.5
        let u    = (half - Swag.floor(half)) * 2
        return u <= 1 ? u : 2 - u
    }
}

private func stopColor(stop: GradientStop)->F32x4 => Swag.Shader.unpackUnorm4x8(stop.argb).zyxw

private func mixStops(left, right: GradientStop, t, low, high: f32)->F32x4
{
    let start  = stopColor(left)
    let end    = stopColor(right)
    let weight = low == high ? 1 : clampUnit((t - low) / (high - low))
    return start + (end - start) * weight
}

#[Swag.Trusted("The index and the run of stops are those that 'preparePaintData' wrote, after it checked the run against the stop table")]
func sampleGradient(buffer, index: u32, source: BrushSource, point: F32x2)->F32x4
{
    let gradients = Swag.Shader.readBuffer!{GradientData}(DescriptorSet, BufferBinding, buffer)
    let gradient  = gradients[index]
    if gradient.count == 0
    {
        return [1, 1, 1, 1]
    }

    let position = gradientPosition(gradient, source, point)
    if not position.visible
    {
        return [0, 0, 0, 0]
    }

    let t     = spreadPosition(position.position, gradient.spread)
    let stops = Swag.Shader.readBuffer!{GradientStop}(DescriptorSet, BufferBinding, gradient.stops)
    let first = gradient.first
    let end   = first + gradient.count
    var low   = stops[first].offset
    if t <= low
    {
        return stopColor(stops[first])
    }

    if gradient.count == 2
    {
        let last = stops[first + 1]
        return t >= last.offset ? stopColor(last) : mixStops(stops[first], last, t, low, last.offset)
    }

    var current = first + 1
    while current < end
    {
        let high = stops[current].offset
        if t <= high
        {
            return mixStops(stops[current - 1], stops[current], t, low, high)
        }

        low     = high
        current += 1
    }

    return stopColor(stops[end - 1])
}
