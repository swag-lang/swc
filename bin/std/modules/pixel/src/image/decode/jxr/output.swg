//! Pack reconstructed JPEG XR samples into native-endian grayscale or RGB rows.
#global namespace Jxr

using Swag, Core, Core.Errors

internal func outputWidth(container: const *Container)->u32    => (container.orientation & 4) ? container.height : container.width
internal func outputHeight(container: const *Container)->u32   => (container.orientation & 4) ? container.width : container.height
internal func outputChannels(container: const *Container)->u32 => cast(u32, container.channels) + (container.hasAlpha ? 1 : 0)

internal func sampleSize(depth: ComponentDepth)->u32
{
    switch depth
    {
    case .Word, .Half: return 2
    case .Float:       return 4
    default:           return 1
    }
}

private func sampleHalf(value: s64, scaled: bool)->u16
{
    let sample = scaled ? (value + 3) >> 3 : value
    let sign   = sample < 0 ? 0x8000_u16 : 0_u16
    return sign | cast(u16, Math.min(Math.abs(sample), 32767_s64))
}

private func sampleFloat(value: s64, plane: const *PlaneHeader)->u32
{
    let sample    = plane.scaled ? (value + 3) >> 3 : value
    let sign      = sample < 0 ? 0x80000000_u32 : 0_u32
    let magnitude = cast(u64, Math.abs(sample))
    let unit      = 1_u64 << plane.mantissaBits
    let top       = magnitude >> plane.mantissaBits
    var exponent  = cast(s64, Math.max(top, 1_u64)) - plane.exponentBias + 127
    var fraction  = (magnitude & (unit - 1)) + (top ? unit : 0)
    while fraction and fraction < unit and exponent > 1
    {
        fraction <<= 1
        exponent -= 1
    }

    if fraction < unit
    {
        exponent = 0
    }
    else
    {
        fraction ^= unit
    }

    return sign |
           (cast(u32, Math.clamp(exponent, 0_s64, 255_s64)) << 23) |
           cast(u32, fraction << (23 - plane.mantissaBits))
}

private func storeSample(output: [*]u8, value: s64, plane: const *PlaneHeader, depth: ComponentDepth)
{
    switch depth
    {
    case .Byte:
        output[0] = sampleByte(value, plane.scaled)

    case .Word:
        (cast([*]u16, output))[0] = sampleWord(value, plane.sampleShift, plane.scaled)

    case .Half:
        (cast([*]u16, output))[0] = sampleHalf(value, plane.scaled)

    case .Float:
        (cast([*]u32, output))[0] = sampleFloat(value, plane)

    default:
        let sample = plane.scaled ? (value + 4) >> 3 : value
        output[0] = sample > 0 ? 255 : 0
    }
}

internal func validatePlane(stream: const *StreamHeader, width, height: u32, depth: ComponentDepth, channels: u8, color = ContainerColor.Natural, encodedChannels = 0_u8) fail
{
    let mono = depth == .Bilevel and stream.depth == .BilevelInverted
    if stream.width != width or stream.height != height or (stream.depth != depth and not mono)
    {
        fail InvalidFormatError{"JPEG XR container and codestream sample descriptions differ"}
    }

    let model = stream.primary.model
    var compatible: bool
    switch color
    {
    case .Natural:     compatible = channels == 1 ? stream.outputModel == 0 and model == .Gray : stream.outputModel == 7 and (model == .Gray or model == .Yuv444 or subsampled(model))
    case .Independent: compatible = stream.outputModel == 6 and model == .Channels and stream.primary.channels == encodedChannels
    case .Ink:         compatible = (stream.outputModel == 4 or stream.outputModel == 5) and model == .Yuvk
    }

    if not compatible
    {
        fail UnsupportedFormatError{"unsupported JPEG XR color model"}
    }

    try validatePrecision(&stream.primary, depth)
    if stream.alphaPlane
    {
        try validatePrecision(&stream.alpha, depth)
    }
}

private func validatePrecision(plane: const *PlaneHeader, depth: ComponentDepth) fail
{
    if (depth == .Word and plane.sampleShift >= 16) or
       (depth == .Float and plane.mantissaBits > 23)
    {
        fail InvalidFormatError{"invalid JPEG XR output sample precision"}
    }
}

