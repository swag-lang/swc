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
