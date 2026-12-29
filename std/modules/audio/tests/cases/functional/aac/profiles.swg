#global #[Swag.StrictSafety]
#global private

using Core, Core.Errors

// The reference windows hold 4096 frames of FFmpeg's decode, from the first frame of the fifth packet.
const WindowStart = 4096_u64

func requireReference(fileName, referenceName: string, sampleRate: u32)
{
    let soundPath = audioGetTestFixturePath(fileName)
    let sound = expect SoundFile.load(soundPath)
    Swag.require(sound.numChannels() == 2 and sound.sampleRateHz() == sampleRate, fileName)
    Swag.require(sound.sampleFrameCount() == 12 * 1024, fileName)

    let bytes  = expect File.readAllBytes(audioGetTestFixturePath(referenceName))
    let window = audioPcm16Samples(bytes.toSlice())
    let whole  = expect audioDecodeSoundPcm16(ref sound)
    for sample, index in window
    {
        Swag.require(Math.abs(cast(s32, whole[WindowStart * 2 + index]) - cast(s32, sample)) <= 2, fileName)
    }

    // The prediction needs the packets before a seek.
    for first in [1_000_u64, 6_000, 9_500]
    {
        var played: Array!{s16}
        played.resize(4096)
        expect sound.decodePcm16(first, played.toSlice())
        Swag.require(Slice.equals(played.toSlice(), whole.toSlice()[2 * first until 2 * first + 4096]), fileName)
    }
}

// Each profile and rate reads the same in every container that carries it.
#test
{
    for name in ["aac-main-stereo-48000.aac", "aac-main-stereo-48000.latm", "aac-main-stereo-48000.m4a"]
    {
        requireReference(name, "aac-main-stereo-48000.pcm", 48_000)
    }

    for name in ["aac-ltp-stereo-44100.aac", "aac-ltp-stereo-44100.caf", "aac-ltp-stereo-44100.mka"]
    {
        requireReference(name, "aac-ltp-stereo-44100.pcm", 44_100)
    }

    for name in ["aac-lc-stereo-37800.latm", "aac-lc-stereo-37800.caf", "aac-lc-stereo-37800.m4a", "aac-lc-stereo-37800.mka"]
    {
        requireReference(name, "aac-lc-stereo-37800.pcm", 37_800)
    }

    requireReference("aac-lc-stereo-7350.aac", "aac-lc-stereo-7350.pcm", 7_350)
}

func requireConfig(record: [..] const u8, objectType: Aac.ObjectType, sampleRate, rateIndex: u32)
{
    let config = expect Aac.AudioConfig.parse(record)
    Swag.require(config.objectType == objectType and config.coreRate() == sampleRate)
    Swag.require(config.rateIndex == rateIndex and config.coreChannels() == 2)
    let copy = expect Aac.AudioConfig.parse(config.toRecord().toSlice())
    Swag.require(copy.matches(ref config))
}

func requireRefusal(record: [..] const u8, message: string)
{
    var error: Swag.Error
    discard catch Aac.AudioConfig.parse(record) into error
    Swag.require(error.value() is InvalidFormatError or error.value() is UnsupportedFormatError, message)
    Swag.require(Core.Errors.message(error.value()) == message, message)
}

// A rate that no index names uses the tables of the nearest one, and an index can also be spelled in full.
#test
{
    requireConfig([0x0A, 0x10], .Main, 44_100, 4)
    requireConfig([0x22, 0x10], .LongTermPrediction, 44_100, 4)
    requireConfig([0x17, 0x80, 0x49, 0xD4, 0x10], .LowComplexity, 37_800, 4)
    requireConfig([0x17, 0x80, 0x56, 0x22, 0x10], .LowComplexity, 44_100, 4)
    requireConfig([0x16, 0x10], .LowComplexity, 7_350, 11)
}

// What is left out is refused by its name.
#test
{
    requireRefusal([0x17, 0x80, 0x00, 0x00, 0x10], "AAC configuration states no sample rate")
    requireRefusal([0x16, 0x90], "AAC configuration states no sample rate")
    requireRefusal([0x2F, 0x80, 0x27, 0x10, 0x17, 0x80, 0x4E, 0x20, 0x08, 0x00], "AAC band replication does not support this sample rate")
    requireRefusal([0x2B, 0x11, 0x84, 0x00], "AAC band replication is supported over the Low Complexity profile only")
    requireRefusal([0x0A, 0x14], "960-sample frames of AAC Main and AAC LTP are not supported")
    requireRefusal([0x1A, 0x10], "AAC Scalable Sample Rate (SSR) is not supported")
    requireRefusal([0xBA, 0x10], "AAC Low Delay (AAC-LD) is not supported")
    requireRefusal([0xF8, 0xE8, 0x40], "AAC Enhanced Low Delay (AAC-ELD) is not supported")
    requireRefusal([0xF9, 0x48, 0x40], "xHE-AAC (USAC) is not supported")
}

func decodeFile(path: string) fail
{
    let sound = try SoundFile.load(path)
    discard try audioDecodeSoundPcm16(ref sound)
}

// The refusal keeps the name in the containers whose configuration holds one.
#test
{
    const Source = [0xEB_u8, 0x09, 0x8A, 0x00]
    let cases: [..] const struct {record: [2] u8, message: string} = [
        {[0xBB, 0x09], "AAC Low Delay (AAC-LD) is not supported"},
        {[0xF8, 0xE8], "AAC Enhanced Low Delay (AAC-ELD) is not supported"},
        {[0xF9, 0x48], "xHE-AAC (USAC) is not supported"}]
    for extension in ["caf", "m4a", "mka"]
    {
        let name  = Format.toString("he-aac-960-v2-48000.%", extension)
        let bytes = expect File.readAllBytes(audioGetTestFixturePath(name.toString()))
        var at    = 0_u64
        while not Slice.equals(bytes[at until at + Source.count], Source)
        {
            at += 1
        }

        for item in cases
        {
            var changed: Array!{u8}
            changed.add(bytes.toSlice())
            changed[at]     = item.record[0]
            changed[at + 1] = item.record[1]
            let path = audioTempPath("aac-refusal", extension)
            defer discard catch File.delete(path)
            discard expect File.writeAllBytes(path, changed.toSlice())

            var error: Swag.Error
            catch decodeFile(path) into error
            Swag.require(error.value() is UnsupportedFormatError, extension)
            Swag.require(Core.Errors.message(error.value()) == item.message, extension)
        }
    }
}
