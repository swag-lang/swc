#global if #command == Swag.CompilerCommand.Test
#global internal

using Core, Pixel

func guiFixturePath(name: string)->String
{
    let extension = Path.extension(name) orelse ""
    Swag.require(extension.count > 1)
    let fixtureRoot   = Path.combine(testSourceRoot(#curlocation), "fixtures")
    let extensionRoot = Path.combine(fixtureRoot, String.toLower(extension[1 to]))
    return Path.combine(extensionRoot, name)
}

func htmlFixturePath()->String => guiFixturePath("html.comprehensive.html")

func parseDocument(source: string)->HtmlDocument
{
    var result = HtmlDocument.create()
    var parser: HtmlParser
    parser.start(ref result)
    parser.feed(source)
    parser.finish()
    return result
}
