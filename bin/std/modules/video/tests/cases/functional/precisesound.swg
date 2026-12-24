#global private

using Core, Audio

struct PreciseCase
{
    name: string
    bits: u32
    crc:  u32
}

// Sound of 24 bits in video containers, with the checksum of the Float32 samples that FFmpeg gives from the first picture on.
const Precise: [2] PreciseCase = [
    {name: "ffmpeg-prores-pcm-96khz.mov",   bits: 24, crc: 0x59DB_45D3},
    {name: "ffmpeg-mpeg2-pcm24-stereo.vob", bits: 24, crc: 0xE488_C1EF}]

// The sound track of a video states the precision of its source, and gives every bit of it.
#test
{
    for item in Precise
    {
        let reader = expect Reader.open(videoFixturePath(item.name))
        let sound  = unwrap reader.audioTrack(0)
        Swag.require(sound.sampleValidBits() == item.bits and sound.preciseEncoding() == .Float32, item.name)
        var samples: Array!{f32}
        samples.resize(sound.sampleFrameCount() * sound.numChannels())
        expect sound.decodeFloat32(0, samples.toSlice())
        let bytes = Swag.makeSlice(cast([*] const u8, samples.storage()), samples.count * #sizeof(f32))
        let crc   = Hash.Crc32.compute(bytes)
        Swag.require(crc == item.crc, Format.toString("%: % samples, %", item.name, samples.count, crc))
    }
}
