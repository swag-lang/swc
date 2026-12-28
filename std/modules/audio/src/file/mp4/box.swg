//! Format: Boxes of ISO Base Media files, MP4 and QuickTime.
//! Supported: Compact, 64-bit, and open-ended sizes, and full boxes.
//! Role: This file reads the headers that the MP4 readers of this module and of the video module share, so its names are public and left out of the documentation.
//
#global #[Swag.StrictSafety]
#global namespace Mp4
#global public

using Core, Core.Errors

// Builds the big-endian value an ISO-BMFF box stores for a four-character identifier.
#[Swag.NoDoc]
#[Swag.ConstExpr]
func fourCc(a, b, c, d: u32)->u32 => (a << 24) | (b << 16) | (c << 8) | d

#[Swag.NoDoc]
const FileTypeId = fourCc('f'_u32, 't'_u32, 'y'_u32, 'p'_u32)
#[Swag.NoDoc]
const MovieId = fourCc('m'_u32, 'o'_u32, 'o'_u32, 'v'_u32)
#[Swag.NoDoc]
const TrackId = fourCc('t'_u32, 'r'_u32, 'a'_u32, 'k'_u32)
#[Swag.NoDoc]
const TrackHeaderId = fourCc('t'_u32, 'k'_u32, 'h'_u32, 'd'_u32)
#[Swag.NoDoc]
const ParsedEditContainerId = fourCc('e'_u32, 'd'_u32, 't'_u32, 's'_u32)
#[Swag.NoDoc]
const ParsedEditListId = fourCc('e'_u32, 'l'_u32, 's'_u32, 't'_u32)
#[Swag.NoDoc]
const ParsedFreeBoxId = fourCc('f'_u32, 'r'_u32, 'e'_u32, 'e'_u32)
#[Swag.NoDoc]
const QuickTimeBrandId = fourCc('q'_u32, 't'_u32, ' '_u32, ' '_u32)
#[Swag.NoDoc]
const WideBoxId = fourCc('w'_u32, 'i'_u32, 'd'_u32, 'e'_u32)
#[Swag.NoDoc]
const MediaDataId = fourCc('m'_u32, 'd'_u32, 'a'_u32, 't'_u32)
#[Swag.NoDoc]
const MediaId = fourCc('m'_u32, 'd'_u32, 'i'_u32, 'a'_u32)
#[Swag.NoDoc]
const MediaHeaderId = fourCc('m'_u32, 'd'_u32, 'h'_u32, 'd'_u32)
#[Swag.NoDoc]
const HandlerId = fourCc('h'_u32, 'd'_u32, 'l'_u32, 'r'_u32)
#[Swag.NoDoc]
const MediaInfoId = fourCc('m'_u32, 'i'_u32, 'n'_u32, 'f'_u32)
#[Swag.NoDoc]
const SampleTableId = fourCc('s'_u32, 't'_u32, 'b'_u32, 'l'_u32)
#[Swag.NoDoc]
const SampleDescriptionId = fourCc('s'_u32, 't'_u32, 's'_u32, 'd'_u32)
#[Swag.NoDoc]
const TimeToSampleId = fourCc('s'_u32, 't'_u32, 't'_u32, 's'_u32)
#[Swag.NoDoc]
const SampleToChunkId = fourCc('s'_u32, 't'_u32, 's'_u32, 'c'_u32)
#[Swag.NoDoc]
const SampleSizeId = fourCc('s'_u32, 't'_u32, 's'_u32, 'z'_u32)
#[Swag.NoDoc]
const ChunkOffsetId = fourCc('s'_u32, 't'_u32, 'c'_u32, 'o'_u32)
#[Swag.NoDoc]
const ChunkOffset64Id = fourCc('c'_u32, 'o'_u32, '6'_u32, '4'_u32)
#[Swag.NoDoc]
const AudioHandlerId = fourCc('s'_u32, 'o'_u32, 'u'_u32, 'n'_u32)
#[Swag.NoDoc]
const Mpeg4AudioId = fourCc('m'_u32, 'p'_u32, '4'_u32, 'a'_u32)
#[Swag.NoDoc]
const ElementaryStreamId = fourCc('e'_u32, 's'_u32, 'd'_u32, 's'_u32)
#[Swag.NoDoc]
const SyncSampleId = fourCc('s'_u32, 't'_u32, 's'_u32, 's'_u32)
#[Swag.NoDoc]
const CompositionId = fourCc('c'_u32, 't'_u32, 't'_u32, 's'_u32)
#[Swag.NoDoc]
const FragmentId = fourCc('m'_u32, 'o'_u32, 'o'_u32, 'f'_u32)
#[Swag.NoDoc]
const FragmentRandomAccessId = fourCc('m'_u32, 'f'_u32, 'r'_u32, 'a'_u32)
#[Swag.NoDoc]
const FragmentTrackId = fourCc('t'_u32, 'r'_u32, 'a'_u32, 'f'_u32)
#[Swag.NoDoc]
const FragmentTrackHeaderId = fourCc('t'_u32, 'f'_u32, 'h'_u32, 'd'_u32)
#[Swag.NoDoc]
const FragmentDecodeTimeId = fourCc('t'_u32, 'f'_u32, 'd'_u32, 't'_u32)
#[Swag.NoDoc]
const FragmentRunId = fourCc('t'_u32, 'r'_u32, 'u'_u32, 'n'_u32)
#[Swag.NoDoc]
const FragmentDefaultsId = fourCc('m'_u32, 'v'_u32, 'e'_u32, 'x'_u32)
#[Swag.NoDoc]
const TrackDefaultsId = fourCc('t'_u32, 'r'_u32, 'e'_u32, 'x'_u32)
#[Swag.NoDoc]
const BoxHeaderSize = 8_u64
#[Swag.NoDoc]
const FullBoxSize = 4_u64
#[Swag.NoDoc]
const AacFrameSamples = 1024_u32

