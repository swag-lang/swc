#global internal
#global namespace Viewers.Binary

using Core, Pixel, Serialization

// Most images of one container that get a preview.
private const PreviewLimit = 8_u64
private const IconDirectoryHeaderSize = 6_u64
private const IconDirectoryEntrySize  = 16_u64

// One image understood inside a binary container, with the short label shown under it.
struct Preview
{
    image: Image
    label: String
}

// Writes `value` as four little-endian bytes at `offset`.
private func writePreviewU32(bytes: *Array!{u8}, offset: u64, value: u32)
{
    bytes[offset]     = cast(u8, value)
    bytes[offset + 1] = cast(u8, value >> 8)
    bytes[offset + 2] = cast(u8, value >> 16)
    bytes[offset + 3] = cast(u8, value >> 24)
}

// Returns whether the file begins with the directory of a Windows icon or cursor.
func isIconContainer(image: *BinaryImage)->bool
{
    if not image.has(0, IconDirectoryHeaderSize) or image.u16At(0) != 0 or not image.u16At(4)
    {
        return false
    }

    let kind = image.u16At(2)
    return kind == 1 or kind == 2
}

// Reports the directory and the stored payloads of an icon or cursor file.
//
// A preview decodes a one-image file with a rebuilt directory. Its size is a derived value.
func reportIconContainer(image: *BinaryImage, report: *Report, previews: *Array!{Preview})
    where ends previews
    where ends report.rows
{
    image.bigEndian = false
    let count             = cast(u64, image.u16At(4))
    let kind              = image.u16At(2)
    let texts             = texts()
    let formatName        = kind == 1 ? texts.fmt_Icon : texts.fmt_Cursor
    let directorySize     = IconDirectoryHeaderSize + count * IconDirectoryEntrySize
    let completeDirectory = image.has(0, directorySize)
    report.formatName = formatName
    report.summary    = Format.toString("% · % %", formatName, count, count == 1 ? texts.word_Image : texts.word_Images)
    report.beginGroup("ICONDIR", "", "", offset: 0, length: completeDirectory ? directorySize : IconDirectoryHeaderSize, open: true)
    defer report.endGroup()
    report.numField(0, 2, "Reserved", 0)
    report.numField(2, 2, "Type", cast(u64, kind), kind == 1 ? "Icon" : "Cursor")
    report.numField(4, 2, "ImageCount", count)

    if not completeDirectory
    {
        image.truncated = true
        return
    }

    const PreviewPayloadAt = IconDirectoryHeaderSize + IconDirectoryEntrySize
    let shown = Math.min(count, PreviewLimit)
    for index in shown
    {
        let at         = IconDirectoryHeaderSize + index * IconDirectoryEntrySize
        let width      = image.u8At(at) ? cast(u32, image.u8At(at)) : 256
        let height     = image.u8At(at + 1) ? cast(u32, image.u8At(at + 1)) : 256
        let bits       = image.u16At(at + 6)
        let size       = cast(u64, image.u32At(at + 8))
        let offset     = cast(u64, image.u32At(at + 12))
        let label      = Format.toString("%×% · %b", width, height, bits)
        let hasPayload = size and offset >= directorySize and image.has(offset, size)

        report.beginGroup(Format.toString(texts.rep_ImageNumber, index + 1), label, "", offset: hasPayload ? offset : Swag.U64.Max, length: hasPayload ? size : 0)
        defer report.endGroup()
        report.sizeField(at + 8, 4, "StoredSize", size)
        report.hexField(at + 12, 4, "Offset", offset)

        if not hasPayload
        {
            continue
        }

        var one: Array!{u8}
        one.resize(PreviewPayloadAt + size)
        one[2] = cast(u8, kind)
        one[4] = 1
        Memory.copy(one.storage() + IconDirectoryHeaderSize, image.bytes.buffer + at, IconDirectoryEntrySize)
        writePreviewU32(ref one, IconDirectoryHeaderSize + 12, cast(u32, PreviewPayloadAt))
        Memory.copy(one.storage() + PreviewPayloadAt, image.bytes.buffer + offset, size)
        let decoded    = catch Image.decode(kind == 1 ? "entry.ico" : "entry.cur", one.toSlice(), {useDisplayColors: true}) { continue }
        let headerSize = displaySize(PreviewPayloadAt)
        report.derived(texts.ui_Preview, hexAndDecimalText(one.count, 8), Format.toString("ICONDIR + ICONDIRENTRY · %", headerSize))
        var preview: Preview
        preview.image = #move decoded
        preview.label = #move label
        previews.add(#move preview)
    }
}

// Returns the identifier `text` spells, or the null identifier when it spells none.
private func previewGuid(text: string)->Guid128
{
    var result: Guid128
    discard Guid128.tryParse(text, ref result)
    return result
}

private func captureContainerKind()->Guid128   => previewGuid("4a67acc2-5930-4e81-81dc-d12675bc6deb")
private func capturePreviewRole()->Guid128     => previewGuid("9b5e375d-e615-4a80-8680-6c7c37f94ceb")
private func captureBackgroundRole()->Guid128  => previewGuid("648e64f2-ca4b-43ef-8076-6e0dd0523ec5")
private func captureOriginalRole()->Guid128    => previewGuid("7206ea20-cd74-4832-afa9-0ce33c7699cd")
private func captureTagBinImageType()->Guid128 => previewGuid("f82a6014-8c76-404c-a361-9eb3b2b038d9")

// Adds a background or original image, including images from the TagBin migration pilot.
private func addCaptureImage(reader: *Scc.Reader, chunk: *const Scc.ChunkInfo, label: string, previews: *Array!{Preview})
{
    let tagBinImageType = captureTagBinImageType()
    catch
    {
        var preview: Preview
        if chunk.typeId == SccImage.descriptorType()
        {
            preview.image = try SccImage.read(reader, chunk.id)
        }
        else if chunk.typeId == tagBinImageType
        {
            let bytes = try reader.readChunk(chunk.id)
            try TagBin.decodeNamed(bytes.toSlice(), ref preview.image, Image, chunk.typeId)
        }
        else
        {
            return
        }

        preview.label = label
        previews.add(#move preview)
    }
}

// Adds a preview of every picture a Swag Capture container holds, up to `PreviewLimit`.
//
// Swag Capture declares the role of every picture. `Scc.Reader.readChunk` performs the registered
// deflate step first, so compressed background and original images reach the same decoder as stored
// ones.
func loadSccImagePreviews(fileName: string, previews: *Array!{Preview})
    where ends previews
{
    var reader: Scc.Reader
    var openErrorOutcome: Swag.Error
    catch reader.initialize(fileName) into openErrorOutcome
    let openError = openErrorOutcome.value()
    if openError != null
    {
        return
    }

    let containerKind = captureContainerKind()
    if reader.kind() != containerKind
    {
        return
    }

    let previewRole    = capturePreviewRole()
    let backgroundRole = captureBackgroundRole()
    let originalRole   = captureOriginalRole()
    for ref chunk in reader.chunks() where previews.count < PreviewLimit
    {
        if chunk.roleId != previewRole and
           chunk.roleId != backgroundRole and
           chunk.roleId != originalRole
        {
            continue
        }

        if chunk.roleId == previewRole
        {
            let bytes = catch reader.readChunk(chunk.id) { continue }
            let image = catch Image.decode("preview.png", bytes.toSlice()) { continue }
            var preview: Preview
            preview.image = #move image
            preview.label = texts().ui_Preview
            previews.add(#move preview)
        }
        else if chunk.roleId == backgroundRole
        {
            addCaptureImage(ref reader, chunk, "Background", previews)
        }
        else
        {
            addCaptureImage(ref reader, chunk, "Original", previews)
        }
    }
}
