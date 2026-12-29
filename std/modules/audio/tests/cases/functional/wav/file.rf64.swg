#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

// Returns a mono PCM16 file at 1 kHz whose sizes are in a `ds64` chunk, but for the ones given here.
func longFile(marker: string, dataSize: u64, shortDataSize: u32, samples: [..] const s16)->Array!{u8}
{
    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeBytes(cast([..] const u8, marker))
    writer.writeLittleEndian(Swag.U32.Max)
    writer.writeBytes(cast([..] const u8, "WAVEds64"))
    writer.writeLittleEndian(40_u32)
    writer.writeLittleEndian(0_u64)     // RIFF size, written below.
    writer.writeLittleEndian(dataSize)
    writer.writeLittleEndian(cast(u64, samples.count))

    // One other chunk leaves its size to this one.
    writer.writeLittleEndian(1_u32)
    writer.writeBytes(cast([..] const u8, "bext"))
    writer.writeLittleEndian(3_u64)
    writer.writeBytes(cast([..] const u8, "bext"))
    writer.writeLittleEndian(Swag.U32.Max)
    writer.writeBytes([1_u8, 2, 3, 0])     // One byte of padding.
    writer.writeBytes(cast([..] const u8, "fmt "))
    writer.writeLittleEndian(16_u32)
    writer.writeLittleEndian(1_u16)
    writer.writeLittleEndian(1_u16)
    writer.writeLittleEndian(1_000_u32)
    writer.writeLittleEndian(2_000_u32)
    writer.writeLittleEndian(2_u16)
    writer.writeLittleEndian(16_u16)
    writer.writeBytes(cast([..] const u8, "data"))
    writer.writeLittleEndian(shortDataSize)
    for sample in samples
    {
        writer.writeLittleEndian(sample)
    }

    writer.setPosition(20)
    writer.writeLittleEndian(cast(u64, bytes.count - 8))
    return bytes
}

// The sizes of the `ds64` chunk count where a header leaves them out, and only there.
#test
{
    let path = audioTempPath("rf64", "wav")
    defer discard catch File.delete(path)
    const Samples: [4] s16 = [100, -200, 300, -400]
    for marker in ["RF64", "BW64"]
    {
        for shortSize in [Swag.U32.Max, 8]
        {
            var bytes     = longFile(marker, shortSize == 8 ? 0 : 8, shortSize, Samples)
            var extension = ""
            Swag.require(SoundFile.tryDetectFormat(bytes.toSlice(), ref extension) and extension == ".wav")

            // What follows the sound is not part of it.
            bytes.add(cast([..] const u8, "LIST"))
            bytes.add([4_u8, 0, 0, 0, 9, 9, 9, 9])
            expect File.writeAllBytes(path, bytes.toSlice())
            for preload in [false, true]
            {
                let sound = expect SoundFile.load(path, preloadData: preload)
                Swag.require(sound.sampleFrameCount() == Samples.count and not sound.isIncomplete())
                Swag.require(Slice.equals((expect audioDecodeSoundPcm16(ref sound)).toSlice(), Samples))
            }
        }
    }

    // A cut file keeps its complete samples.
    let whole = longFile("RF64", 8, Swag.U32.Max, Samples)
    expect File.writeAllBytes(path, whole.toSlice()[until whole.count - 3])
    let cut = expect SoundFile.load(path)
    Swag.require(cut.isIncomplete() and cut.sampleFrameCount() == 2)

    // Sizes that nothing can hold do not wrap around.
    let huge = longFile("RF64", Swag.U64.Max, Swag.U32.Max, Samples)
    expect File.writeAllBytes(path, huge.toSlice())
    let clamped = expect SoundFile.load(path)
    Swag.require(clamped.isIncomplete() and clamped.sampleFrameCount() == Samples.count)
}

// A missing, short, or inconsistent `ds64` chunk is refused.
#test
{
    let path = audioTempPath("rf64-invalid", "wav")
    defer discard catch File.delete(path)
    let source = longFile("RF64", 8, Swag.U32.Max, [1_s16, 2, 3, 4])
    let cases: [..] const struct {at: u64, value: u8} = [
        {at: 12, value: 0x78},     // Another chunk comes first.
        {at: 16, value: 20},       // Too short for its fields.
        {at: 19, value: 0x7F},     // Longer than the file.
        {at: 44, value: 9},        // More entries than the chunk holds.
        {at: 48, value: 0x78}]     // No entry gives the size of a chunk that needs one.
    for item in cases
    {
        var bytes = source
        bytes[item.at] = item.value
        expect File.writeAllBytes(path, bytes.toSlice())
        requireError(try SoundFile.load(path), InvalidFormatError)
    }
}

// A recording grows into an RF64 file at the first flush that needs 64-bit sizes.
#test
{
    requireRf64Growth(silenceBytes: 4_096, shortSizeLimit: 4_300)
}
