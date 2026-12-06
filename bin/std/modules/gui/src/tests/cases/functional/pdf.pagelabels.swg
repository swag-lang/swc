#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pdf-save-labels-%{X016}.pdf", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    var document = Document.create()
    for index in 8
    {
        document.addPage(Page.create(120 + cast(f32, index), 80))
    }

    document.editPage(1).label = {style: .LowercaseRoman, number: 7}
    document.editPage(2).label = {style: .LowercaseRoman, number: 8}
    document.editPage(3).label = {style: .Decimal, prefix: "Annexe (夏 🌞)-", number: 4}
    document.editPage(4).label = {style: .UppercaseLetter, number: 27}
    document.editPage(5).label = {style: .UppercaseLetter, number: 28}
    document.editPage(6).label = {style: .PrefixOnly, prefix: "Cover"}
    document.editPage(7).label = {style: .PrefixOnly}

    expect document.save(fileName)
    var reader = #move expect Reader.open(fileName)
    let labels = reader.loadPageLabels()
    Swag.require(labels.count == 8)
    Swag.require(labels[0] == "1" and labels[1] == "vii" and labels[2] == "viii")
    Swag.require(labels[3] == "Annexe (夏 🌞)-4" and labels[4] == "AA" and labels[5] == "BB")
    Swag.require(labels[6] == "Cover" and labels[7] == "")

    var loaded = #move expect Document.load(fileName)
    loaded.removePage(0)
    loaded.removePage(0)
    let bytes    = #move expect loaded.encode()
    let restored = #move expect Document.decode(bytes.toSlice())
    Swag.require(restored.pages.count == 6)
    for page, index in restored.pages
    {
        let prior = ref loaded.pages[index]
        Swag.require(page.width == prior.width and
                     page.label.style == prior.label.style and
                     page.label.number == prior.label.number and
                     page.label.prefix == prior.label.prefix)
    }

    for page in restored.pages where page.width == 122
    {
        Swag.require(page.label.style == .LowercaseRoman and page.label.number == 8)
    }

    for page in restored.pages where page.width == 123
    {
        Swag.require(page.label.style == .Decimal and
                     page.label.number == 4 and
                     page.label.prefix == "Annexe (夏 🌞)-")
    }
}
