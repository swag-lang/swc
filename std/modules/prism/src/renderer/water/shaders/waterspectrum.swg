#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct WaterSpectrumPush
{
    tables:  [4] u32
    patch:   F32x4
    wind:    F32x4
    current: F32x4
}

groupshared var waterButterfly: [64] F32x4
private const SpectrumTau     = 6.28318530718_f32
private const SpectrumTauTail = -1.748455600074497e-7_f32 // 2π minus the rounded f32 constant.

private func spectrumProduct(a, b: F32x2)->F32x2 => [a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x]
private func spectrumRotation(angle: f32)->F32x2 => [Swag.cos(angle), Swag.sin(angle)]

// Split into 12-bit significands. Their four partial products fit in f32.
#[Swag.StrictFloat]
private func spectrumProductError(a, b, product: f32)->f32
{
    const HighBits = 0xFFFFF000_u32
    let aHigh = cast #bit (f32, cast #bit (u32, a) & HighBits)
    let bHigh = cast #bit (f32, cast #bit (u32, b) & HighBits)
    let aLow  = a - aHigh
    let bLow  = b - bHigh
    let first  = Swag.mulAdd(-aHigh, bHigh, product)
    let second = Swag.mulAdd(-aLow, bHigh, first)
    let third  = Swag.mulAdd(-aHigh, bLow, second)
    return Swag.mulAdd(aLow, bLow, -third)
}

// Reduce each frequency separately, recovering rounding from both products.
#[Swag.StrictFloat]
private func waterSpectrumPhase(frequency, seconds: f32)->f32
{
    let product = Swag.mulAdd(frequency, seconds, 0)
    let error   = spectrumProductError(frequency, seconds, product)
    let turns   = Swag.round(product / SpectrumTau)
    let periods = Swag.mulAdd(turns, SpectrumTau, 0)
    let periodError = spectrumProductError(turns, SpectrumTau, periods)
    return (product - periods) + (error - periodError - turns * SpectrumTauTail)
}

// Separate rotations preserve the small frame-time correction on the device.
func waterSpectrumRotation(frequency, seconds, remainder: f32)->F32x2
{
    return spectrumProduct(spectrumRotation(waterSpectrumPhase(frequency, seconds)),
                           spectrumRotation(frequency * remainder))
}

private func spectrumRandom(cell: U32x2, cascade: u32)->F32x2
{
    let seed  = cell.x + 64 * (cell.y + cascade * 64)
    let value = (cast(f32, mixBits(seed + 519) >> 8) + 1) / 16777217.0
    let angle = cast(f32, mixBits(seed + 97813) >> 8) * (SpectrumTau / 16777216.0)
    return spectrumRotation(angle) * Swag.sqrt(-2 * Swag.log(value))
}

private func oceanFrequency(cell: U32x2, cascade: u32, push: *const WaterSpectrumPush)->F32x4
{
    if (cell.x == 0 and cell.y == 0) or cell.x == 32 or cell.y == 32
    {
        return splat4(0)
    }

    let waveCell = cast(S32x2, (cell + 32) & 63) - 32
    let step     = SpectrumTau / (cascade == 0 ? push.patch.x : (cascade == 1 ? push.patch.y : push.patch.z))
    let k        = cast(F32x2, waveCell) * step
    let lengthK  = Swag.vecLength(k)
    let peak     = SpectrumTau / push.current.z
    let q        = lengthK / peak
    let cutLow   = smoothstep(1.5, 2.5, q)
    let cutHigh  = smoothstep(6.0, 10.0, q)
    let band     = cascade == 0 ? 1 - cutLow : (cascade == 1 ? cutLow * (1 - cutHigh) : cutHigh)
    if band <= 0
    {
        return splat4(0)
    }

    let direction     = k / lengthK
    let facing        = Swag.vecDot(push.wind.xy, direction)
    let forwardWeight = Swag.max(facing, 0.0_f32)
    let reverseWeight = Swag.max(-facing, 0.0_f32)
    let q2            = q * q
    let energy        = push.wind.w * 0.35 * step / peak * Swag.exp(-0.65 / (q2 * q2)) * Swag.sqrt(band) / q2
    let h0            = spectrumRandom(cell, cascade) * (energy * (0.18 + 0.82 * forwardWeight * forwardWeight))
    let other         = spectrumRandom((cast(U32x2, [64, 64]) - cell) & 63, cascade) * (energy * (0.18 + 0.82 * reverseWeight * reverseWeight))
    let rotation      = waterSpectrumRotation(-Swag.sqrt(9.80665 * lengthK), push.wind.z, push.current.w)
    let h             = spectrumProduct(h0, rotation) + spectrumProduct(other, rotation) * cast(F32x2, [1, -1])
    let advected      = spectrumProduct(h, waterSpectrumRotation(-Swag.vecDot(k, push.current.xy), push.wind.z, push.current.w))

    let chop         = push.patch.w
    let zCompression = cast(F32x2, [-lengthK, direction.y]) * chop
    return [advected * (1 - direction.x * chop), spectrumProduct(advected, zCompression)]
}

// Inverse radix-2 transform of 64 values. The row dispatch transposes the intermediate
// so the columns read contiguous values.
#[Swag.Shader.Compute(64)]
func transformWaterSpectrum!{Columns: bool}(push: WaterSpectrumPush)
{
    let lane     = Swag.Shader.localInvocationId().x
    let line     = Swag.Shader.workgroupId().x
    let band     = Swag.Shader.workgroupId().y
    let reversed = ((lane & 1) << 5) | ((lane & 2) << 3) | ((lane & 4) << 1) |
                   ((lane & 8) >> 1) | ((lane & 16) >> 3) | ((lane & 32) >> 5)
    let base = band * 4096
    var value: F32x4
    if Columns
    {
        value = bufferAt!{F32x4}(push.tables[0])[base + line * 64 + reversed]
    }
    else
    {
        value = oceanFrequency([reversed, line], band, ref push)
    }

    waterButterfly[lane] = value
    Swag.Shader.workgroupBarrier()
    var halfSize = 1_u32
    while halfSize < 64
    {
        let j           = lane & (halfSize - 1)
        let first       = (lane & ~(halfSize * 2 - 1)) + j
        let a           = waterButterfly[first]
        let b           = waterButterfly[first + halfSize]
        let rotation    = spectrumRotation(SpectrumTau * cast(f32, j) / cast(f32, 2 * halfSize))
        let pair: F32x4 = [spectrumProduct(b.xy, rotation), spectrumProduct(b.zw, rotation)]
        value = (lane & halfSize) == 0 ? a + pair : a - pair
        Swag.Shader.workgroupBarrier()
        waterButterfly[lane] = value
        Swag.Shader.workgroupBarrier()
        halfSize *= 2
    }

    if Columns
    {
        let at = cast(S32x2, [line, lane])
        Swag.Shader.store(imageAt!{.Rgba16F}(push.tables[band + 1]), at, value.yxzw)
    }
    else
    {
        writableAt!{F32x4}(push.tables[0])[base + lane * 64 + line] = value
    }
}
