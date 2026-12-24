#global internal

using Core, Gui, Viewers

const LongDeckSlides = 300_u64

func longDeck()->String
{
    var order: String = "<p:presentation><p:sldIdLst>"
    var links: String = "<Relationships>"
    var parts: Array!{ZipFixtureEntry}
    for i in LongDeckSlides
    {
        order += Format.toString("""<p:sldId id="%" r:id="s%"/>""", 256 + i, i)
        links += Format.toString("""<Relationship Id="s%" Type="relationships/slide" Target="slides/s%.xml"/>""", i, i)
        var part: ZipFixtureEntry
        part.name = Format.toString("ppt/slides/s%.xml", i)
        part.plain.add(cast([..] const u8, Format.toString("<p:sld><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>Slide number %</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>", i + 1).toSlice()))
        part.packed = part.plain
        parts.add(part)
    }

    order += "</p:sldIdLst></p:presentation>"
    links += "</Relationships>"
    for source in [{name: "ppt/presentation.xml", text: order}, {name: "ppt/_rels/presentation.xml.rels", text: links}]
    {
        var part: ZipFixtureEntry
        part.name = source.name
        part.plain.add(source.text.toSlice())
        part.packed = part.plain
        parts.add(part)
    }

    let file = Testing.tempFilePath("scope-long-deck-", ".pptx")
    discard expect File.writeAllBytes(file, buildZipEntries(parts.toSlice()).toSlice())
    return file
}

func longDrawing()->String
{
    var pages: String
    for i in LongDeckSlides
    {
        pages += Format.toString("""<draw:page draw:name="Slide %"><draw:frame><draw:text-box><text:p>Slide number %</text:p></draw:text-box></draw:frame></draw:page>""", i + 1, i + 1)
    }

    return odpTestPackage(pages)
}

func finishDecoding(host: *Testing.HeadlessHost, view: *Pptx.Panel)
{
    while view.decoding.isPending()
    {
        view.decoding.task.wait()
        host.pump()
    }
}

func decodedSlides(view: *Pptx.Panel)->u64
{
    var count = 0_u64
    for ref page in view.presentation.slides where not page.deferred
    {
        count += 1
    }

    return count
}
