#global private

using Core, Gui, Pixel, Viewers

private const MaskedBookIdentifier = "urn:uuid:12345678-9abc-def0-1234-56789abcdef0"

private func encryptionSource(algorithm, uri: string)->String
{
    return Format.toString("""

        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
        <enc:EncryptedData><enc:EncryptionMethod Algorithm="%"/><enc:CipherData><enc:CipherReference URI="%"/></enc:CipherData></enc:EncryptedData>
        </encryption>
        """, algorithm, uri)
}

// Packages one chapter whose linked sheet names a font and a picture from its own folder.
private func styledEpub(encryption: string, font: [..] const u8)->String
{
    const Container = """<?xml version="1.0"?><container><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>"""
    const Package   = """
        <package unique-identifier="uid"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier>isbn:1</dc:identifier><dc:identifier id="uid"> urn:uuid:12345678-9abc-def0-1234-56789abcdef0
        </dc:identifier></metadata><manifest><item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/></manifest>
        <spine><itemref idref="one"/></spine></package>
        """
    const Chapter   = """<html><head><link rel="stylesheet" href="../Styles/book.css"/></head><body><p id="text">ABCD</p><div/></body></html>"""
    const Sheet     = """
        @font-face { font-family: Shipped; src: url("../Fonts/my%20font.ttf") }
        body { margin: 0; background: white } p { margin: 0; color: #ff0000; font: 40px/1 Shipped }
        div { height: 40px; background: url("../Images/tile.svg") }
        """
    const Tile      = "<svg xmlns='http://www.w3.org/2000/svg' width='8' height='8'><rect width='8' height='8' fill='#0000ff'/></svg>"
    let bytes = storedZipBytes([{name: "mimetype", bytes: cast([..] const u8, "application/epub+zip")},
                                {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
                                {name: "META-INF/encryption.xml", bytes: cast([..] const u8, encryption)},
                                {name: "OPS/book.opf", bytes: cast([..] const u8, Package)},
                                {name: "OPS/Text/one.xhtml", bytes: cast([..] const u8, Chapter)},
                                {name: "OPS/Styles/book.css", bytes: cast([..] const u8, Sheet)},
                                {name: "OPS/Images/tile.svg", bytes: cast([..] const u8, Tile)},
                                {name: "OPS/Fonts/my font.ttf", bytes: font}])
    let fileName = Testing.tempFilePath("scope-epub-protection-", ".epub")
    expect File.writeAllBytes(fileName, bytes.toSlice())
    return fileName
}

// The fonts and pictures a book's sheets name are drawn, including fonts mangled by either
// publishing scheme. Every letter of the fixture is a solid block, so ink tells it apart.
#test
{
    let plain             = expect File.readAllBytes(scopeTestFixturePath("fonts/html-blocks.ttf"))
    let digest            = Hash.Sha1.compute(cast([..] const u8, MaskedBookIdentifier))
    var idpf:  Array!{u8} = plain
    var adobe: Array!{u8} = plain
    for index in 1040
    {
        idpf[index] ^= cast(u8, (digest[index / 4 % 5] >> cast(u32, 24 - index % 4 * 8)) & 0xFF)
    }

    let uuid: [16] u8 = [0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0xDE, 0xF0, 0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0xDE, 0xF0]
    for index in 1024
    {
        adobe[index] ^= uuid[index % 16]
    }

    let idpfSource  = encryptionSource("http://www.idpf.org/2008/embedding", "OPS/Fonts/my%20font.ttf")
    let adobeSource = encryptionSource("http://ns.adobe.com/pdf/enc#RC", "OPS/Fonts/my%20font.ttf")
    let cases: [4] struct { encryption: string, font: [..] const u8, drawn: bool } = [
        {"<encryption/>",        plain.toSlice(), true},
        {idpfSource.toString(),  idpf.toSlice(),  true},
        {adobeSource.toString(), adobe.toSlice(), true},
        {"<encryption",          idpf.toSlice(),  false}]
    for sample in cases
    {
        let fileName = styledEpub(sample.encryption, sample.font)
        defer discard catch File.delete(fileName)

        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, fileName, true, 620, 340)
        let image  = host.render(window)
        var red:  u32
        var blue: u32
        for y in image.height
        {
            for x in image.width
            {
                let pixel = image.pixelColor(x, y)
                red  += pixel.r > 240 and pixel.g < 20 and pixel.b < 20 ? 1 : 0
                blue += pixel.b > 240 and pixel.g < 20 and pixel.r < 20 ? 1 : 0
            }
        }

        Swag.require((red > 3000) == sample.drawn)
        Swag.require(blue > 8000)
    }
}

// A book locked by a lending service says so instead of showing its ciphertext.
#test
{
    let locked   = encryptionSource("http://www.w3.org/2001/04/xmlenc#aes256-cbc", "OPS/Text/one.xhtml")
    let fileName = styledEpub(locked.toString(), [])
    defer discard catch File.delete(fileName)

    var error: Swag.Error
    discard catch Epub.Book.load(fileName) into error orelse {}
    Swag.require(Utf8.contains(Viewer.failureText(error.value()), Epub.texts().err_Protected))
}
