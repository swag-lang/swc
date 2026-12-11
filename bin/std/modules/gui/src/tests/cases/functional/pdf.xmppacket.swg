#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

// The document and the lazy reader both return an owned copy of the complete packet.
#test
{
    const Markup = "<?xpacket begin=\"\"?><x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><title>Échantillon Ω</title></x:xmpmeta>   <?xpacket end=\"w\"?>"
    let packet   = expect Text.encode(Markup, .Utf16Be, includeBom: true)
    var document = Document.create()
    document.metadata.title = "External Info title"
    document.xmpPacket.add(packet.toSlice())
    document.addPage(Page.create(120, 80))
    let bytes    = expect document.encode()
    let reopened = expect Document.decode(bytes.toSlice())
    Swag.require(reopened.pages.count == 1)
    Swag.require(reopened.metadata.title == "External Info title")
    Swag.require(Slice.equals(reopened.xmpPacket.toSlice(), packet.toSlice()))

    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pdf-xmp-%{X016}.pdf", Guid64.random()).toString())
    defer discard catch File.delete(fileName)
    expect document.save(fileName)
    var loaded: Array!{u8}
    scope
    {
        var reader = expect Reader.open(fileName)
        loaded = #move expect reader.loadXmpPacket()
        let bounded = expect reader.loadXmpPacket(maxBytes: packet.count)
        Swag.require(Slice.equals(bounded.toSlice(), packet.toSlice()))

        var failure: Swag.Error
        discard catch reader.loadXmpPacket(maxBytes: packet.count - 1) into failure
        Swag.require(failure.value() is Errors.OverflowError)
    }

    Swag.require(Slice.equals(loaded.toSlice(), packet.toSlice()))
    let fileDocument = expect Document.load(fileName)
    Swag.require(Slice.equals(fileDocument.xmpPacket.toSlice(), packet.toSlice()))
}

// The packet's output limit applies during Flate decoding, even when the stored stream fits.
#test
{
    const Markup = "<record>Example descriptive text. Example descriptive text. Example descriptive text. Example descriptive text. Example descriptive text.</record>"
    let text   = cast([..] const u8, Markup)
    var codec: Compress.ZLib
    let packed = expect codec.compress(text)
    Swag.require(packed.count < text.count - 1)

    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "%PDF-1.4\n"))
    bytes.add(cast([..] const u8, "1 0 obj\n<< /Type /Catalog /Pages 2 0 R /Metadata 4 0 R >>\nendobj\n"))
    bytes.add(cast([..] const u8, "2 0 obj\n<< /Type /Pages /Count 1 /Kids [3 0 R] >>\nendobj\n"))
    bytes.add(cast([..] const u8, "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 120 80] >>\nendobj\n"))
    let header = Format.toString("4 0 obj\n<< /Type /Metadata /Subtype /XML /Filter /FlateDecode /Length % >>\nstream\n", packed.count)
    bytes.add(header.toSlice())
    bytes.add(packed.toSlice())
    bytes.add(cast([..] const u8, "\nendstream\nendobj\ntrailer\n<< /Root 1 0 R >>\n%%EOF\n"))

    let fileName = Testing.tempFilePath("gui-pdf-xmp-flate-", ".pdf")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())
    var reader = #move expect Reader.open(fileName)

    var failure: Swag.Error
    discard catch reader.loadXmpPacket(maxBytes: text.count - 1) into failure
    Swag.require(failure.value() is Errors.UnsupportedFormatError)
    let bounded = expect reader.loadXmpPacket(maxBytes: text.count)
    Swag.require(Slice.equals(bounded.toSlice(), text) and reader.pageCount() == 1)
}
