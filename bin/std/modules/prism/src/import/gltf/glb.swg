#global namespace Gltf

using Core, Core.Math

// GLB container identifiers, as little-endian words.
const GlbMagic           = 0x46546C67_u32     // "glTF"
const GlbJsonChunk       = 0x4E4F534A_u32     // "JSON"
const GlbBinChunk        = 0x004E4942_u32     // "BIN\0"
const GlbHeaderSize      = 12_u64
const GlbChunkHeaderSize = 8_u64

func isGlb(bytes: [..] const u8)->bool => bytes.count >= 4 and readU32(bytes, 0) == GlbMagic

// The chunks of a GLB container, borrowed from its bytes.
struct GlbChunks
{
    json:   [..] const u8           // The glTF JSON document.
    binary: maybe [..] const u8     // The binary chunk that backs buffer 0, if any.
}

// Splits a GLB container into its JSON chunk and its optional binary chunk.
func readGlb(bytes: [..] const u8)->GlbChunks fail
{
    if bytes.count < GlbHeaderSize + GlbChunkHeaderSize
    {
        fail invalidError("GLB file is shorter than its header")
    }

    let version = readU32(bytes, 4)
    if version != 2
    {
        fail unsupportedError("GLB version % is not supported", version)
    }

    let length = cast(u64, readU32(bytes, 8))
    if length > bytes.count or length < GlbHeaderSize + GlbChunkHeaderSize
    {
        fail invalidError("GLB header declares % bytes but the file holds %", length, bytes.count)
    }

    // A chunk is a length, a type and its data. The first one is the JSON document; the first
    // binary chunk after it backs buffer 0. Chunks of other types are skipped.
    func readChunk(container: [..] const u8, offset: u64)->{kind: u32, data: [..] const u8} fail
    {
        let dataOffset = offset + GlbChunkHeaderSize
        let dataLength = cast(u64, readU32(container, offset))
        if dataLength > container.count - dataOffset
        {
            fail invalidError("GLB chunk at byte % extends past the end of the file", offset)
        }

        return {readU32(container, offset + 4), container[dataOffset until dataOffset + dataLength]}
    }

    let container = bytes[until length]
    let first     = try readChunk(container, GlbHeaderSize)
    if first.kind != GlbJsonChunk
    {
        fail invalidError("GLB file does not start with a JSON chunk")
    }

    var result = GlbChunks{json: first.data, binary: null}
    var offset = GlbHeaderSize + GlbChunkHeaderSize + first.data.count
    while offset + GlbChunkHeaderSize <= length and not result.binary
    {
        let chunk = try readChunk(container, offset)
        if chunk.kind == GlbBinChunk
        {
            result.binary = chunk.data
        }

        offset += GlbChunkHeaderSize + chunk.data.count
    }

    return result
}
