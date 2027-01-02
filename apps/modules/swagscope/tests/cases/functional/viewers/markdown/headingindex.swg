#global private

using Core, Gui, Viewers

// The index read one small segment at a time lists what the parser lists from the whole source,
// wherever the segments fall.
#test
{
    var source: String = "---\ntitle: Sample\n\n# not a heading\n---\n\n"
    for index in 40
    {
        source += Format.toString("# Section %\n\nSome prose.\nMore prose.\n\n", index)
        source += "```text\n# in a fence\n\n~~~\n```\n\n<!-- a comment\n\n# hidden\n-->\n\n"
        source += Format.toString("Underlined %\n---\n\n## See [the guide][ref] %\n- item\n\n---\n\n", index, index)
    }

    source += "[ref]: https://example.com/guide\n\n## Last\n"

    let fileName = Testing.tempFilePath("scope-heading-index-", ".md")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, source.toString())

    let expected = Markdown.parseHeadings(source)
    Swag.require(expected.count > 80)
    for segmentSize in [cast(u64, 1), 7, 64, 500, 64 * 1024]
    {
        let found = expect indexMarkdownHeadings(fileName, segmentSize)
        Swag.require(found.count == expected.count, Format.toString("%: % for %", segmentSize, found.count, expected.count))
        for heading, index in found
        {
            let wanted = ref expected[index]
            Swag.require(heading.title == wanted.title and heading.level == wanted.level, Format.toString("%: title % is %", segmentSize, index, heading.title))
            Swag.require(heading.sourceOffset == wanted.sourceOffset, Format.toString("%: offset of %", segmentSize, heading.title))
        }
    }
}