private func(Channels: u32, Scaled: bool) packByteRows(stream, alpha: const *StreamHeader, planes: const *[4]Array!{s64}, alphaSamples: const [..]s64, output: [..]u8, alphaBias: s64, alphaScaled, bottomUp: bool)
{
    let stride       = cast(u64, stream.columns) * 16
    let alphaStride  = cast(u64, alpha.columns) * 16
    let width        = cast(u64, stream.width)
    let height       = cast(u64, stream.height)
    let packedStride = width * Channels
    for y in height
    {
        let at     = (stream.top + y) * stride + stream.left
        let luma   = planes[][0].storage() + at
        let target = output.buffer + (bottomUp ? height - 1 - y : y) * packedStride
        #static if Channels == 1
        {
            for x in width
            {
                target[x] = sampleByte(luma[x], Scaled)
            }
        }
        else
        {
            let first  = planes[][1].storage() + at
            let second = planes[][2].storage() + at
            let a      = Channels == 4 ? alphaSamples.buffer + (alpha.top + y) * alphaStride + alpha.left : luma
            for x in width
            {
                let c1    = first[x]
                let c2    = second[x]
                let green = luma[x] - ((-c1) >> 1)
                let red   = green - c1 - ((c2 + 1) >> 1)
                let dst   = target + x * Channels
                dst[0] = sampleByte(red, Scaled)
                dst[1] = sampleByte(green, Scaled)
                dst[2] = sampleByte(red + c2, Scaled)
                #static if Channels == 4
                {
                    dst[3] = sampleByte(a[x] + alphaBias, alphaScaled)
                }
                else
                {
                    discard a
                    discard alphaScaled
                    discard alphaBias
                }
            }
        }
    }
}

private func(Scaled: bool) packBytes(stream, alpha: const *StreamHeader, planes: const *[4]Array!{s64}, alphaSamples: const [..]s64, output: [..]u8, alphaBias: s64, alphaScaled, bottomUp: bool)
{
    if stream.outputModel == 0
    {
        packByteRows!{1, Scaled}(stream, alpha, planes, alphaSamples, output, alphaBias, alphaScaled, bottomUp)
    }
    else if alphaSamples.count
    {
        packByteRows!{4, Scaled}(stream, alpha, planes, alphaSamples, output, alphaBias, alphaScaled, bottomUp)
    }
    else
    {
        packByteRows!{3, Scaled}(stream, alpha, planes, alphaSamples, output, alphaBias, alphaScaled, bottomUp)
    }
}

private func chromaSample(samples: const [*]s64, stream: const *StreamHeader, x, y: u64)->s64
{
    let width      = stream.columns * 8_u64
    let halfHeight = stream.primary.model == .Yuv420
    let height     = stream.rows * (halfHeight ? 8_u64 : 16_u64)
    let centerX    = cast(u64, stream.primary.centeringX <= 4 ? stream.primary.centeringX : 0)
    let centerY    = cast(u64, stream.primary.centeringY <= 4 ? stream.primary.centeringY : 0)
    let column     = x / 2
    let row        = halfHeight ? y / 2 : y
    let neighborX  = x & 1 ? Math.min(column + 1, width - 1) : column - (column ? 1 : 0)
    let weightX    = cast(s64, x & 1 ? (4 - centerX) : centerX)
    let at         = row * width
    var sample     = samples[at + column]
    var horizontal = samples[at + neighborX]
    if halfHeight
    {
        let neighborY = y & 1 ? Math.min(row + 1, height - 1) : row - (row ? 1 : 0)
        let weightY   = cast(s64, y & 1 ? (4 - centerY) : centerY)
        let vertical  = neighborY * width
        sample     = ((8 - weightY) * sample + weightY * samples[vertical + column] + 4) >> 3
        horizontal = ((8 - weightY) * horizontal + weightY * samples[vertical + neighborX] + 4) >> 3
    }

    return ((8 - weightX) * sample + weightX * horizontal + 4) >> 3
}

private func inverseInk(luma, first, second, black: s64, direct: bool)->[4]s64
{
    if direct
    {
        return [first, second, black, luma]
    }

    let key     = black + (luma >> 1)
    let magenta = key - luma - (first >> 1)
    let cyan    = first + magenta + (second >> 1)
    return [cyan, magenta, cyan - second, key]
}

private func storeInk(output: [*]u8, ink: [4]s64, plane: const *PlaneHeader, depth: ComponentDepth, direct: bool)
{
    let maximum = depth == .Byte ? 255_s64 : 65535_s64
    let shift   = depth == .Byte ? 0_u32 : plane.sampleShift
    let bias    = (maximum + 1) >> (shift + (direct ? 1 : 2))
    let round   = depth == .Byte ? 3_s64 : 4_s64
    var samples: [4]s64
    for value, channel in ink
    {
        let sample = plane.scaled ? (value + round) >> 3 : value
        let offset = not direct and channel == 3 ? -bias : bias
        samples[channel] = Math.clamp((sample + offset) << shift, 0, maximum)
    }

    let white = maximum - samples[3]
    for channel in 3
    {
        let converted = ((maximum - samples[channel]) * white + (maximum >> 1)) / maximum
        if depth == .Byte
        {
            output[channel] = cast(u8, converted)
        }
        else
        {
            (cast([*]u16, output))[channel] = cast(u16, converted)
        }
    }
}

