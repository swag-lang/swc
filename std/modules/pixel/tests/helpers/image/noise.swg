#global internal

using Core

const SeededNoiseTestKinds = [Noise.FastNoiseKind.Perlin, .Value,
                              .PerlinFractalFbm, .PerlinFractalBillow, .PerlinFractalRigidMulti,
                              .ValueFractalFbm, .ValueFractalBillow, .ValueFractalRigidMulti]

func noiseStrictSupport(device: Gpu.IDevice)->bool
{
    let caps = device.features()
    return caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve
}

func assertByteNoiseParity(actual, reference, source: *const Image)
{
    Swag.require(actual.width == source.width and actual.height == source.height)
    Swag.require(actual.pixelFormat == source.pixelFormat and actual.alphaMode == source.alphaMode)
    Swag.require(actual.colorEncoding == source.colorEncoding and actual.metadata[0].signature == 23)
    for pixel in source.byteCount / 4
    {
        let at = pixel * 4
        let actualLevel = actual.pixels[at]
        let nativeLevel = reference.pixels[at]
        Swag.require(Math.abs(cast(s32, actualLevel) - cast(s32, nativeLevel)) <= 1)
        Swag.require(actual.pixels[at + 1] == actualLevel and actual.pixels[at + 2] == actualLevel)
        Swag.require(actual.pixels[at + 3] == source.pixels[at + 3])
    }
}
