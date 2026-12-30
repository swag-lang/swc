using Core, Pixel, Pdf

// A page whose image, form or content cannot be decoded keeps the marks around it when the read
// allows a partial page, and each omission is named with its cause. A strict read still fails.
#test
{
    var reader = expect Reader.open(guiTestFixturePath("partial-decode.pdf"))
    Swag.require(reader.pageCount() == 2)

    var strictOutcome: Swag.Error
    var strict:        #decltype(expect reader.loadPage(0))
    catch { strict = try reader.loadPage(0) } into strictOutcome
    Swag.require(strictOutcome.value() != null)

    var page = expect reader.loadPage(0, allowPartial: true)
    Swag.require(page.omissions.count == 3)
    Swag.require(page.omissions[0].kind == .Image and
                 page.omissions[0].name == "ImBad" and
                 page.omissions[0].cause == .Unsupported)
    Swag.require(page.omissions[1].kind == .Image and
                 page.omissions[1].name == "ImDamaged" and
                 page.omissions[1].cause == .Damaged)
    Swag.require(page.omissions[2].kind == .Form and page.omissions[2].name == "FmDamaged")
    Swag.require(not page.omissions[0].message.isEmpty())
    Swag.require(page.omissions[0].bounds == Math.Rectangle{20, 100, 40, 40})
    Swag.require(page.omissions[1].bounds == Math.Rectangle{70, 100, 40, 40})
    Swag.require(page.omissions[2].bounds == Math.Rectangle{0, 170, 50, 50})

    // Both rectangles and both text lines survive the failures between them.
    var rectangles = 0_u64
    var text       = String{}
    for ref item in page.items
    {
        if item.kind == .Path
        {
            rectangles += 1
        }
        else if item.kind == .Text
        {
            text += item.textValue()
            text += "|"
        }
    }

    Swag.require(rectangles == 2)
    Swag.require(text == "Readable text|After the omissions|")

    // The next page is untouched, and a partial read of a complete page reports nothing.
    var second = expect reader.loadPage(1, allowPartial: true)
    Swag.require(second.omissions.isEmpty() and second.items.count == 1)

    // Reading the page again, strictly, still fails: the partial read left no state behind.
    var again: #decltype(expect reader.loadPage(0))
    catch { again = try reader.loadPage(0) } into strictOutcome
    Swag.require(strictOutcome.value() != null)
}

// The readable prefix of an array of streams survives a failed stream. An invalid stroke
// operator is skipped only in partial mode. The view and its text-only search agree.
#test
{
    var reader = expect Reader.open(guiTestFixturePath("partial-content-stream.pdf"))
    requireError(try reader.loadPageText(0))

    var page = expect reader.loadPage(0, allowPartial: true)
    Swag.require(page.omissions.count == 2)
    Swag.require(page.omissions[0].kind == .Content and page.omissions[1].kind == .Content)
    Swag.require(page.omissions[1].name == "J")
    Swag.require(page.omissions[0].bounds == Math.Rectangle.Zero)
    let text = expect reader.loadPageText(0, allowPartial: true)
    Swag.require(Utf8.contains(text.toString(), "Before the invalid operator"))
    Swag.require(Utf8.contains(text.toString(), "After the invalid operator"))
    Swag.require(TextIndex.build(ref page, includeRuns: false).text == text)
    Swag.require((expect reader.loadPageText(1)) == "Second page")
}

// A page whose compressed content is cut keeps what comes before the cut, and says so.
#test
{
    var content: String
    for line in 200
    {
        content += Format.toString("BT /F1 8 Tf 10 % Td (line %) Tj ET\n", line, line * 7919 % 1009)
    }

    var codec: Compress.ZLib
    let packed = expect codec.compress(cast([..] const u8, content.toString()))
    let half   = packed.toSlice()[until packed.count / 2]
    var extra:  Array!{u8}
    addStreamObject(ref extra, 5, "/Filter /FlateDecode", half)
    let resources = "/Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >>"
    let bytes     = singlePagePdf(resources, [], extra.toSlice(), pageDictionary: "/Contents 5 0 R")
    let path      = Testing.tempFilePath("cut-content", ".pdf")
    expect File.writeAllBytes(path, bytes.toSlice())
    defer discard catch File.delete(path)

    var reader = expect Reader.open(path)
    requireError(try reader.loadPage(0))
    let page = expect reader.loadPage(0, allowPartial: true)
    Swag.require(not page.omissions.isEmpty() and page.omissions[0].kind == .Content)
    Swag.require(page.items.count > 20 and page.items.count < 180)
    Swag.require(page.items[0].textValue() == "line 0" and page.items[10].textValue() == "line 488")
}

