#global #[Swag.StrictSafety]

#global private

using Core, Gui, Viewers

const ParseEscapedUrl = "https\\://services.gradle.org/distributions/gradle-8.14-bin.zip"
const ParseDecodedUrl = "https://services.gradle.org/distributions/gradle-8.14-bin.zip"

// Java separators and escapes decode names and values without losing their source ranges.
#test
{
    let content = Format.toString(" ! comment\r\nkey\\ with\\=x: hello\\u00e9 \\uD83D\\uDE00\\t\r\ndistributionUrl=%\rempty\nvariable  ${HOME}  ", ParseEscapedUrl)
    let file    = Testing.tempFilePath("scope-props-document-", ".properties")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, content)
    let doc = expect IniTree.Document.load(file, viewerFileIdentity(file), .Properties)
    Swag.require(doc.entries.count == 4 and doc.name(0) == "key with=x")
    Swag.require(doc.value(0) == "helloé 😀\t")
    Swag.require(doc.name(1) == "distributionUrl" and doc.value(1) == ParseDecodedUrl)
    Swag.require(doc.entries[1].valueStart == Utf8.indexOf(content, ParseEscapedUrl) and doc.sourceValue(1) == ParseEscapedUrl)
    Swag.require(doc.name(2) == "empty" and doc.value(2) == "")
    Swag.require(doc.value(3) == "${HOME}  ")

    for unsupported in ["same=1\ns\\u0061me=2", "long=first\\\n  second", "bad=\\u00xz", "bad=\\uD83D", "\uFEFFfirst=1"]
    {
        discard expect File.writeAllText(file, unsupported)
        var error: Swag.Error
        discard catch IniTree.Document.load(file, viewerFileIdentity(file), .Properties) into error
        Swag.require(error.value() is Errors.InvalidFormatError or error.value() is Errors.UnsupportedFormatError)
    }
}
