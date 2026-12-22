#global private

using Core, Core.Errors, Pixel

struct KeyFixture
{
    name:   string
    digest: string
}

// Libvpx decodes these lossless pictures to the same samples.
#test
{
    const Fixtures = [
        KeyFixture{"vp9-profile1-422.ivf", "12E08B678ED4BC66D2DE3A82E3F8F39F"},
        KeyFixture{"vp9-profile1-444.ivf", "96B7890DD915438CB7C4FA03D50894DB"},
        KeyFixture{"vp9-profile2-420-10.ivf", "6DEE10C234A852B1838546928B800CC2"},
        KeyFixture{"vp9-profile2-420-12.ivf", "C75CBC37F102757612424602FF4742DA"},
        KeyFixture{"vp9-profile3-422-10.ivf", "9756EF1B0F04A209DB849705F64DDE0A"},
        KeyFixture{"vp9-profile3-444-10.ivf", "16777036A8251C2AB9C44D3C903CE394"},
        KeyFixture{"vp9-profile3-422-12.ivf", "5D1E80BDA8D8804A8736B98A4191CD42"},
        KeyFixture{"vp9-profile3-444-12.ivf", "4DBC494340B983D0FF29D6B71D997EB3"},

        // Every segment replaces the lossless base quantizer with a larger one.
        KeyFixture{"vp9-profile0-lossless-segmented.ivf", "2F715D997C511DB95F25B0770A05A66B"}]
    for fixture in Fixtures
    {
        let source = expect File.readAllBytes(videoFixturePath(fixture.name))
        let frame  = expect decodeVp9Picture(expect ivfPacket(source.toSlice(), 0))
        Swag.require(vp9Digest(ref frame) == fixture.digest, fixture.name)
        Swag.require(isValidVp9Frame(ref frame))
    }
}

// The planes of an RGB picture hold green, blue and red at every depth, in the full range.
#test
{
    const Fixtures = [
        KeyFixture{"vp9-profile1-rgb.ivf", "8EF2EC3D3C780AD6B54F97E9CB727876"},
        KeyFixture{"vp9-profile3-rgb-10.ivf", "45BAB972F228805BF2DCAEFA0225B84A"},
        KeyFixture{"vp9-profile3-rgb-12.ivf", "EB8E0F619E5BA4C5A7265A241CC0B1CF"}]
    for fixture in Fixtures
    {
        let source = expect File.readAllBytes(videoFixturePath(fixture.name))
        let frame  = expect decodeVp9Picture(expect ivfPacket(source.toSlice(), 0))
        Swag.require(vp9Digest(ref frame) == fixture.digest, fixture.name)
        Swag.require(frame.format.matrix == .Identity and not frame.format.studioRange)
    }
}

// An intra-only picture changes the format, and the references kept from before no longer fit it.
#test
{
    let deep    = expect File.readAllBytes(videoFixturePath("vp9-profile2-inter-10.ivf"))
    let regular = expect File.readAllBytes(videoFixturePath("vp9-profile0-intra-only.ivf"))
    let packet  = expect ivfPacket(regular.toSlice(), 1)
    let index   = expect Vp9.indexPacket(packet)
    let key     = expect ivfPacket(deep.toSlice(), 0)
    let inter   = expect ivfPacket(deep.toSlice(), 1)
    var decoder: Vp9.Decoder
    discard expect decoder.decodeFrame(key)
    discard expect decoder.decodeFrame(packet[0 until index.frameSizes[0]])
    var outcome: Swag.Error
    discard catch decoder.decodeFrame(inter) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    // The next key restores the sequence.
    discard expect decoder.decodeFrame(key)
    discard expect decoder.decodeFrame(inter)
}

// Export rounds deep samples, saturates at white and keeps the layout.
#test
{
    var surface: Vp9.Surface
    surface.resize(18, 2, {bitDepth: 10, shiftX: 1, shiftY: 0, matrix: .Bt2020, studioRange: false})
    let luma = cast([*] u16, surface.luma.storage())
    for index in 36_u64
    {
        luma[index] = 1023
    }

    luma[0]  = 0
    luma[1]  = 1
    luma[2]  = 2
    luma[17] = 514
    let blue = cast([*] u16, surface.chromaB.storage())
    let red  = cast([*] u16, surface.chromaR.storage())
    for index in 18_u64
    {
        blue[index] = cast(u16, index * 4)
        red[index]  = cast(u16, 512 + index * 4 + 1)
    }

    var picture: PlanarFrame
    surface.copyTo(ref picture)
    Swag.require(picture.isValid() and picture.strideChroma == 9 and picture.chromaHeight() == 2)
    Swag.require(picture.matrix == .Bt2020 and not picture.studioRange)
    Swag.require(picture.luma[0] == 0 and picture.luma[1] == 0 and picture.luma[2] == 1)
    Swag.require(picture.luma[3] == 255 and picture.luma[17] == 129 and picture.luma[35] == 255)
    for index in 18_u64
    {
        Swag.require(picture.chromaB[index] == cast(u8, index) and picture.chromaR[index] == cast(u8, 128 + index))
    }
}

// Planar YUV cannot halve chroma on its height alone, so its rows are interpolated.
#test
{
    const Expected = [100_u8, 110, 130, 140]

    func check!{T}(bitDepth: u32)
    {
        var surface: Vp9.Surface
        surface.resize(3, 4, {bitDepth: bitDepth, shiftX: 0, shiftY: 1})
        let scale = 1_u32 << (bitDepth - 8)
        for index in 3_u64
        {
            for plane in [surface.chromaB.storage(), surface.chromaR.storage()]
            {
                let samples = cast([*] T, plane)
                samples[index]     = cast(T, 100 * scale)
                samples[index + 3] = cast(T, 140 * scale)
            }
        }

        var picture: PlanarFrame
        surface.copyTo(ref picture)
        Swag.require(picture.isValid() and picture.strideChroma == 3 and picture.chromaHeight() == 4)
        for row in 4_u64
        {
            for column in 3_u64
            {
                Swag.require(picture.chromaB[row * picture.strideChroma + column] == Expected[row])
                Swag.require(picture.chromaR[row * picture.strideChroma + column] == Expected[row])
            }
        }
    }

    check!{u8}(8)
    check!{u16}(10)
    check!{u16}(12)
}

// Damaged packets of each format fail or decode, and never read or write out of their planes.
#test
{
    for name in ["vp9-profile1-inter-422.ivf", "vp9-profile1-inter-440.ivf", "vp9-profile2-inter-12.ivf", "vp9-profile3-inter-444-12.ivf"]
    {
        let source = expect File.readAllBytes(videoFixturePath(name))
        var random = 0x2545F491_u32
        var decoded: u64
        for 40
        {
            var decoder: Vp9.Decoder
            for rank in 3_u64
            {
                var packet: Array!{u8}
                packet.add(expect ivfPacket(source.toSlice(), rank))
                for 3
                {
                    random = cast #wrap(u32, cast(u64, random) * 1_664_525 + 1_013_904_223)
                    let position = (random >> 8) % packet.count
                    packet[position] = packet[position] ^ cast(u8, 1 << (random & 7))
                }

                var outcome: Swag.Error
                discard catch decoder.decodeFrame(packet.toSlice()) into outcome
                decoded += outcome.value() == null ? 1 : 0
            }
        }

        Swag.require(decoded > 0, name)
    }
}
