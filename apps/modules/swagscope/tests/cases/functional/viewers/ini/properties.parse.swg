#global #[Swag.StrictSafety]

#global private

using Core, Gui, Viewers

const ParseEscapedUrl = "https\\://services.gradle.org/distributions/gradle-8.14-bin.zip"
const ParseDecodedUrl = "https://services.gradle.org/distributions/gradle-8.14-bin.zip"

// A line ending in an odd number of backslashes continues on the next one, whose leading blanks
// are dropped. The outline keeps the range the author wrote, and a comment never continues.
#test
{
    const Source = "# comment \\\nfruits = apple, \\\r\n    banana, \\\n\tkiwi\nlo\\\n  ng\\\n  : \\u00\\\ne9\neven = a\\\\\nblank = b\\\n\nlast = c\\"
    let file = Testing.tempFilePath("scope-props-continuation-", ".properties")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, Source)
    let doc = expect IniTree.Document.load(file, viewerFileIdentity(file), .Properties)
    Swag.require(doc.entries.count == 5)
    Swag.require(doc.name(0) == "fruits" and doc.value(0) == "apple, banana, kiwi")
    Swag.require(doc.sourceValue(0) == "apple, \\\r\n    banana, \\\n\tkiwi")
    Swag.require(doc.name(1) == "long" and doc.value(1) == "é")
    Swag.require(doc.spelling(doc.entries[1].nameStart, doc.entries[1].nameEnd) == "lo\\\n  ng")
    Swag.require(doc.value(2) == "a\\")
    Swag.require(doc.name(3) == "blank" and doc.value(3) == "b")
    Swag.require(doc.name(4) == "last" and doc.value(4) == "c")
}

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

    for unsupported in ["same=1\ns\\u0061me=2", "bad=\\u00xz", "bad=\\uD83D", "\uFEFFfirst=1"]
    {
        discard expect File.writeAllText(file, unsupported)
        var error: Swag.Error
        discard catch IniTree.Document.load(file, viewerFileIdentity(file), .Properties) into error
        Swag.require(error.value() is Errors.InvalidFormatError or error.value() is Errors.UnsupportedFormatError)
    }
}
