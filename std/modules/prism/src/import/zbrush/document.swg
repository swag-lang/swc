#global namespace ZBrush

using Core, Core.Math

const VertexBytes = 12_u64
const FaceBytes   = 16_u64
const UvBytes     = 32_u64
const PaintBytes  = 4_u64

private const ChunkHeaderBytes = 16_u64

private enum Tag: u32
{
    End      = 0
    Name     = 1
    Vertices = 10001
    Faces    = 20001
    Uvs      = 25001
    Paint    = 35001
    Diffuse  = 45001
    Normal   = 50001
}

// A length-delimited GoZ chunk covers its tag, length, count, and payload.
private struct Chunk
{
    count: u64
    bytes: [..] const u8
}

private impl Chunk
{
    mtd const requireLength(stride: u64) fail
    {
        if .bytes.count % stride or .count != .bytes.count / stride
        {
            fail invalidError("GoZ chunk has an invalid element count or length")
        }
    }

    mtd const requireText() fail
    {
        if .count != 1 or .bytes.count == 0
        {
            fail invalidError("GoZ text chunk has an invalid element count or length")
        }
    }
}

// Borrows the payloads of a GoZ sculpt mesh. Each recognized payload appears at most once.
struct Document
{
    name:      String
    positions: [..] const u8 = []
    faces:     [..] const u8 = []
    uvs:       [..] const u8 = []
    paint:     [..] const u8 = []
    diffuse:   [..] const u8 = []
    normal:    [..] const u8 = []
}

impl Document
{
    func read(bytes: [..] const u8)->Document fail
        where result from bytes
    {
        var result: #returntype
        var offset = 0_u64
        while bytes.count - offset >= ChunkHeaderBytes
        {
            try checkImportCancellation("GoZ")
            let tag    = word(bytes, offset)
            let length = cast(u64, word(bytes, offset + 4))
            let count  = Math.make64(word(bytes, offset + 12), word(bytes, offset + 8))

            if tag == cast(u32, Tag.End)
            {
                if length or count or bytes.count - offset != ChunkHeaderBytes
                {
                    fail invalidError("GoZ file has an invalid end marker")
                }

                try result.checkGeometry()
                return result
            }

            if length < ChunkHeaderBytes or length > bytes.count - offset
            {
                fail invalidError("GoZ chunk % has an invalid length", tag)
            }

            let chunk = Chunk{count, bytes[offset + ChunkHeaderBytes until offset + length]}
            switch tag
            {
            case cast(u32, Tag.Name):
                if not result.name.isEmpty()
                {
                    fail invalidError("GoZ file has more than one object name")
                }

                try chunk.requireText()
                let prefix = "GoZMesh_"
                let text   = textBytes(chunk.bytes)
                if text.count <= prefix.count or text[until prefix.count] != cast([..] const u8, prefix)
                {
                    fail invalidError("GoZ object name has an invalid prefix or no name")
                }

                let name = text[prefix.count until]
                result.name = Utf8.isValid(name) ? String.from(cast(string, name)) : Text.decode(name, .Windows1252)

            case cast(u32, Tag.Vertices):
                try chunk.requireLength(VertexBytes)
                result.positions = try takePayload(result.positions, chunk)

            case cast(u32, Tag.Faces):
                try chunk.requireLength(FaceBytes)
                result.faces = try takePayload(result.faces, chunk)

            case cast(u32, Tag.Uvs):
                try chunk.requireLength(UvBytes)
                result.uvs = try takePayload(result.uvs, chunk)

            case cast(u32, Tag.Paint):
                try chunk.requireLength(PaintBytes)
                result.paint = try takePayload(result.paint, chunk)

            case cast(u32, Tag.Diffuse):
                try chunk.requireText()
                result.diffuse = try takePayload(result.diffuse, chunk)

            case cast(u32, Tag.Normal):
                try chunk.requireText()
                result.normal = try takePayload(result.normal, chunk)
            }

            offset += length
        }

        fail invalidError("GoZ file ends before its end marker")
    }

    private mtd const checkGeometry() fail
    {
        if .name.isEmpty() or .positions.count == 0 or .faces.count == 0
        {
            fail invalidError("GoZ file needs an object name, vertices and faces")
        }

        if .uvs.count and .uvs.count / UvBytes != .faces.count / FaceBytes
        {
            fail invalidError("GoZ texture coordinate count differs from the face count")
        }

        if .paint.count and .paint.count / PaintBytes != .positions.count / VertexBytes
        {
            fail invalidError("GoZ polypaint color count differs from the vertex count")
        }
    }
}

private func takePayload(previous: [..] const u8, chunk: Chunk)->[..] const u8 fail
    where result from chunk
{
    if previous.count or chunk.bytes.count == 0
    {
        fail invalidError("GoZ file has a duplicate or empty payload")
    }

    return chunk.bytes
}

func textBytes(bytes: [..] const u8)->[..] const u8
{
    for value, index in bytes where not value
    {
        return bytes[until index]
    }

    return bytes
}

// The enclosing chunk was checked before its scalar fields are read.
#[Swag.Inline]
func word(bytes: [..] const u8, offset: u64)->u32
    => Math.make32(bytes[offset + 3], bytes[offset + 2], bytes[offset + 1], bytes[offset])

#[Swag.Inline]
func real(bytes: [..] const u8, offset: u64)->f32 => cast #bit(f32, word(bytes, offset))
