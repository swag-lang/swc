#global internal
#global namespace Viewers.Archive

using Core

private struct GltfImage
{
    name:       String
    uri:        String
    mimeType:   String
    bufferView: s64 = -1
}

private struct GltfBufferView
{
    buffer:     u64
    byteOffset: u64
    byteLength: u64
}

// The part of a glTF document that says where its pictures are.
private struct GltfPictures
{
    images:      Array!{GltfImage}
    bufferViews: Array!{GltfBufferView}
}

// Lists the pictures of a model: ranges of the binary chunk, or addresses that carry their bytes.
// A picture kept in a file of its own is already next to the model.
func collectGltf(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    let source = #move try ContentsSource.open(path)
    let bytes  = source.bytes()
    var json   = bytes
    var binary = cast([..] const u8, "")
    if contentsMatch(bytes, 0, "glTF")
    {
        json = cast([..] const u8, "")
        var at = 12_u64
        while at + 8 <= bytes.count
        {
            let size    = readContentsNumber(bytes, at, 4)
            let start   = at + 8
            let payload = bytes[start until start + Math.min(size, bytes.count - start)]
            if contentsMatch(bytes, at + 4, "JSON")
            {
                json = payload
            }
            else if contentsMatch(bytes, at + 4, "BIN\0")
            {
                binary = payload
            }

            at = start + payload.count
        }
    }

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let document = try decoder.readAll!{GltfPictures}(json)
    defer Memory.delete(document)
    for ref image, index in document.images
    {
        let title = image.name.isEmpty() ? Format.toString("texture-%", index + 1) : image.name
        if not image.uri.isEmpty()
        {
            collectDataUri(image.uri, title, collector)
        }
        else if image.bufferView >= 0 and cast(u64, image.bufferView) < document.bufferViews.count
        {
            let view = ref document.bufferViews[cast(u64, image.bufferView)]
            if view.buffer == 0 and
               view.byteOffset <= binary.count and
               view.byteLength <= binary.count - view.byteOffset
            {
                let picture   = binary[view.byteOffset until view.byteOffset + view.byteLength]
                let extension = contentsExtension(picture, image.mimeType == "image/ktx2" ? ".ktx2" : ".bin")
                collector.offer(Path.extension(title) ? title : contentsName(title, extension), picture)
            }
        }

        if collector.done()
        {
            return
        }
    }
}

// One record of a binary FBX file: the ranges of its properties and of the records inside it.
private struct FbxNode
{
    name:       string = ""
    properties: u64
    children:   u64
    end:        u64
}

// Reads the record at `at`; an empty one ends a list.
private func readFbxNode(bytes: [..] const u8, at: u64, wide: bool)->FbxNode
{
    let field  = wide ? 8_u64 : 4_u64
    let nameAt = at + field * 3 + 1
    let end    = readContentsNumber(bytes, at, field)
    if nameAt > bytes.count or end <= at or end > bytes.count
    {
        return {}
    }

    let length     = cast(u64, bytes[nameAt - 1])
    let properties = nameAt + length
    let size       = readContentsNumber(bytes, at + field * 2, field)
    if properties > end or size > end - properties
    {
        return {}
    }

    return FbxNode{cast(string, bytes[nameAt until properties]), properties, properties + size, end}
}

// Returns the first property of a record when it is text or raw data.
private func fbxPayload(bytes: [..] const u8, node: FbxNode)->[..] const u8
{
    if node.children - node.properties < 5 or (bytes[node.properties] != 'S' and bytes[node.properties] != 'R')
    {
        return cast([..] const u8, "")
    }

    let start = node.properties + 5
    let size  = Math.min(readContentsNumber(bytes, node.properties + 1, 4), node.children - start)
    return bytes[start until start + size]
}

// Lists the pictures a binary FBX file embeds in its `Video` objects.
func collectFbx(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    const Signature  = "Kaydara FBX Binary  \0"
    const HeaderSize = 27_u64
    let source = #move try ContentsSource.open(path)
    let bytes  = source.bytes()
    if not contentsMatch(bytes, 0, Signature)
    {
        return
    }

    let wide = readContentsNumber(bytes, 23, 4) >= 7500
    var at   = HeaderSize
    while true
    {
        let root = readFbxNode(bytes, at, wide)
        if not root.end
        {
            break
        }

        at = root.end
        if root.name != "Objects"
        {
            continue
        }

        var objectAt = root.children
        while true
        {
            let object = readFbxNode(bytes, objectAt, wide)
            if not object.end
            {
                break
            }

            objectAt = object.end
            if object.name != "Video"
            {
                continue
            }

            var name: string = ""
            var data         = cast([..] const u8, "")
            var fieldAt      = object.children
            while true
            {
                let one = readFbxNode(bytes, fieldAt, wide)
                if not one.end
                {
                    break
                }

                fieldAt = one.end
                switch one.name
                {
                case "RelativeFilename", "Filename", "FileName": name = cast(string, fbxPayload(bytes, one))
                case "Content": data = fbxPayload(bytes, one)
                }
            }

            let title = name.count ? String.from(name) : contentsName(Format.toString("texture-%", collector.count + 1), contentsExtension(data))
            collector.offer(title, data)
            if collector.done()
            {
                return
            }
        }
    }
}
