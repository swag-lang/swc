#global private

using Core, Core.Errors, Swag

const IvfHeaderSize      = 32_u64
const IvfFrameHeaderSize = 12_u64

// Adds a size in base 128, least significant digits first.
func addSize(target: *Array!{u8}, size: u64)
{
    var rest = size
    while rest > 0x7F
    {
        target.add(cast(u8, rest & 0x7F) | 0x80)
        rest >>= 7
    }

    target.add(cast(u8, rest))
}

func readSize(bytes: [..] const u8, position: *u64)->u64
{
    var result = 0_u64
    var shift  = 0_u32
    while true
    {
        let byte = bytes[deref position]
        deref position += 1
        result         |= cast(u64, byte & 0x7F) << shift
        shift          += 7
        if byte < 0x80
        {
            return result
        }
    }
}

// Writes a temporal unit in the form of Annex B. One unit out of two keeps the size it states itself.
func addAnnexB(target: *Array!{u8}, packet: [..] const u8)
{
    var frame:    Array!{u8}
    var position: u64
    var count:    u64
    while position < packet.count
    {
        let start      = position
        let headerSize = packet[start] & 4 ? 2_u64 : 1_u64
        position += headerSize
        let size = readSize(packet, ref position)
        if count & 1
        {
            addSize(ref frame, position + size - start)
            frame.add(packet[start until position + size])
        }
        else
        {
            addSize(ref frame, headerSize + size)
            frame.add(packet[start] & 0xFD)
            frame.add(packet[start + 1 until start + headerSize])
            frame.add(packet[position until position + size])
        }

        position += size
        count    += 1
    }

    var prefix: Array!{u8}
    addSize(ref prefix, frame.count)
    addSize(target, prefix.count + frame.count)
    target.add(prefix.toSlice())
    target.add(frame.toSlice())
}

// Returns the packets of an IVF fixture without their container, one after the other.
func bareStream(name: string, annexB: bool)->Array!{u8}
{
    let bytes    = expect File.readAllBytes(videoFixturePath(name))
    var position = IvfHeaderSize
    var result: #returntype
    while position < bytes.count
    {
        let start = position + IvfFrameHeaderSize
        let size  = Math.make32(bytes[position + 3], bytes[position + 2], bytes[position + 1], bytes[position])
        position = start + size
        let packet = bytes.toSlice()[start until position]
        if annexB
        {
            addAnnexB(ref result, packet)
        }
        else
        {
            result.add(packet)
        }
    }

    return result
}

func requireSamePictures(reader, whole: *Reader)
{
    Swag.require(reader.frameCount() == whole.frameCount())
    Swag.require(reader.width() == whole.width() and reader.height() == whole.height())
    var picture, expected: PlanarFrame
    for index in whole.frameCount()
    {
        expect whole.decodeFramePlanesInto(ref expected, index)
        expect reader.decodeFramePlanesInto(ref picture, index)
        Swag.require(picture.luma.toSlice() == expected.luma.toSlice())
        Swag.require(picture.chromaB.toSlice() == expected.chromaB.toSlice())
        Swag.require(picture.chromaR.toSlice() == expected.chromaR.toSlice())
    }
}

// A stream without a container shows the pictures of the one it was taken from, in both forms and
// whatever its name says.
#test
{
    for name in ["av1-aom-motion-field.ivf", "av1-aom-spatial-layers.ivf", "av1-aom-temporal-layers.ivf", "av1-switch.ivf"]
    {
        var whole = expect Reader.open(videoFixturePath(name))
        for annexB in [false, true]
        {
            let bytes  = bareStream(name, annexB)
            var reader = expect Reader.openMemory("stream", bytes.toSlice())
            Swag.require(reader.streamFormat().extensions == ".obu;.av1")
            Swag.require(reader.streamInfo().codecName == "AV1" and reader.frameRate().isValid())
            requireSamePictures(ref reader, ref whole)
        }
    }
}

// A picture reached by a seek is the one that playing the stream shows.
#test
{
    var whole = expect Reader.open(videoFixturePath("av1-aom-motion-field.ivf"))
    for annexB in [false, true]
    {
        let bytes = bareStream("av1-aom-motion-field.ivf", annexB)
        for index in reversed(whole.frameCount())
        {
            var reader = expect Reader.openMemory("stream.obu", bytes.toSlice())
            var picture, expected: PlanarFrame
            expect whole.decodeFramePlanesInto(ref expected, index)
            expect reader.decodeFramePlanesInto(ref picture, index)
            Swag.require(picture.luma.toSlice() == expected.luma.toSlice())
        }
    }
}

// A stream that stops inside a temporal unit keeps the ones before it, and one that stops inside the
// first has none.
#test
{
    for annexB in [false, true]
    {
        let bytes = bareStream("av1-aom-motion-field.ivf", annexB)
        let whole = expect Reader.openMemory("whole.obu", bytes.toSlice())
        let cut   = expect Reader.openMemory("cut.obu", bytes.toSlice()[until bytes.count - 1])
        Swag.require(cut.frameCount() == whole.frameCount() - 1)
        requireError(try Reader.openMemory("start.obu", bytes.toSlice()[until 40]), InvalidFormatError)
    }
}

// A unit of Annex B whose sizes do not fit in each other keeps its place, and its picture is missing.
#test
{
    var bytes    = bareStream("av1-aom-motion-field.ivf", annexB: true)
    var position = 0_u64
    let first    = readSize(bytes.toSlice(), ref position)
    position += first
    discard readSize(bytes.toSlice(), ref position)

    // The size of the first unit now exceeds the frame that holds it.
    discard readSize(bytes.toSlice(), ref position)
    bytes[position] = 0x7F

    var reader = expect Reader.openMemory("damaged.obu", bytes.toSlice())
    Swag.require(reader.frameCount() == 4)
    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, 0)
    requireError(try reader.decodeFramePlanesInto(ref picture, 1), InvalidFormatError)
    Swag.require(not reader.missingFramesAt(1).isEmpty())
}
