//! Format: MPEG-4 elementary stream descriptors, ISO/IEC 14496-1 clause 7.2.6.
//! Supported: The object type of a sound or of pictures, and the configuration record of their decoder.
//! Not supported: Any other field, which is skipped.
//! Role: This file reads the descriptor that MP4, QuickTime, and Core Audio files keep beside coded packets.
//
#global #[Swag.StrictSafety]
#global public

using Core, Core.Errors

// Object type of MPEG-4 audio, whose configuration record is an `AudioSpecificConfig`.
const Mpeg4AudioObjectType = 0x40_u32

// Object types of MPEG-2 and MPEG-1 audio, whose frames describe themselves.
const Mpeg2AudioObjectType = 0x69_u32
const Mpeg1AudioObjectType = 0x6B_u32

// Object types of AC-3, E-AC-3, and DTS sound, whose frames describe themselves too.
const Ac3AudioObjectType  = 0xA5_u32
const Eac3AudioObjectType = 0xA6_u32
const DtsAudioObjectType  = 0xA9_u32

// Object type of Vorbis sound, whose configuration record holds the three header packets.
const VorbisAudioObjectType = 0xDD_u32

// What an elementary stream descriptor states about a coded stream.
struct ElementaryStreamDescriptor
{
    public
    {
        objectType:    u32            // Registered object type, such as [[Audio.Mpeg4AudioObjectType]].
        decoderConfig: Array!{u8}     // Configuration record of the decoder, or empty when there is none.
    }
}

private const StreamTag   = 3_u8
private const DecoderTag  = 4_u8
private const SpecificTag = 5_u8

// Bytes that are left of the descriptor being read.
private struct DescriptorReader
{
    bytes: [..] const u8
}

private impl DescriptorReader
{
    mtd take(count: u64)->[..] const u8 fail
    {
        if count > .bytes.count
        {
            fail InvalidFormatError{"elementary stream descriptor is truncated"}
        }

        let result = .bytes[until count]
        .bytes = .bytes[count until]
        return result
    }

    // Enters the descriptor that comes next, whose size takes one to four bytes of seven bits.
    mtd open(tag: u8)->DescriptorReader fail
    {
        if (try .take(1))[0] != tag
        {
            fail InvalidFormatError{"elementary stream descriptor has an unexpected part"}
        }

        var size = 0_u64
        for _ in 4
        {
            let byte = (try .take(1))[0]
            size = (size << 7) | (byte & 0x7F)
            if not (byte & 0x80)
            {
                return {bytes: try .take(size)}
            }
        }

        fail InvalidFormatError{"elementary stream descriptor has an invalid size"}
    }
}

// Reads an elementary stream descriptor, the content of an `esds` box after its version and flags.
//
// Fails when a part is truncated, and when MPEG-4 audio comes without its configuration record.
func readElementaryStreamDescriptor(bytes: [..] const u8)->ElementaryStreamDescriptor fail
{
    var outer  = DescriptorReader{bytes: bytes}
    var stream = try outer.open(StreamTag)
    let flags  = (try stream.take(3))[2]
    if flags & 0x80
    {
        discard try stream.take(2)     // Stream it depends on.
    }

    if flags & 0x40
    {
        let length = (try stream.take(1))[0]
        discard try stream.take(length)     // URL.
    }

    if flags & 0x20
    {
        discard try stream.take(2)     // Clock stream.
    }

    var decoder = try stream.open(DecoderTag)
    var result: #returntype
    result.objectType = (try decoder.take(1))[0]

    // The type of the stream, the size of its buffer and its bit rates come before the record.
    const RateFieldsSize = 12_u64
    if decoder.bytes.count > RateFieldsSize
    {
        discard try decoder.take(RateFieldsSize)
        if decoder.bytes[0] == SpecificTag
        {
            result.decoderConfig.add((try decoder.open(SpecificTag)).bytes)
        }
    }

    let needsConfig = result.objectType == Mpeg4AudioObjectType or result.objectType == VorbisAudioObjectType
    if needsConfig and result.decoderConfig.isEmpty()
    {
        fail InvalidFormatError{"MPEG-4 sound has no decoder configuration"}
    }

    return result
}
