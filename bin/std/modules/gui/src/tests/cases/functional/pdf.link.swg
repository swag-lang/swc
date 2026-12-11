#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

private func linkFixture()->Array!{u8}
{
    var bytes: #returntype
    bytes.add(cast([..] const u8, "%PDF-1.7\n"))
    addObject(ref bytes, 1, "<< /Type /Catalog /Pages 2 0 R /URI << /Base (https://example.test/) >> /Names << /Dests 5 0 R >> /Dests << /loop << /D /loop >> >> >>")
    addObject(ref bytes, 2, "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>")
    addObject(ref bytes, 3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /CropBox [10 20 210 120] /Rotate 90 /Annots [6 0 R 7 0 R 8 0 R 9 0 R 10 0 R 11 0 R] >>")
    addObject(ref bytes, 4, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 500 350] /CropBox [100 60 400 260] /Rotate 270 >>")
    addObject(ref bytes, 5, "<< /Names [(chapter) [4 0 R /XYZ 120 220 null]] >>")
    addObject(ref bytes, 6, "<< /Type /Annot /Subtype /Link /Rect [55 42 20 30] /A << /S /URI /URI (articles/a(1)) >> >>")
    addObject(ref bytes, 7, "<< /Type /Annot /Subtype /Link /Rect [20 50 55 60] /A << /S /GoTo /D (chapter) >> >>")
    addObject(ref bytes, 8, "<< /Type /Annot /Subtype /Link /Rect [20 65 55 75] /Dest [4 0 R /XYZ 140 210 null] >>")
    addObject(ref bytes, 9, "<< /Type /Annot /Subtype /Link /Rect [20 80 55 90] /A << /S /Launch >> >>")
    addObject(ref bytes, 10, "<< /Type /Annot /Subtype /Link /Rect [(bad) 80 55 90] /Dest [4 0 R /Fit] >>")
    addObject(ref bytes, 11, "<< /Type /Annot /Subtype /Link /Rect [20 95 55 105] /Dest /loop >>")
    bytes.add(cast([..] const u8, "trailer\n<< /Root 1 0 R >>\n%%EOF\n"))
    return bytes
}

private func encryptedLinkFixture(security: string, addresses: [4] string)->Array!{u8}
{
    const Identifier  = "7064662d6c696e6b2d6f776e65722d31"
    const Generations = [0_u16, 0, 0, 0, 2, 3, 4, 0, 5, 6, 0, 0, 0, 7]
    let annotationArray      = Format.toString("[5 3 R << /Subtype /Link /Rect [10 30 90 40] /A << /S /URI /URI <%> >> >> 6 4 R 12 0 R 10 0 R 11 0 R]", addresses[1])
    let annotation           = Format.toString("<< /Subtype /Link /Rect [10 50 90 60] /A << /S /URI /URI <%> >> >>", addresses[0])
    let encryption           = Format.toString("<< % >>", security)
    let stringObject         = Format.toString("<%>", addresses[2])
    let action               = Format.toString("<< /S /URI /URI <%> >>", addresses[3])
    let objects: [14] string = ["",
                                "<< /Type /Catalog /Pages 2 0 R >>",
                                "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
                                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 160] /Annots 4 2 R >>",
                                annotationArray.toString(),
                                annotation.toString(),
                                "<< /Subtype /Link /Rect [10 70 90 80] /A 8 5 R >>",
                                encryption.toString(),
                                "<< /S /URI /URI 9 6 R >>",
                                stringObject.toString(),
                                "<< /Subtype /Link /Rect [10 90 90 100] /Dest [3 0 R /Fit] >>",
                                "<< /Subtype /Link /Rect [10 110 90 120] /A << /S /URI /IsMap true /URI () >> >>",
                                "<< /Subtype /Link /Rect [10 130 90 140] /A 13 7 R >>",
                                action.toString()]

    var bytes:   #returntype
    var offsets: [14] u64
    bytes.add(cast([..] const u8, "%PDF-1.5\n"))
    for number in 1 until objects.count
    {
        offsets[number] = bytes.count
        bytes.add(cast([..] const u8, Format.toString("% % obj\n%\nendobj\n", number, Generations[number], objects[number]).toString()))
    }

    let xref = bytes.count
    bytes.add(cast([..] const u8, "xref\n0 14\n0000000000 65535 f \n"))
    for number in 1 until offsets.count
    {
        bytes.add(cast([..] const u8, Format.toString("%{010} %{05} n \n", offsets[number], Generations[number]).toString()))
    }

    bytes.add(cast([..] const u8, Format.toString("trailer\n<< /Size 14 /Root 1 0 R /Encrypt 7 0 R /ID [<%> <%>] >>\nstartxref\n%\n%%EOF\n", Identifier, Identifier, xref).toString()))
    return bytes
}

private func checkEncryptedLinkOwners(security: string, addresses: [4] string, available = true)
{
    let source   = encryptedLinkFixture(security, addresses)
    let fileName = Testing.tempFilePath("encrypted-pdf-link-", ".pdf")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, source.toSlice())

    var reader = expect Reader.open(fileName)
    let links  = expect reader.loadPageLinks(0)
    const Uris = ["https://example.test/a%2Fb?q=100%25", "/inside/array", "docs/indirect", "https://example.test/owned-by-action"]
    Swag.require(reader.parser.isEncrypted and links.count == 6)
    for uri, index in Uris
    {
        if available
        {
            Swag.require(links[index].kind == .Uri and links[index].uri == uri)
        }
        else
        {
            Swag.require(links[index].kind == .Unsupported and links[index].uri.isEmpty())
        }
    }

    Swag.require(links[4].kind == .Page and links[4].pageIndex == 0)
    Swag.require(links[5].kind == .Unsupported and links[5].uri.isEmpty())
    let page = expect reader.loadPage(0, includeLinks: true)
    Swag.require(page.links.count == links.count and page.links[0].uri == links[0].uri)
}

