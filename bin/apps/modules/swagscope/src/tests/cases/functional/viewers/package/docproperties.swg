#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Viewers

// An office document names its title, its author, the day it was created and the program that
// saved it: Office Open XML in its core and application parts, OpenDocument in its meta part,
// whose generator loses its build details.
#test
{
    let docx = Package.DocumentProperties.read(scopeTestFixturePath("docx/poi-sample.docx"))
    Swag.require(docx.title == "Test Document" and docx.author == "Nick Burch", docx.title)
    Swag.require(docx.created == "2008-01-04" and docx.application == "Microsoft Office Word", docx.created)

    let ods = Package.DocumentProperties.read(scopeTestFixturePath("ods/monthly-budget.ods"))
    Swag.require(ods.author == "Johannes" and ods.application == "LibreOfficeDev/26.8.0.0.alpha0", ods.application)

    // A package without those parts, or a file that is no package, says nothing.
    Swag.require(Package.DocumentProperties.read(scopeTestFixturePath("docx/sample.docx")).isEmpty())
    Swag.require(Package.DocumentProperties.read(scopeTestFixturePath("png/sample.png")).isEmpty())
}

// Each office reader reads the properties with the document, on its loading worker, from the
// package it has already opened.
#test
{
    let docx = expect Docx.Document.load(scopeTestFixturePath("docx/poi-sample.docx"))
    Swag.require(docx.properties.author == "Nick Burch", docx.properties.author)

    let odt = expect Odt.Document.load(scopeTestFixturePath("odt/sample.odt"))
    Swag.require(odt.properties.application == "LibreOfficeDev/26.8.0.0.alpha0", odt.properties.application)

    let pptx = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/poi-sample.pptx"))
    Swag.require(pptx.properties.title == "SlideShow Sample", pptx.properties.title)

    let odp = expect Odp.load(scopeTestFixturePath("odp/poi-sample.odp"))
    Swag.require(odp.properties.title == "SlideShow Sample" and odp.properties.author == "Nick Burch", odp.properties.author)

    let xlsx = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/monthly-budget.xlsx"))
    Swag.require(xlsx.properties.author == "Johannes" and xlsx.properties.application == "Microsoft Excel")

    let ods = expect Ods.load(scopeTestFixturePath("ods/monthly-budget.ods"))
    Swag.require(ods.properties.author == "Johannes" and ods.properties.application == "LibreOfficeDev/26.8.0.0.alpha0")
}

// A workbook keeps the properties it opened even if the package disappears before the
// information sheet is first shown.
#test
{
    let fileName = tempFilePath("scope-workbook-properties-", ".xlsx")
    defer discard catch File.delete(fileName)
    let bytes = expect File.readAllBytes(scopeTestFixturePath("xlsx/monthly-budget.xlsx"))
    discard expect File.writeAllBytes(fileName, bytes.toSlice())
    let modification = (expect File.info(fileName)).lastWriteTime.toString(.DateTimeIsoHm)

    var host: HeadlessHost
    let window = createFramedViewerWindow(ref host, light: false)
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == "xlsx")
    Swag.require(not window.infoSheet.isLocallyVisible())

    expect File.delete(fileName)
    window.toggleInformation()
    Swag.require(window.information.entry.size == bytes.count and window.information.entry.modified == modification)
    let text = window.infoSheet.text()
    Swag.require(Utf8.contains(text, "Author\nJohannes") and
                 Utf8.contains(text, "Created\n2016-06-02") and
                 Utf8.contains(text, "Application\nMicrosoft Excel"),
                 text)
}

// The information sheet of an opened office document gives what its package says of it.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/poi-sample.pptx"), false)
    let view   = assume cast(*Pptx.Panel, window.instances[window.activeChoiceIndex].view)
    let sheet  = InfoSheet.create(ref host.root)
    view.describeInformation(sheet)
    let text = sheet.text()
    Swag.require(Utf8.contains(text, "Title\nSlideShow Sample") and Utf8.contains(text, "Author\nNick Burch"), text)
    Swag.require(Utf8.contains(text, "Created\n2008-01-04") and Utf8.contains(text, "Application\nMicrosoft Office PowerPoint"), text)
}
