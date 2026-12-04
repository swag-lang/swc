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
    }

    Swag.require(Slice.equals(loaded.toSlice(), packet.toSlice()))
    let fileDocument = expect Document.load(fileName)
    Swag.require(Slice.equals(fileDocument.xmpPacket.toSlice(), packet.toSlice()))
}
