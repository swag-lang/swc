#global #[Swag.StrictSafety]
#global private

using Core

// The header and extension routes select the same decoder, including the Ogg codec aliases.
#test
{
    let temporary = audioTempPath("signature", "dat")
    defer discard catch File.delete(temporary)

    const Sounds = [
        {name: "pcm16-stereo.wav",              format: ".wav"},
        {name: "flac-stereo-44100.flac",        format: ".flac"},
        {name: "mp3-stereo-44100.mp3",          format: ".mp3"},
        {name: "aac-lc-stereo-44100.aac",       format: ".aac"},
        {name: "ffmpeg-latm-stereo-32000.latm", format: ".latm"},
        {name: "ac3-5.1-48000.ac3",             format: ".ac3"},
        {name: "eac3-stereo-48000.eac3",        format: ".eac3"},
        {name: "dts-stereo-44100.dts",          format: ".dts"},
        {name: "vorbis-mono-48000.ogg",         format: ".ogg"},
        {name: "opus-stereo-48000.opus",        format: ".ogg"},
        {name: "flac-stereo-44100.oga",         format: ".ogg"},
        {name: "flac-stereo-44100.mka",         format: ".mka"},
        {name: "alac-stereo-44100.m4a",         format: ".m4a"},
        {name: "wavpack-mono8-22050.wv",        format: ".wv"},
        {name: "ape-high-mono-48000.ape",       format: ".ape"}]

    for fixture in Sounds
    {
        let original    = audioGetTestFixturePath(fixture.name)
        let bytes       = expect File.readAllBytes(original)
        var extension   = ""
        let foundFormat = SoundFile.tryDetectFormat(bytes.toSlice(), ref extension)
        Swag.require(foundFormat and extension == fixture.format, fixture.name)

        expect File.writeAllBytes(temporary, bytes.toSlice())
        let named = expect SoundFile.load(original, preloadData: false)
        let found = expect SoundFile.load(temporary, preloadData: false)
        Swag.require(found.sampleEncoding() == named.sampleEncoding() and found.sampleFrameCount() == named.sampleFrameCount(), fixture.name)
        Swag.require(found.sampleRateHz() == named.sampleRateHz() and found.numChannels() == named.numChannels(), fixture.name)
    }
}

// A container marker, a tag in isolation and a short sync word do not select a sound decoder.
#test
{
    const RiffAvi:   [12] u8 = ['R', 'I', 'F', 'F', 4, 0, 0, 0, 'A', 'V', 'I', ' ']
    const RiffWebp:  [12] u8 = ['R', 'I', 'F', 'F', 4, 0, 0, 0, 'W', 'E', 'B', 'P']
    const Id3:       [10] u8 = ['I', 'D', '3', 4, 0, 0, 0, 0, 0, 0]
    const DolbySync: [2] u8  = [0x0B, 0x77]
    const IsoMedia:  [16] u8 = [0, 0, 0, 16, 'f', 't', 'y', 'p', 'i', 's', 'o', 'm', 0, 0, 0, 0]
    Swag.require(not SoundFile.tryDetectFormat(RiffAvi) and not SoundFile.tryDetectFormat(RiffWebp))
    Swag.require(not SoundFile.tryDetectFormat(Id3) and not SoundFile.tryDetectFormat(DolbySync))
    var unchanged = "original"
    let contained = SoundFile.tryDetectFormat(IsoMedia, ref unchanged)
    Swag.require(not contained and unchanged == "original" and not SoundFile.canLoad("clip.mp4"))

    let multichannel = expect File.readAllBytes(audioGetTestFixturePath("opus-5.1-mapping-family1.opus"))
    Swag.require(SoundFile.tryDetectFormat(multichannel.toSlice()))
    let supported = expect File.readAllBytes(audioGetTestFixturePath("opus-stereo-48000.opus"))
    Swag.require(not SoundFile.tryDetectFormat(supported.toSlice()[until 27]))
}
