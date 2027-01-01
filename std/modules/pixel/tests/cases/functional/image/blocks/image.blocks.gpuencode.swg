#global #[Swag.StrictSafety]
#global private

using Core

// Every endpoint value and parity selects the first closest expanded code.
#test
{
    for shift in [0_s32, 1, 2]
    {
        let maximum = shift == 0 ? 255 : shift == 1 ? 127 : 63
        for value in 0_s32 to 255
        {
            for bit in 2_s32
            {
                var bestError = Swag.S32.Max
                var expected  = 0_s32
                for code in 0_s32 to maximum where code & 1 == bit
                {
                    let expanded = shift == 0 ? code : (code << shift) | (code >> (8 - 2 * shift))
                    let delta    = value - expanded
                    let error    = delta * delta
                    if error < bestError
                    {
                        bestError = error
                        expected  = expanded
                    }
                }

                Swag.require(nearestParityValue(value, bit, shift) == expected)
            }
        }
    }
}

func squaredImageError(source, actual: Image)->u64
{
    var error = 0_u64
    for sample, index in source.pixels
    {
        let delta = cast(s32, sample) - cast(s32, actual.pixels[index])
        error += cast(u64, delta * delta)
    }

    return error
}

func requireComparableBc7(encoder: *GpuTextureEncoder, image: Image)
{
    let cpu      = expect CompressedTextureSource.encode(image, .BC7)
    let gpu      = expect encoder.encodeBc7(image)
    let cpuError = squaredImageError(image, expect cpu.decode())
    let gpuError = squaredImageError(image, expect gpu.decode())

    // A 0.5 dB PSNR gap corresponds to a squared-error ratio of 10^0.05.
    Swag.require(gpuError * 1000 <= cpuError * 1122,
                 Format.toString("CPU squared error %, GPU squared error %", cpuError, gpuError))
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    requireComparableBc7(ref encoder, noisyBlocksImage())
    requireComparableBc7(ref encoder, noisyAlphaEdgesImage())
    requireComparableBc7(ref encoder, partitionBlocksImage(false))
    requireComparableBc7(ref encoder, partitionBlocksImage(true))
    requireComparableBc7(ref encoder, crossedBlocksImage())
    requireComparableBc7(ref encoder, syntheticBlocksImage(false))
    requireComparableBc7(ref encoder, syntheticBlocksImage(true))
}

// Binary cutout texels remain on the same side of the usual alpha threshold.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    let image   = syntheticBlocksImage(true)
    let blocks  = expect encoder.encodeBc7(image)
    let decoded = expect blocks.decode()
    for sample, index in image.pixels where index % 4 == 3
    {
        Swag.require((sample >= 128) == (decoded.pixels[index] >= 128))
    }
}

// Color textures from different materials stay within the same quality bound.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    for name in ["glassplastic", "leatherparts", "lenses", "metalparts", "rubberwood"]
    {
        let path  = getTestFixturePath(Format.toString("flighthelmet-%-basecolor.png", name))
        let image = (expect Image.load(path)).convertedSamplesTo(.RGBA8)
        requireComparableBc7(ref encoder, image)
    }

    for name in ["gopher-doc.with-alpha.png", "libjxl-squeeze-xyb-alpha.png", "libjxl-vardct-progressive.png", "uastc-leather-normal-reference.png"]
    {
        let image = (expect Image.load(getTestFixturePath(name))).convertedSamplesTo(.RGBA8)
        requireComparableBc7(ref encoder, image)
    }
}

// Two subsets preserve distinct color lines, with or without varying alpha.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    for alpha in [false, true]
    {
        let image   = partitionBlocksImage(alpha)
        let blocks  = expect encoder.encodeBc7(image)
        let decoded = expect blocks.decode()
        var error   = 0_u64
        for sample, index in image.pixels
        {
            let delta = cast(s32, sample) - cast(s32, decoded.pixels[index])
            error += cast(u64, delta * delta)
        }

        for block in 4
        {
            let first = blocks.data()[block * 16]
            Swag.require(alpha ? first == 128 : (first & 15 == 8 or first & 3 == 2))
        }

        Swag.require(error < 3000)
    }
}

// Independent color and alpha ramps need the two index streams of mode 5.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    let image  = crossedBlocksImage()
    let blocks = expect encoder.encodeBc7(image)
    for block in 4
    {
        Swag.require(blocks.data()[block * 16] & 63 == 32)
    }

    let decoded = expect blocks.decode()
    var error   = 0_u64
    for sample, index in image.pixels
    {
        let delta = cast(s32, sample) - cast(s32, decoded.pixels[index])
        error += cast(u64, delta * delta)
    }

    Swag.require(error < 1664)     // More than 40 dB over RGBA.
}