// One bounded box in the stream.
#[Swag.NoDoc]
struct Box
{
    public
    {
        kind: u32
        data: u64
        end:  u64
    }
}

#[Swag.NoDoc]
impl Box
{
    mtd const holds(position: u64)->bool => position >= .data and position < .end
}

// Skips the version and flags shared by every full box and returns the version.
#[Swag.NoDoc]
func readFullBox(source: *ByteSource)->u8 fail
    where ends source.window
{
    let version = try source.readByte()
    try source.skip(3)
    return version
}

// Reads a box header within `parentEnd`.
#[Swag.NoDoc]
func readBox(source: *ByteSource, parentEnd: u64)->Box fail
    where ends source.window
{
    let start = source.position()
    if start > parentEnd or BoxHeaderSize > parentEnd - start
    {
        fail InvalidFormatError{"MP4 box header runs past its parent box"}
    }

    let compactSize = try source.readBigEndian!{u32}()
    let kind        = try source.readBigEndian!{u32}()
    var size        = cast(u64, compactSize)
    if compactSize == 1
    {
        if 8 > parentEnd - source.position()
        {
            fail InvalidFormatError{"MP4 extended box size runs past its parent box"}
        }

        size = try source.readBigEndian!{u64}()
        if size < 16
        {
            fail InvalidFormatError{"MP4 extended box size is smaller than its header"}
        }
    }
    else if not compactSize
    {
        size = parentEnd - start
    }
    else if compactSize < BoxHeaderSize
    {
        fail InvalidFormatError{"MP4 box size is smaller than its header"}
    }

    if size > parentEnd - start
    {
        fail InvalidFormatError{"MP4 box runs past its parent box"}
    }

    return Box{kind, source.position(), start + size}
}

// Returns a four-character identifier as printable text.
#[Swag.NoDoc]
func describeId(id: u32)->String
{
    var result: #returntype
    for shift in 4
    {
        let value = cast(u8, ((id >> cast(u32, ((3 - shift) * 8))) & 0xFF))
        result.append(value >= 0x20 and value < 0x7F ? cast(rune, value) : '?'_rune)
    }

    return result
}
