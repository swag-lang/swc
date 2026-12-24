#global internal
#global namespace Viewers.Archive

using Core, Audio

// The front cover a recording embeds, under the name music folders give it.
func collectAudio(path: string, collector: *ContentsCollector)
    where ends collector.entries
{
    let tags = SoundTags.read(path, withPicture: true)
    collector.offer(Format.toString("cover%", tags.pictureExtension), tags.picture.toSlice())
}

// One box of an MP4 file, by the range of its payload.
private struct Mp4Box
{
    start: u64
    end:   u64
}

// Finds the first box `name` between two offsets, or returns an empty box.
private func findMp4Box(bytes: [..] const u8, box: Mp4Box, name: string)->Mp4Box
{
    var at = box.start
    while at + 8 <= box.end
    {
        var header = 8_u64
        var size   = readContentsNumber(bytes, at, 4, bigEndian: true)
        if size == 1
        {
            header = 16
            size   = readContentsNumber(bytes, at + 8, 8, bigEndian: true)
        }
        else if size == 0
        {
            size = box.end - at
        }

        if size < header or size > box.end - at
        {
            return {}
        }

        if contentsMatch(bytes, at + 4, name)
        {
            return Mp4Box{at + header, at + size}
        }

        at += size
    }

    return {}
}

// iTunes metadata keeps the covers of a recording or film in `moov/udta/meta/ilst/covr`.
func collectMp4(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    let source      = #move try ContentsSource.open(path)
    let bytes       = source.bytes()
    var box: Mp4Box = {0, bytes.count}
    for name in ["moov", "udta", "meta", "ilst", "covr"]
    {
        let next = findMp4Box(bytes, box, name)
        if not next.end
        {
            return
        }

        box = next
        if name == "meta"
        {
            // The version and flags of this box precede its children.
            box.start = Math.min(box.start + 4, box.end)
        }
    }

    // Each picture is a `data` box: its type and locale, then the image file.
    while true
    {
        let data = findMp4Box(bytes, box, "data")
        if not data.end
        {
            break
        }

        let picture = bytes[Math.min(data.start + 8, data.end) until data.end]
        box.start = data.end
        collector.offer(Format.toString("cover%", contentsExtension(picture, ".jpg")), picture)
        if collector.done()
        {
            return
        }
    }
}

// One element of a Matroska file, by the range of its payload.
private struct EbmlElement
{
    id:    u64
    start: u64
    end:   u64
}

private const EbmlSegment      = 0x18538067_u64
private const EbmlSeekHead     = 0x114D9B74_u64
private const EbmlSeek         = 0x4DBB_u64
private const EbmlSeekId       = 0x53AB_u64
private const EbmlSeekPosition = 0x53AC_u64
private const EbmlCluster      = 0x1F43B675_u64
private const EbmlAttachments  = 0x1941A469_u64
private const EbmlAttachedFile = 0x61A7_u64
private const EbmlFileName     = 0x466E_u64
private const EbmlFileData     = 0x465C_u64

// Reads the element at `at`, bounded by `limit`. An element of unknown size extends to `limit`, and an
// empty one means there is none left.
private func readEbmlElement(bytes: [..] const u8, at, limit: u64)->EbmlElement
{
    // Returns the length a variable-size number announces in its first byte.
    func numberLength(value: u8)->u64
    {
        var result: #returntype = 1_u64
        var mask = 0x80_u8
        while mask and not (value & mask)
        {
            mask   >>= 1
            result += 1
        }

        return result
    }

    if at >= limit
    {
        return {}
    }

    let idLength = numberLength(bytes[at])
    if idLength > 4 or at + idLength >= limit
    {
        return {}
    }

    let sizeAt     = at + idLength
    let sizeLength = numberLength(bytes[sizeAt])
    if sizeLength > 8 or sizeLength > limit - sizeAt
    {
        return {}
    }

    let mask  = (1_u64 << (7 * sizeLength)) - 1
    let size  = readContentsNumber(bytes, sizeAt, sizeLength, bigEndian: true) & mask
    let start = sizeAt + sizeLength
    let end   = size == mask or size > limit - start ? limit : start + size
    return EbmlElement{readContentsNumber(bytes, at, idLength, bigEndian: true), start, end}
}

private func collectMatroskaAttachments(bytes: [..] const u8, attachments: EbmlElement, collector: *ContentsCollector)
{
    var at = attachments.start
    while true
    {
        let file = readEbmlElement(bytes, at, attachments.end)
        if not file.end
        {
            break
        }

        at = file.end
        if file.id != EbmlAttachedFile
        {
            continue
        }

        var name: string        = ""
        var data: [..] const u8 = cast([..] const u8, "")
        var field               = file.start
        while true
        {
            let one = readEbmlElement(bytes, field, file.end)
            if not one.end
            {
                break
            }

            field = one.end
            switch one.id
            {
            case EbmlFileName: name = cast(string, bytes[one.start until one.end])
            case EbmlFileData: data = bytes[one.start until one.end]
            }
        }

        let title = name.count ? String.from(name) : contentsName(Format.toString("attachment-%", collector.count + 1), contentsExtension(data))
        collector.offer(title, data)
        if collector.done()
        {
            return
        }
    }
}

// The attachments of a film are found before its first cluster, or through its seek table, so the
// recording itself is never read.
func collectMatroska(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    let source = #move try ContentsSource.open(path)
    let bytes  = source.bytes()
    var at     = 0_u64
    while true
    {
        let top = readEbmlElement(bytes, at, bytes.count)
        if not top.end
        {
            break
        }

        at = top.end
        if top.id != EbmlSegment
        {
            continue
        }

        var seek  = Swag.U64.Max
        var child = top.start
        while true
        {
            let one = readEbmlElement(bytes, child, top.end)
            if not one.end
            {
                break
            }

            child = one.end
            if one.id == EbmlAttachments
            {
                collectMatroskaAttachments(bytes, one, collector)
                return
            }

            if one.id == EbmlCluster
            {
                break
            }

            if one.id == EbmlSeekHead
            {
                var entryAt = one.start
                while true
                {
                    let entry = readEbmlElement(bytes, entryAt, one.end)
                    if not entry.end
                    {
                        break
                    }

                    entryAt = entry.end
                    var target   = 0_u64
                    var position = 0_u64
                    var field    = entry.start
                    while true
                    {
                        let value = readEbmlElement(bytes, field, entry.end)
                        if not value.end
                        {
                            break
                        }

                        field = value.end
                        let number = readContentsNumber(bytes, value.start, Math.min(value.end - value.start, 8), bigEndian: true)
                        switch value.id
                        {
                        case EbmlSeekId:       target = number
                        case EbmlSeekPosition: position = number
                        }
                    }

                    if entry.id == EbmlSeek and
                       target == EbmlAttachments and
                       position < top.end - top.start
                    {
                        seek = top.start + position
                    }
                }
            }
        }

        if seek != Swag.U64.Max
        {
            let found = readEbmlElement(bytes, seek, top.end)
            if found.id == EbmlAttachments
            {
                collectMatroskaAttachments(bytes, found, collector)
            }
        }

        return
    }
}
