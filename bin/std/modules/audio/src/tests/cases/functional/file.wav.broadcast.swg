#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

func appendBroadcastExtension(wave: *Array!{u8}, payload: [..] const u8)
{
    var writer = ByteStream.openWrite(wave)
    writer.setPosition(wave.count)
    writer.writeBytes(cast([..] const u8, "bext"))
    writer.writeLittleEndian(cast(u32, payload.count))
    writer.writeBytes(payload)
    if payload.count & 1
    {
        writer.writeLittleEndian(0_u8)
    }

    writer.setPosition(4)
    writer.writeLittleEndian(cast(u32, wave.count - 8))
}

#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("audio-broadcast-%.bin", Guid128.random()))
    defer discard catch File.delete(path)

    var payload: Array!{u8}
    payload.resize(603)     // Fixed extension followed by one coding history byte.
    var writer = ByteStream.openWrite(ref payload)
    writer.writeBytes(cast([..] const u8, "Location recording\r\nWild track"))
    writer.setPosition(256)
    writer.writeBytes(cast([..] const u8, "Field recorder"))
    writer.setPosition(288)
    writer.writeBytes(cast([..] const u8, "S01-A-001"))
    writer.setPosition(320)
    writer.writeBytes(cast([..] const u8, "2018-09-22"))
    writer.writeBytes(cast([..] const u8, "13-31-09"))
    writer.writeLittleEndian(0x0000_0001_1234_5678_u64)
    writer.writeLittleEndian(2_u16)
    payload[602] = 'A'

    var wave = expect File.readAllBytes(audioGetTestFixturePath("pcm16-stereo.wav"))
    appendBroadcastExtension(ref wave, payload.toSlice())
    expect File.writeAllBytes(path, wave.toSlice())
    Swag.require(not SoundTags.read(path).broadcastWave.present)
    let tags = SoundTags.read(path, SoundTagReadFlags.BroadcastWave)
    Swag.require(tags.isEmpty() and tags.broadcastWave.present)
    Swag.require(tags.broadcastWave.description == "Location recording\r\nWild track")
    Swag.require(tags.broadcastWave.originator == "Field recorder")
    Swag.require(tags.broadcastWave.originatorReference == "S01-A-001")
    Swag.require(tags.broadcastWave.originationDate == "2018-09-22")
    Swag.require(tags.broadcastWave.originationTime == "13-31-09")
    Swag.require(tags.broadcastWave.timeReference == 0x0000_0001_1234_5678_u64)
    Swag.require(tags.broadcastWave.version == 2)
    let sound = expect SoundFile.load(path, preloadData: false)
    Swag.require(sound.sampleFrameCount() == 2 and sound.numChannels() == 2)
}

// A short or ambiguous extension cannot overwrite otherwise playable WAV data.
#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("audio-broadcast-invalid-%.wav", Guid128.random()))
    defer discard catch File.delete(path)

    let source = expect File.readAllBytes(audioGetTestFixturePath("pcm16-stereo.wav"))
    var payload: [602] u8
    for duplicate in [false, true]
    {
        var wave = source
        if duplicate
        {
            appendBroadcastExtension(ref wave, payload)
        }

        appendBroadcastExtension(ref wave, payload[until 601])
        expect File.writeAllBytes(path, wave.toSlice())
        Swag.require(not SoundTags.read(path, SoundTagReadFlags.BroadcastWave).broadcastWave.present)
        let sound = expect SoundFile.load(path, preloadData: false)
        Swag.require(sound.sampleFrameCount() == 2)
    }
}

#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("audio-broadcast-empty-%.wav", Guid128.random()))
    defer discard catch File.delete(path)

    var wave = expect File.readAllBytes(audioGetTestFixturePath("pcm16-stereo.wav"))
    var payload: [602] u8
    payload[0]   = 0xFF
    payload[256] = 'A'
    appendBroadcastExtension(ref wave, payload)
    expect File.writeAllBytes(path, wave.toSlice())
    let tags = SoundTags.read(path, SoundTagReadFlags.BroadcastWave)
    Swag.require(tags.broadcastWave.present and
                 tags.broadcastWave.timeReference == 0 and
                 tags.broadcastWave.version == 0)
    Swag.require(tags.broadcastWave.description.isEmpty() and tags.broadcastWave.originator == "A")
}