// pypdf independently encrypted these URI bytes with four different indirect owners.
// The document uses revision 3 with a 40-bit key, as does Adobe's ActionScript XMP guide.
#test
{
    const Security = "/Filter /Standard /V 1 /R 3 /Length 40 /P -4 /O <7bc65bf2fab8e99b1ca6962956b05545e527e56fa1689f6a977d160d7c750918> /U <02326dc57ea9491c471f80f5e612425a28bf4e5e4e758a4164004e56fffa0108>"
    checkEncryptedLinkOwners(Security, ["9b097c892dd23c6c891397871d3e0de6e6abe7c70e0cb6d9a84485ae121408498a332f",
                                        "8c0b9d9fd49e3c217bc7ffc7e1",
                                        "00736d8bd2bd2d4adfb7cfe0a8",
                                        "7ba42c1e4e6496cf0eadff3a5d568cadb7784aa08327cdac2cf5355b5522c345ddeb18b6"])
}

// For revision 4, the string filter can differ from the stream filter.
#test
{
    const Security  = "/Filter /Standard /V 4 /R 4 /Length 128 /P -4 /O <93a012c0c06341140cb2096efc38e32d39bd3de9db37eb9e129ac944c3592135> /U <83211d05e4451559c0411a63f794cde428bf4e5e4e758a4164004e56fffa0108> /StmF /StdCF /CF << /StdCF << /CFM /V2 /Length 16 >> /Strings << /CFM /AESV2 /Length 16 >> >>"
    const Addresses = ["aa572945dce927586e5736d438a5e785eb35097375f6dc948cf8103f6115f6afc07e900b4947c867f9acdffe47c05702a7afffd48e337c4c6f420b488eb943ed",
                       "19e4785f1286c1fabe0b05b1ddae6a580321ff84b59cd5bdbd910afebc3fa0d3",
                       "c5d9c4cce59ac030c033b612cf13dbb5392c5ef97e63915ea4675aab9a2dbbd6",
                       "600744e53b9c8dacefa6f952c3818933fec4b21ce88c1dfb445ea3eb84e6e84caff699e2733dc3ae55daa5ed100a656d6ec95b11f1711bb04d3045bb73dde758"]
    let aes     = Format.toString("% /StrF /Strings", Security)
    let unknown = Format.toString("% /StrF /Unknown", Security)
    checkEncryptedLinkOwners(aes.toString(), Addresses)
    checkEncryptedLinkOwners(unknown.toString(), Addresses, available: false)
}

// Links can be read independently, and supported targets survive a full document rewrite.
#test
{
    let source   = linkFixture()
    let fileName = Testing.tempFilePath("pdf-link-", ".pdf")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, source.toSlice())

    var reader = expect Reader.open(fileName)
    let links  = expect reader.loadPageLinks(0)
    Swag.require(links.count == 5)
    Swag.require(links[0].kind == .Uri and links[0].uri == "articles/a(1)")
    Swag.require(links[0].bounds == Math.Rectangle{10, 10, 12, 35})
    Swag.require(links[1].kind == .Page and links[1].pageIndex == 1 and links[1].position == Math.Point{40, 280})
    Swag.require(links[2].kind == .Page and links[2].pageIndex == 1 and links[2].position == Math.Point{50, 260})
    Swag.require(links[3].kind == .Unsupported and links[4].kind == .Unsupported)
    Swag.require((expect reader.loadPageLinks(1)).isEmpty())

    Swag.require((expect reader.loadPage(0)).links.isEmpty())
    let annotated = expect reader.loadPage(0, includeLinks: true)
    Swag.require(annotated.links.count == links.count and annotated.links[1].position == links[1].position)
    let document = expect Document.load(fileName)
    Swag.require(document.uriBase == "https://example.test/" and document.pages[0].links.count == links.count)
    let output  = expect document.encode()
    let decoded = expect Document.decode(output.toSlice())
    Swag.require(decoded.uriBase == document.uriBase and decoded.pages[0].links.count == 3)
    for ref link, index in decoded.pages[0].links
    {
        let expected = ref links[index]
        Swag.require(link.kind == expected.kind and link.bounds == expected.bounds and link.uri == expected.uri)
        Swag.require(link.pageIndex == expected.pageIndex and link.position == expected.position)
    }
}

// Authored URI strings are literal data. Local destinations track page removal.
#test
{
    var source = Document.create()
    var first  = Page.create(300, 240)
    const Uri = "https://example.test/a(1)\\b?q=100%25"
    first.addUriLink({3, 5, 100, 25}, Uri)
    first.addPageLink({3, 40, 100, 25}, 1)
    first.addPageLink({3, 70, 100, 25}, 3, {30, 45})
    source.addPage(#move first)
    source.addPage(Page.create(310, 250))
    source.addPage(Page.create(320, 260))
    source.addPage(Page.create(330, 270))
    source.removePage(1)
    Swag.require(source.pages.count == 3 and source.pages[1].width == 320 and source.pages[2].width == 330)

    let fileName = Testing.tempFilePath("pdf-authored-link-", ".pdf")
    defer discard catch File.delete(fileName)
    expect source.save(fileName)
    let result = expect Document.load(fileName)
    let links  = result.pages[0].links
    Swag.require(links.count == 2)
    Swag.require(links[0].kind == .Uri and
                 links[0].uri == Uri and
                 links[0].bounds == Math.Rectangle{3, 5, 100, 25})
    Swag.require(links[1].kind == .Page and links[1].pageIndex == 2 and links[1].position == Math.Point{30, 45})
}
