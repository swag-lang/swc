#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Returns the bytes of the file `name` in `folder`.
func extractedBytes(folder, name: string)->Array!{u8}
{
    return expect File.readAllBytes(Path.combine(folder, name))
}

// A MIME attachment too large for the inspection budget is still kept, decoded, and extracted.
#test
{
    var source: String = "Subject: Files\r\nContent-Type: multipart/mixed; boundary=bound\r\n\r\n"
    source += "--bound\r\nContent-Type: application/octet-stream\r\nContent-Disposition: attachment; filename=\"big.bin\"\r\nContent-Transfer-Encoding: base64\r\n\r\n"
    for _ in 100000
    {
        source += "AQID"
    }

    source += "\r\n--bound\r\nContent-Type: text/plain\r\nContent-Disposition: attachment; filename=\"../notes?.txt\"\r\n\r\nhello\r\n"
    source += "--bound\r\nContent-Type: text/plain\r\nContent-Disposition: attachment; filename=\"notes?.txt\"\r\n\r\nagain\r\n--bound--\r\n"
    let file = Testing.tempFilePath("scope-mail-extract-", ".eml")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, source)
    var doc: Binary.Document
    Swag.require(doc.open(file) and doc.report.attachments.count == 3)
    Swag.require(doc.report.attachments[0].data.count == 300000)

    let folder = Testing.tempFilePath("scope-mail-extract-", "")
    defer discard catch Directory.delete(folder, recurse: true)
    let result = expect Binary.extractMailAttachments(ref doc.report, folder)
    Swag.require(result.written == 3 and result.kept == 0)
    Swag.require(extractedBytes(folder, "big.bin").count == 300000)
    Swag.require(extractedBytes(folder, "notes_.txt").count == 5)
    Swag.require(extractedBytes(folder, "notes_ (2).txt").count == 5)

    // A second extraction into the same folder leaves every file as it was.
    let again = expect Binary.extractMailAttachments(ref doc.report, folder)
    Swag.require(again.written == 0 and again.kept == 3)
}

// The attachment names a platform would refuse are cleaned, and an empty name is numbered.
#test
{
    Swag.require(Binary.attachmentFileName("a/b\\c:d.txt", 0) == "c_d.txt")
    Swag.require(Binary.attachmentFileName("", 2) == "attachment-3")
    Swag.require(Binary.attachmentFileName("..", 0) == "attachment-1")
}
