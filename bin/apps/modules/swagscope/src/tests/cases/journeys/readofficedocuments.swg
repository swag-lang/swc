#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Review published Office and PDF documents and a LibreOffice Draw export in one native window.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: ScopeJourney
    journey.setup()
    let window = journey.window

    let wordFile = journey.copyData("viewer.poi-sample.docx", "sample.docx")
    window.openFile(wordFile)
    journey.waitForFile(wordFile)
    Swag.require(window.choices[window.activeChoiceIndex].key == "docx")
    let word      = expect cast(*Docx.Panel, window.currentView)
    let wordFound = word.view!.findText("This is page two")
    Swag.require(wordFound)

    let budgetFile = journey.copyData("viewer.monthly-budget.xlsx", "budget.xlsx")
    window.openFile(budgetFile)
    journey.waitForFile(budgetFile)
    Swag.require(window.choices[window.activeChoiceIndex].key == "xlsx")
    let budget = expect cast(*Xlsx.Panel, window.currentView)
    window.sendCommandEvent(ViewerCommands.Find)
    window.searchBox.setText("Groceries")
    journey.waitFor("budget match at B15", func|window, budget|()->bool =>
                    window.searchComplete and
                    budget.grid!.selected.label() == "B15" and
                    budget.grid!.selectedText() == "Groceries")

    let slidesFile = journey.copyData("viewer.poi-sample.pptx", "slides.pptx")
    window.openFile(slidesFile)
    journey.waitForFile(slidesFile)
    Swag.require(window.choices[window.activeChoiceIndex].key == "pptx")
    let slides = expect cast(*Pptx.Panel, window.currentView)
    Swag.require(slides.slide == 0 and slides.presentation.slides.count == 2)
    slides.turn(1)
    slides.setTextMode(true)
    let slideFound = slides.view!.findText("This is the second slide")
    Swag.require(slides.slide == 1 and slideFound)

    let drawingFile = journey.copyData("viewer.shapes.odg", "drawing.odg")
    window.openFile(drawingFile)
    journey.waitForFile(drawingFile)
    Swag.require(window.choices[window.activeChoiceIndex].key == "odg")
    let drawing = expect cast(*Pptx.Panel, window.currentView)
    Swag.require(drawing.slide == 0 and drawing.presentation.slides[0].title == "Vector showcase")
    drawing.turn(1)
    Swag.require(drawing.slide == 1)
    Swag.require(Utf8.contains(window.readingLine.details.text(), Pptx.texts().ui_Simplified))

    let reportFile = journey.copyData("viewer.openmp-reference.pdf", "reference.pdf")
    window.openFile(reportFile)
    journey.waitForFile(reportFile)
    Swag.require(window.choices[window.activeChoiceIndex].key == "pdf")
    let report = expect cast(*PdfDocument.Panel, window.currentView)
    Swag.require(report.pdfView.pageCount() == 67)
    window.sendCommandEvent(ViewerCommands.Find)
    window.searchBox.setText("__kmpc_dispatch_init_4")
    journey.waitFor("PDF search across all 67 pages", func|window|()->bool =>
                    window.searchComplete and
                    not window.searchMatches.isEmpty() and
                    window.searchIndex == 0)
    Swag.require(window.searchMatches.back().major == 66)
    window.sendCommandEvent(ViewerCommands.FindPrevious)
    journey.waitFor("PDF index on final page", func|report|()->bool => report.pdfView.pageIndex == 66)
}
