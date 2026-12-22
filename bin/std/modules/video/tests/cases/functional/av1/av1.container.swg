#global private

using Core, Core.Errors, Pixel

// Decodes one displayed picture and compares its samples and presentation time.
func checkPicture(reader: *Reader, digests: [..] const String, rank: u64)
{
    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, rank)
    Swag.require(picture.isValid() and picture.width == 176 and picture.height == 144 and picture.studioRange)
    var packed: Array!{u8}
    packed.add(picture.luma.toSlice())
    packed.add(picture.chromaB.toSlice())
    packed.add(picture.chromaR.toSlice())
    Swag.require(av1Digest(packed.toSlice()) == digests[rank])
    Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), cast(f64, rank) / 25, 0.001))
}

// Reads every picture in order, then others in any order, from a file and from memory.
func checkFile(name: string, keyInterval: u64)
{
    let path    = videoFixturePath(name)
    let digests = av1Digests(name)
    Swag.require(Reader.canOpen(path))
    var reader = expect Reader.open(path)
    Swag.require(reader.streamInfo().codecName == "AV1" and reader.hasPlanarFrames())
    Swag.require(reader.width() == 176 and reader.height() == 144)
    for rank in digests.count
    {
        checkPicture(ref reader, digests.toSlice(), rank)
    }

    Swag.require(reader.frameCount() == digests.count)
    for rank in [digests.count - 1, 1, keyInterval + 3, keyInterval - 1, keyInterval, 2 * keyInterval + 1, 0, 9]
    {
        checkPicture(ref reader, digests.toSlice(), rank)
    }

    // A fresh reader starts anywhere from the key picture before.
    let bytes = expect File.readAllBytes(path)
    for rank in [2 * keyInterval + 5, 7_u64]
    {
        var memory = expect Reader.openMemory(name, bytes.toSlice(), pictureOnly: true)
        checkPicture(ref memory, digests.toSlice(), rank)
        Swag.require(memory.syncFrameAt(1) == keyInterval and memory.syncFrameAt(keyInterval) == keyInterval)
    }
}

// Packets that repeat a hidden picture take three bytes, in groups of 16 pictures.
#test
{
    checkFile("av1-libaom-hidden.webm", 16)
}

// The Opus track keeps its own timeline beside the pictures.
#test
{
    var reader = expect Reader.open(videoFixturePath("av1-libaom-hidden.webm"))
    var tries  = 0
    while reader.audioTrackCount() == 0 and tries < 1000
    {
        Threading.Thread.sleep(1_ms)
        tries += 1
    }

    Swag.require(reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Opus and sound.sampleRateHz() == 48_000)
    Swag.require(sound.numChannels() == 1 and sound.sampleFrameCount() == 92_160)
    Swag.require(Math.isEqualEpsilon(reader.durationInSeconds(), 1.92, 0.01))
}

// Samples of ten bits are rounded to eight.
#test
{
    checkFile("av1-svt-main10.mp4", 13)
}

#test
{
    checkFile("av1-rav1e-fragments.mp4", 12)
}

// Movie fragments hold the pictures alone or with their sound.
#test
{
    checkFile("av1-libaom-fragments-sound.mp4", 16)
    let reader = expect Reader.open(videoFixturePath("av1-libaom-fragments-sound.mp4"))
    Swag.require(reader.audioTrackCount() == 1)
}

// The coded size changes between key pictures, and planes follow it.
#test
{
    let digests = av1Digests("av1-aom-sizeup.mkv")
    var reader  = expect Reader.open(videoFixturePath("av1-aom-sizeup.mkv"))
    var picture: PlanarFrame
    for rank in digests.count
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        var packed: Array!{u8}
        packed.add(picture.luma.toSlice())
        packed.add(picture.chromaB.toSlice())
        packed.add(picture.chromaR.toSlice())
        Swag.require(av1Digest(packed.toSlice()) == digests[rank])
    }
}

// The configuration record states its version and holds whole units.
#test
{
    func failure(bytes: [..] const u8)->String
    {
        var outcome: Swag.Error
        discard catch Av1.readConfigurationRecord(bytes) into outcome
        return av1Failure(ref outcome)
    }

    Swag.require(failure([0x81, 0, 0]) == "AV1 configuration is truncated")
    Swag.require(failure([0x82, 0, 0x0C, 0]) == "AV1 configuration version is unsupported")
    Swag.require(failure([0x81, 0x60, 0x0C, 0]) == "AV1 decoding supports profiles 0 through 2")
    Swag.require(failure([0x81, 0, 0x0C, 0, 0x0A, 11, 0]) == "AV1 unit is truncated")
    Swag.require(failure([0x81, 0, 0x0C, 0]) == "")
    let summary = Av1.summarizePacket([0x32, 0x40])
    Swag.require(summary.showsPicture and not summary.startsWithKey)
}