// Refit endpoints on multicolored blocks; the extreme-texel fit exceeds this error bound.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    let image   = noisyBlocksImage()
    let blocks  = expect encoder.encodeBc7(image)
    let decoded = expect blocks.decode()
    var error   = 0_u64
    for sample, index in image.pixels
    {
        let delta = cast(s32, sample) - cast(s32, decoded.pixels[index])
        error += cast(u64, delta * delta)
        if index % 4 == 3
        {
            Swag.require(decoded.pixels[index] == 255)
        }
    }

    Swag.require(error < 2_500_000)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    // Reuse both buffers, then change only one byte count at a time.
    for size in [[4, 4], [2, 8], [8, 2], [5, 3], [1, 1], [3, 5], [9, 7], [37, 30], [64, 40]]
    {
        let image  = lineBlocksImage(size[0], size[1])
        let blocks = expect encoder.encodeBc7(image)
        requireLineBlocks(ref image, ref blocks)
    }
}

// Another sample order gives the blocks of its RGBA8 conversion.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    let image     = lineBlocksImage(17, 12)
    let swizzled  = image.convertedSamplesTo(.BGRA8)
    let expected  = expect encoder.encodeBc7(image)
    let converted = expect encoder.encodeBc7(swizzled)
    Swag.require(Slice.equals(expected.data(), converted.data()))
}

// A closed encoder and an empty image fail, and an encoder opens again after a close.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    let image = lineBlocksImage(4, 4)
    var closedError, emptyError: Swag.Error
    catch
    {
        discard try encoder.encodeBc7(image)
    } into closedError
    Swag.require(closedError.value() is ImageProcessingError)

    expect encoder.open(device)
    catch
    {
        discard try encoder.encodeBc7(Image{})
    } into emptyError
    Swag.require(emptyError.value() is Errors.InvalidFormatError)

    encoder.close()
    expect encoder.open(device)
    defer encoder.close()
    let blocks = expect encoder.encodeBc7(image)
    requireLineBlocks(ref image, ref blocks)
}

// Constant blocks use identical endpoints and zero indices even at the clipped edges.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    var image = Image.create(1023, 3, .RGBA8)
    for pixel in image.pixels.count / 4
    {
        let value = cast(u8, (pixel % 1023) / 4)
        image.pixels[pixel * 4]     = value
        image.pixels[pixel * 4 + 1] = 255 - value
        image.pixels[pixel * 4 + 2] = 128
        image.pixels[pixel * 4 + 3] = value
    }

    let encoded = expect encoder.encodeBc7(image)
    let blocks  = encoded.data()
    for block in 256_u64
    {
        let offset = block * 16
        Swag.require(blocks[offset] & 127 == 64)
        Swag.require(blocks[offset + 8] & 254 == 0)
        for byte in 9_u64 until 16
        {
            Swag.require(blocks[offset + byte] == 0)
        }
    }

    let decoded = expect encoded.decode()
    for sample, index in image.pixels
    {
        let delta = cast(s32, sample) - cast(s32, decoded.pixels[index])
        Swag.require(delta >= -1 and delta <= 1)
        if index % 4 == 3 and (sample == 0 or sample == 255)
        {
            Swag.require(delta == 0)
        }
    }
}

// Reusing mapped storage must refresh the pixels and leave earlier results owned by the caller.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    let opaque = partitionBlocksImage(false)
    let cutout = partitionBlocksImage(true)
    let first  = expect encoder.encodeBc7(opaque)
    let second = expect encoder.encodeBc7(cutout)
    let third  = expect encoder.encodeBc7(opaque)
    Swag.require(not Slice.equals(first.data(), second.data()))
    Swag.require(Slice.equals(first.data(), third.data()))

    encoder.close()
    expect encoder.open(device)
    let fresh = expect encoder.encodeBc7(cutout)
    Swag.require(Slice.equals(second.data(), fresh.data()))
}

// Exercise every combination of channel low bits. A tie must favor even,
// and rounding a zero component to odd must produce one.
#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var encoder: GpuTextureEncoder
    expect encoder.open(device)
    defer encoder.close()

    var image = Image.create(64, 1, .RGBA8)
    for pattern in 16_u32
    {
        for pixel in 4_u32
        {
            for channel in 4_u32
            {
                let base = channel == 3 ? 128_u32 : channel == 2 ? 254_u32 : 0_u32
                image.pixels[pattern * 16 + pixel * 4 + channel] = cast(u8, base + ((pattern >> channel) & 1))
            }
        }
    }

    let encoded = expect encoder.encodeBc7(image)
    let decoded = expect encoded.decode()
    for pattern in 16_u32
    {
        let bit = Swag.countOnes(pattern) > 2 ? 1_s32 : 0_s32
        for channel in 4_u32
        {
            let at    = pattern * 16 + channel
            let value = cast(s32, image.pixels[at])
            Swag.require(decoded.pixels[at] == cast(u8, nearestParityValue(value, bit, 0)))
        }
    }
}
