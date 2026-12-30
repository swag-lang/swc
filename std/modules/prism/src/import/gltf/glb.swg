#global #[Swag.StrictSafety]
#global namespace Gltf

using Core, Core.Math

// GLB container identifiers, as little-endian words.
const GlbMagic           = 0x46546C67_u32     // "glTF"
const GlbJsonChunk       = 0x4E4F534A_u32     // "JSON"
const GlbBinChunk        = 0x004E4942_u32     // "BIN\0"
const GlbHeaderSize      = 12_u64
const GlbChunkHeaderSize = 8_u64

func isGlb(bytes: [..] const u8)->bool => bytes.count >= 4 and readLittleEndian!{u32}(bytes, 0) == GlbMagic

// The payload of a chunk, relative to the beginning of its container.
struct GlbRange
{
    offset: u64
    size:   u64
}

struct GlbLayout
{
    json:   GlbRange
    binary: GlbRange
}

// Reads only header words, including when a chunk is skipped.
func readGlbLayout(size: u64, read: func||(u64, [..] u8)->bool fail)->GlbLayout fail
{
    if size < GlbHeaderSize + GlbChunkHeaderSize
    {
        fail invalidError("GLB file is shorter than its header")
    }

    var head: [GlbHeaderSize] u8
    if not try read(0, head)
    {
        fail invalidError("GLB header is truncated")
    }

    if not isGlb(head)
    {
        fail invalidError("GLB file has an invalid signature")
    }

    let version = readLittleEndian!{u32}(head, 4)
    if version != 2
    {
        fail unsupportedError("GLB version % is not supported", version)
    }

    let length = cast(u64, readLittleEndian!{u32}(head, 8))
    if length > size or length < GlbHeaderSize + GlbChunkHeaderSize
    {
        fail invalidError("GLB header declares % but the file holds %", Format.byteSize(length), Format.byteSize(size))
    }

    var result: #returntype
    var offset = GlbHeaderSize
    while offset + GlbChunkHeaderSize <= length
    {
        var chunk: [GlbChunkHeaderSize] u8
        if not try read(offset, chunk)
        {
            fail invalidError("GLB chunk header at byte % is truncated", offset)
        }

        let dataOffset = offset + GlbChunkHeaderSize
        let dataLength = cast(u64, readLittleEndian!{u32}(chunk, 0))
        let kind       = readLittleEndian!{u32}(chunk, 4)
        if dataLength > length - dataOffset
        {
            fail invalidError("GLB chunk at byte % extends past the end of the file", offset)
        }

        if offset == GlbHeaderSize
        {
            if kind != GlbJsonChunk
            {
                fail invalidError("GLB file does not start with a JSON chunk")
            }

            result.json = {dataOffset, dataLength}
        }
        else if kind == GlbBinChunk
        {
            result.binary = {dataOffset, dataLength}
            break
        }

        offset = dataOffset + dataLength
    }

    return result
}