// Diagnoses visual fallbacks while keeping readable marks around a damaged delimiter.
#test
{
    var extra: Array!{u8}
    addObject(ref extra, 5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    addObject(ref extra, 6, "<< /Type /Font /Subtype /Type1 /BaseFont /MissingTypeface >>")
    addStreamObject(ref extra, 7, "/Type /XObject /Subtype /Form /BBox [0 0 200 100] /Filter /Unsupported", cast([..] const u8, "0 0 10 10 re f"))
    let resources = "/Font << /F 5 0 R /Sub 6 0 R >> /Shading << /Mesh << /ShadingType 6 /ColorSpace /DeviceRGB >> >> /Pattern << /Invalid << /PatternType 9 >> >> /ExtGState << /Mask << /SMask << /S /Alpha /G 7 0 R >> >> >>"
    let content   = "BT /F 10 Tf 5 88 Td (Before) Tj ET 1 1 5 5 re f q 0 0 100 50 re W n /Mesh sh Q q /Pattern cs /Invalid scn 10 20 30 40 re f Q q /Mask gs 50 20 15 10 re f Q BT /Sub 10 Tf 5 68 Td (Substitute) Tj ET BT /Unknown 10 Tf 7 Tr 5 48 Td (Clip text) Tj ET 0 0 10 10 ] re f 75 20 15 10 re f BT /F 10 Tf 5 28 Td (After) Tj ET"
    let bytes     = singlePagePdf(resources, cast([..] const u8, content), extra.toSlice())
    let path      = Testing.tempFilePath("pdf-diagnosed-marks-", ".pdf")
    discard expect File.writeAllBytes(path, bytes.toSlice())
    defer discard catch File.delete(path)

    var reader = expect Reader.open(path)
    var page   = expect reader.loadPage(0, allowPartial: true)
    Swag.require(page.omissions.count == 6, Format.toString("%", page.omissions.count))
    Swag.require(page.omissions[0].kind == .Shading and page.omissions[0].cause == .Unsupported)
    Swag.require(page.omissions[0].name == "Mesh" and page.omissions[0].bounds == Math.Rectangle{0, 50, 100, 50})
    Swag.require(page.omissions[1].kind == .Pattern and page.omissions[1].cause == .Damaged)
    Swag.require(page.omissions[1].bounds == Math.Rectangle{10, 40, 30, 40})
    Swag.require(page.omissions[2].kind == .SoftMask and page.omissions[2].bounds == Math.Rectangle{50, 70, 15, 10})
    Swag.require(page.omissions[3].kind == .Font and page.omissions[3].name == "Sub")
    Swag.require(page.omissions[4].kind == .TextClip and page.omissions[4].cause == .Unsupported)
    Swag.require(page.omissions[5].kind == .Content and page.omissions[5].name == "]")

    var paths: u64
    for item in page.items where item.kind == .Path
    {
        paths += 1
    }

    // Only the valid rectangles paint, including the one with unmasked fallback coverage.
    Swag.require(paths == 3)
    let text = expect reader.loadPageText(0, allowPartial: true)
    Swag.require(TextIndex.build(ref page, includeRuns: false).text == text)
    Swag.require(Utf8.contains(text.toString(), "Before") and
                 Utf8.contains(text.toString(), "Substitute") and
                 Utf8.contains(text.toString(), "After"))
}

// A cancelled partial decode stays distinguishable from damage and leaves the reader usable.
#test
{
    if not Swag.workerCount()
    {
        return
    }

    var entered, ready: Sync.Event
    entered.init()
    ready.init()
    var reader = expect Reader.open(guiTestFixturePath("partial-decode.pdf"))
    var visual, text: Swag.Error
    var task:         Swag.Task
    task.submit(func|ref entered, ref ready, ref reader, ref visual, ref text|()
    {
        entered.signal()
        ready.wait()
        discard catch reader.loadPage(0, allowPartial: true) into visual
        discard catch reader.loadPageText(0, allowPartial: true) into text
    })
    defer
    {
        ready.signal()
        task.wait()
    }

    entered.wait()
    task.cancel()
    ready.signal()
    task.wait()
    Swag.require(visual.value() is DecodeCancelledError)
    Swag.require(text.value() is DecodeCancelledError)
    Swag.require((expect reader.loadPage(1)).items.count == 1)
}
