#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Message bodies and attachments remain selectable source in the Text fallback.
#test
{
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    for fileName in ["eml/sample.eml", "eml/truncated.eml"]
    {
        let path = scopeTestFixturePath(fileName)
        window.openFile(path, remember: false)
        completeQueuedViewerFile(ref host, window)
        Swag.require(window.choices.count != 0, fileName)
        Swag.require(window.choices[window.activeChoiceIndex].key == PlainText.ViewerKey, fileName)

        let view = assume cast(*PlainText.Panel, window.currentView)
        completeTextReads(ref host, view)
        let source = view.editor.text()
        Swag.require(Utf8.contains(source, "Subject: North Basin"), fileName)
        Swag.require(Utf8.contains(source, "=?UTF-8?Q?R=C3=A9ception?="), fileName)
        Swag.require(Utf8.contains(source, "Relev=E9 du matin au bassin nord."), fileName)
        Swag.require(Utf8.contains(source, "<a href=\"https://example.invalid/field-notes\">"), fileName)
        Swag.require(Utf8.contains(source, "<img src=\"https://example.invalid/north-basin.png\""), fileName)
        Swag.require(Utf8.contains(source, "c2l0ZSxyZWFkaW5nD"), fileName)
        Swag.require(not Utf8.contains(source, "North Basin,12.5"), fileName)
        Swag.require(Utf8.contains(source, "--scope-mixed--") == (fileName == "eml/sample.eml"), fileName)

        let attachmentName = "filename*=UTF-8''relev%C3%A9.csv"
        let message        = expect File.readAllText(path)
        let offset         = message.indexOf(attachmentName)
        Swag.require(offset != Swag.U64.Max, fileName)
        Swag.require(view.revealOffset(offset, attachmentName), fileName)
        Swag.require(view.editor.selectedText() == attachmentName, fileName)
    }
}

// Binary offers decoded envelope, text and attachment metadata while Text keeps the source.
#test
{
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    defer host.shutdown()
    let path = scopeTestFixturePath("eml/sample.eml")
    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is PlainText.Panel)
    window.setFileViewer(path, PlainText.ViewerKey, "binary")
    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Binary.Panel)
    let binary = assume cast(*Binary.Panel, window.currentView)
    binary.loadTask.wait()
    host.fireTimers()
    Swag.require(binary.doc.report.formatName == "EML")
    let report = binary.doc.report.toText()
    Swag.require(Utf8.contains(report, "North Basin Réception"))
    Swag.require(Utf8.contains(report, "Field Desk <field-desk@example.invalid>"))
    Swag.require(Utf8.contains(report, "Relevé du matin au bassin nord."))
    Swag.require(Utf8.contains(report, "relevé.csv") and Utf8.contains(report, "text/csv"))
    var foundSize = false
    for ref row in binary.doc.report.rows where row.label == Binary.texts().eml_DecodedSize
    {
        foundSize = row.value == StrConv.toDisplaySize(32)
    }

    Swag.require(foundSize)
    Swag.require(Utf8.contains(report, Binary.texts().eml_HtmlOmitted))
    Swag.require(not Utf8.contains(report, "https://example.invalid/field-notes"))
    Swag.require(not Utf8.contains(report, "https://example.invalid/north-basin.png"))
    Swag.require(not Utf8.contains(report, "North Basin,12.5"))
}

// A truncated attachment retains its identity but has no confirmed decoded size.
#test
{
    var doc: Binary.Document
    Swag.require(doc.open(scopeTestFixturePath("eml/truncated.eml")) and doc.report.formatName == "EML")
    let report = doc.report.toText()
    Swag.require(Utf8.contains(report, "North Basin Réception"))
    Swag.require(Utf8.contains(report, "Relevé du matin au bassin nord."))
    Swag.require(Utf8.contains(report, "relevé.csv") and Utf8.contains(report, "text/csv"))
    Swag.require(Utf8.contains(report, Binary.texts().eml_IncompletePart))
    for ref row in doc.report.rows where row.label == Binary.texts().eml_DecodedSize
    {
        Swag.require(false, row.value)
    }
}

// The number of parsed MIME parts stays bounded even when each part is individually small.
#test
{
    var source: String = "Subject: =?UTF-8?Q?Bounded=0D=0AMIME?=\r\nContent-Type: multipart/mixed; boundary=bound\r\n\r\n"
    for 65
    {
        source += "--bound\r\nContent-Type: text/plain\r\n\r\nA text line.\r\n"
    }

    source += "--bound--\r\n"
    let file = Testing.tempFilePath("scope-mail-part-limit-", ".eml")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, source)
    var doc: Binary.Document
    Swag.require(doc.open(file) and doc.report.formatName == "EML")
    var parts = 0_u32
    for ref row in doc.report.rows where row.kind == .Group and row.label == Binary.texts().eml_PlainText
    {
        parts += 1
    }

    Swag.require(parts == 64 and doc.report.summary == "Bounded  MIME")
    Swag.require(Utf8.contains(doc.report.toText(), Binary.texts().eml_InspectionLimit))
}

// Both attachments are below the individual ceiling, and their combined size exceeds it.
#test
{
    var source: String = "Subject: Transfer budget\r\nContent-Type: multipart/mixed; boundary=bound\r\n\r\n"
    for name in ["first.bin", "second.bin"]
    {
        source += "--bound\r\nContent-Type: application/octet-stream\r\nContent-Disposition: attachment; filename="
        source += name
        source += "\r\nContent-Transfer-Encoding: base64\r\n\r\n"
        let groups = name == "first.bin" ? 65536 : 32768
        for groups
        {
            source += "AQID"
        }

        source += "\r\n"
    }

    source += "--bound\r\nContent-Type: text/plain\r\n\r\nReadable after limit.\r\n--bound--\r\n"
    let file = Testing.tempFilePath("scope-mail-decoded-limit-", ".eml")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, source)
    var doc: Binary.Document
    Swag.require(doc.open(file) and doc.report.formatName == "EML")
    var sizes = 0_u32
    for ref row in doc.report.rows where row.label == Binary.texts().eml_DecodedSize
    {
        Swag.require(row.value == StrConv.toDisplaySize(196608))
        sizes += 1
    }

    let report = doc.report.toText()
    Swag.require(sizes == 1 and Utf8.contains(report, "first.bin") and Utf8.contains(report, "second.bin"))
    Swag.require(Utf8.contains(report, Binary.texts().eml_InspectionLimit))
    Swag.require(Utf8.contains(report, "Readable after limit."))
    Swag.require(not Utf8.contains(report, Binary.texts().eml_UnreadablePart))
}

// Folding cannot extend one value indefinitely within a still-bounded header block.
#test
{
    var value: String
    for 1024
    {
        value += 'a'_u8
    }

    var source: String = "From: fixture@example.invalid\r\nSubject: bounded\r\n"
    for 4
    {
        source += " "
        source += value
        source += "\r\n"
    }

    source += "\r\nThe message body.\r\n"
    let file = Testing.tempFilePath("scope-mail-folded-limit-", ".eml")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, source)
    var doc: Binary.Document
    Swag.require(doc.open(file) and doc.report.formatName == "EML")
    Swag.require(Utf8.contains(doc.report.toText(), Binary.texts().eml_InspectionLimit))
}
