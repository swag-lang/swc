#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui, Viewers

// The full-file profile keeps source bytes, the first longest-line location, and exact scope.
#test
{
    var counter: TextStatisticsCounter
    counter.append("short\nlong", 10)
    counter.append("est line\r", 9)
    counter.append("\nlast", 5)

    let statistics = counter.finish(.Exact)
    Swag.require(statistics.bytes == 24)
    Swag.require(statistics.lines == 3 and statistics.longest == 12 and statistics.longestLine == 2)
    Swag.require(statistics.extent == .Exact)

    var data: MediaInfoData
    data.addTextStatistics(ref statistics)
    var byteCount:     String
    var coverageLabel: String
    var longest:       String
    for row in data.rows
    {
        if row.field == .ByteCount
        {
            byteCount = row.value
        }
        else if row.field == .CountExtent
        {
            coverageLabel = row.value
        }
        else if row.field == .LongestLine
        {
            longest = row.value
        }
    }

    Swag.require(byteCount == "24")
    Swag.require(coverageLabel == mediaInfoStrings().exactExtent)
    Swag.require(longest == Format.toString(mediaInfoStrings().longestLineValue, "12 characters", 2))
}

// An empty file is still an exact count and reports zero source bytes.
#test
{
    var counter: TextStatisticsCounter
    let statistics = counter.finish(.Exact)

    var data: MediaInfoData
    data.addTextStatistics(ref statistics)
    var byteCount:     String
    var coverageLabel: String
    for row in data.rows
    {
        if row.field == .ByteCount
        {
            byteCount = row.value
        }
        else if row.field == .CountExtent
        {
            coverageLabel = row.value
        }
    }

    Swag.require(byteCount == "0" and coverageLabel == mediaInfoStrings().exactExtent)
}

// The viewer's file scan includes a skipped UTF-8 BOM in its byte count.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-text-statistics-bom-", ".txt")
    defer discard catch File.delete(fileName)
    let bytes = [0xEF_u8, 0xBB_u8, 0xBF_u8, 'a'_u8, '\n'_u8, 'b'_u8]
    discard expect File.writeAllBytes(fileName, bytes)

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var session = openTestViewer(PlainText.viewerPlugin(), ref host.root, fileName)
    let view    = assume cast(*PlainText.Panel, session.view)
    defer discard view.retire()
    completeTextReads(ref host, view)
    completeTextStatistics(ref host, view)

    Swag.require(view.encoding == .Utf8 and view.contentStart == 3)
    Swag.require(view.statistics.bytes == bytes.count and view.statistics.extent == .Exact)
}

// Packed ASCII spans retain the same stream boundaries as individually decoded scalars.
#test
{
    const First = "abcdefghijklmnopqrstuvwxyz first\u00A0é\uFFFD\r"
    const Last  = "\nsecondlineABCDEFGHIJKLMNOPQRSTUVWXYZ\u007F\tfinal"
    var packed, scalar: TextStatisticsCounter
    for text in [First, Last]
    {
        packed.append(text, text.count)
        var at: u64
        while at < text.count
        {
            let {c: _, eat} = Utf8.decodeRune(text[at to])
            scalar.append(text[at until at + eat], eat)
            at += eat
        }
    }

    let actual   = packed.finish(.Exact)
    let expected = scalar.finish(.Exact)
    Swag.require(actual.bytes == expected.bytes and actual.characters == expected.characters)
    Swag.require(actual.words == expected.words and actual.lines == expected.lines)
    Swag.require(actual.lf == expected.lf and actual.cr == expected.cr and actual.crlf == expected.crlf)
    Swag.require(actual.unended == expected.unended and
                 actual.controls == expected.controls and
                 actual.replaced == expected.replaced)
    Swag.require(actual.longest == expected.longest and actual.longestLine == expected.longestLine)
}