internal func renderBytes(container: const *Container, stream: const *StreamHeader, output: [..]u8, bottomUp: bool) fail
{
    try validatePlane(stream, container.width, container.height, container.depth, container.channels, container.color, container.encodedChannels)
    if stream.alphaPlane and (not container.hasAlpha or container.alpha.count)
    {
        fail InvalidFormatError{"inconsistent JPEG XR alpha plane declarations"}
    }

    var frame = try reconstructFrame(stream)
    var separate: StreamHeader
    if container.hasAlpha and not stream.alphaPlane
    {
        if not container.alpha.count
        {
            fail UnsupportedFormatError{"JPEG XR alpha data is absent"}
        }

        separate = try readStreamHeader(container.alpha)
        try validatePlane(&separate, stream.width, stream.height, stream.depth, 1)
        if separate.alphaPlane
        {
            fail InvalidFormatError{"JPEG XR separate opacity stream also declares alpha"}
        }

        var opacity = try reconstructFrame(&separate)
        frame.alpha = #move opacity.color[0]
    }

    let planes        = &frame.color
    let alphaGeometry = stream.alphaPlane ? stream : &separate
    let alphaPlane    = stream.alphaPlane ? &stream.alpha : &separate.primary
    let alphaSamples  = frame.alpha.toSlice()
    let alphaScaled   = alphaPlane.scaled
    let alphaBias     = stream.alphaPlane and alphaScaled and container.depth != .Word ? 1_s64 : 0_s64
    if container.depth == .Byte and
       container.orientation == 0 and
       (container.channels == 1 or stream.primary.model == .Yuv444)
    {
        if stream.primary.scaled
        {
            packBytes!{true}(stream, alphaGeometry, planes, alphaSamples, output, alphaBias, alphaScaled, bottomUp)
        }
        else
        {
            packBytes!{false}(stream, alphaGeometry, planes, alphaSamples, output, alphaBias, alphaScaled, bottomUp)
        }

        return
    }

    let channels    = outputChannels(container)
    let size        = sampleSize(container.depth)
    let stride      = cast(u64, stream.columns) * 16
    let alphaStride = cast(u64, alphaGeometry.columns) * 16
    let width       = outputWidth(container)
    let height      = outputHeight(container)
    let orientation = container.orientation
    let rgb         = container.channels == 3
    let narrow      = subsampled(stream.primary.model)
    for y in height
    {
        let row = bottomUp ? height - 1 - y : y
        let yy  = (orientation & 1) ? height - 1 - y : y
        for x in width
        {
            let xx      = (orientation & 2) ? width - 1 - x : x
            let sourceX = (orientation & 4) ? yy : xx
            let sourceY = (orientation & 4) ? stream.height - 1 - xx : yy
            let at      = (stream.top + sourceY) * stride + stream.left + sourceX
            let luma    = planes[][0][at]
            let dst     = output.buffer + (row * width + x) * channels * size
            if container.color == .Ink
            {
                let direct = stream.outputModel == 5
                let inks   = inverseInk(luma, planes[][1][at], planes[][2][at], planes[][3][at], direct)
                storeInk(dst, inks, &stream.primary, container.depth, direct)
            }
            else if rgb
            {
                var components = [luma, luma, luma]
                if narrow
                {
                    let cx = cast(u64, stream.left) + sourceX
                    let cy = cast(u64, stream.top) + sourceY
                    components = inverseColor(luma, chromaSample(planes[][1].storage(), stream, cx, cy), chromaSample(planes[][2].storage(), stream, cx, cy))
                }
                else if container.color == .Independent
                {
                    components = [luma, planes[][1][at], planes[][2][at]]
                }
                else if stream.primary.model != .Gray
                {
                    components = inverseColor(luma, planes[][1][at], planes[][2][at])
                }

                for component in 3
                {
                    storeSample(dst + component * size, components[component], &stream.primary, container.depth)
                }
            }
            else
            {
                storeSample(dst, luma, &stream.primary, container.depth)
            }

            if container.hasAlpha
            {
                let alpha = (alphaGeometry.top + sourceY) * alphaStride + alphaGeometry.left + sourceX
                storeSample(dst + container.channels * size, alphaSamples[alpha] + alphaBias, alphaPlane, container.depth)
            }
        }
    }
}
