#global internal

using Core, Core.Errors

// Appends the samples of a picture as packed native planes, the form of the reference digests.
// A monochrome picture gets the constant chroma its reference stores.
func packAv1Picture(surface: *const Av1.Surface, packed: *Array!{u8})
{
    let size = surface.bitDepth > 8 ? 2_u64 : 1_u64
    for plane in surface.planeCount
    {
        for row in cast(u64, surface.planeHeight(plane))
        {
            let source = unwrap surface.planes[plane] + row * surface.strides[plane] * size
            packed.add(Swag.makeSlice(source, surface.planeWidth(plane) * size))
        }
    }

    if surface.planeCount == 1
    {
        let middle = 128_u32 << (surface.bitDepth - 8)
        for index in cast(u64, (surface.width + 1) / 2) * ((surface.height + 1) / 2) * 2 * size
        {
            packed.add(cast(u8, size == 1 ? middle : (middle >> cast(u32, (index & 1) * 8)) & 0xFF))
        }
    }
}

// Reads the MD5 digests of a fixture, one line for each picture.
func av1Digests(name: string)->Array!{String}
{
    let text = expect File.readAllText(videoFixturePath(Format.toString("%.md5", name).toString()))
    var result: #returntype
    for line in Tokenize.splitLines(text.toString()) where line.count
    {
        result.add(String.toUpper(line, .Latin1))
    }

    return #move result
}

func av1Digest(bytes: [..] const u8)->String => Hash.Md5.toString(Hash.Md5.compute(bytes))

// Returns the message of a format failure, or an empty string without a failure.
func av1Failure(outcome: *Swag.Error)->String
{
    let error = outcome.value()
    if error is InvalidFormatError
    {
        return String.from(cast(*const InvalidFormatError, unwrap error.buffer).message)
    }

    if error is UnsupportedFormatError
    {
        return String.from(cast(*const UnsupportedFormatError, unwrap error.buffer).message)
    }

    Swag.require(error == null)
    return ""
}
