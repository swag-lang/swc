#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()
    let path  = videoFixturePath("edited-heif-sequence.heics")
    let bytes = expect File.readAllBytes(path.toString())
    Swag.require(Reader.canOpen("sequence.HEICS") and Reader.canOpen("sequence.HEIFS"))
    var reader = expect Reader.openMemory(path.toString(), bytes.toSlice())
    let first  = expect reader.decodeFrame(0)
    let last   = expect reader.decodeFrame(2)
    Swag.require(reader.width() == 96 and reader.height() == 64 and reader.frameCount() == 3)
    let start = expect Image.load(path)
    let probe = expect Image.decode("sequence.HEIFS", bytes.toSlice(), DecodeOptions{decodePixels: false})
    Swag.require(probe.width == 96 and
                 probe.height == 64 and
                 probe.pixelFormat == .RGB8 and
                 not probe.pixels.count)
    Swag.require(start.width == 96 and start.height == 64 and start.pixelFormat == .RGB8)
    let firstChecksum = Hash.Crc32.compute(first.pixels.toSlice())
    Swag.require(Hash.Crc32.compute(start.pixels.toSlice()) == firstChecksum)
    Swag.require(Hash.Crc32.compute(last.pixels.toSlice()) != firstChecksum)
}

#test
{
    let path   = videoFixturePath("edited-heif-sequence-edits.heics")
    let bytes  = expect File.readAllBytes(path.toString())
    var reader = expect Reader.openMemory(path.toString(), bytes.toSlice())
    Swag.require(reader.frameCount() == 5)
    Swag.require(Math.abs(reader.frameTimestamp(0) - 0.2) < 0.0001)
    Swag.require(Math.abs(reader.frameTimestamp(2) - 0.7) < 0.0001)
    let a      = expect reader.decodeFrame(0)
    let b      = expect reader.decodeFrame(1)
    let c      = expect reader.decodeFrame(2)
    let d      = expect reader.decodeFrame(3)
    let e      = expect reader.decodeFrame(4)
    let first  = Hash.Crc32.compute(a.pixels.toSlice())
    let second = Hash.Crc32.compute(b.pixels.toSlice())
    Swag.require(first != second and first == Hash.Crc32.compute(c.pixels.toSlice()))
    Swag.require(second == Hash.Crc32.compute(d.pixels.toSlice()) and second != Hash.Crc32.compute(e.pixels.toSlice()))
}
