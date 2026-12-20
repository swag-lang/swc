using Core, Pdf

private func sha256Text(bytes: [..] const u8)->String
{
    var result: String
    for word in Hash.Sha256.compute(bytes)
    {
        result += Format.toString("%{X08}", word)
    }

    return result
}

// The inventory lists the passive components of a document without decoding or running any of
// them. The fixture's attachments, layers and signature value are authored in
// the generator script and checked here against what Poppler reports for the same file.
#test
{
    var reader = expect Reader.open(guiTestFixturePath("inventory.pdf"))
    let list   = reader.loadInventory()
    Swag.require(not list.truncated)

    // Page 1 carries nine annotations, in page order.
    Swag.require(list.annotations.count == 9)
    let note = list.annotations[0]
    Swag.require(note.subtype == "Text" and note.contents == "Check this figure" and note.author == "Reviewer")
    Swag.require(note.name == "note-1" and note.modified == "D:20260102030405Z" and note.flags == 4)
    Swag.require(note.hasAppearance and note.pageIndex == 0)
    Swag.require(note.bounds.x == 20 and
                 note.bounds.y == 50 and
                 note.bounds.width == 20 and
                 note.bounds.height == 20)
    Swag.require(list.annotations[1].subtype == "Highlight" and not list.annotations[1].hasAppearance)
    Swag.require(list.annotations[2].subtype == "Link" and list.annotations[4].subtype == "FileAttachment")
    for index in 5 until 9
    {
        Swag.require(list.annotations[index].subtype == "Widget")
    }

    // Attachments come from the name tree, the catalog's associated files, and the page.
    Swag.require(list.attachments.count == 3)
    let csv = list.attachments[0]
    Swag.require(csv.source == .Catalog and csv.key == "data.csv" and csv.fileName == "data.csv")
    Swag.require(csv.description == "Sample table" and csv.mimeType == "text/csv" and csv.relationship == "Data")
    Swag.require(csv.size == 23 and csv.modified == "D:20260101120000Z" and csv.pageIndex == Swag.U64.Max)
    let readme = list.attachments[1]
    Swag.require(readme.source == .Associated and
                 readme.fileName == "readme.txt" and
                 readme.relationship == "Supplement")
    let notes = list.attachments[2]
    Swag.require(notes.source == .Annotation and
                 notes.pageIndex == 0 and
                 notes.key == "att-1" and
                 notes.fileName == "notes.txt")

    let csvBytes = expect reader.readAttachment(csv)
    Swag.require(csvBytes.toSlice() == cast([..] const u8, "id,name\n1,alpha\n2,beta\n"))
    let readmeBytes = expect reader.readAttachment(readme, maxBytes: 1024)
    Swag.require(readmeBytes.toSlice() == cast([..] const u8, "Plain stored attachment.\n"))
    let noteBytes = expect reader.readAttachment(notes)
    Swag.require(noteBytes.toSlice() == cast([..] const u8, "Review notes for the inventory fixture.\n"))

    // Form fields keep their qualified names, values, choices and widget page.
    Swag.require(list.fields.count == 4)
    Swag.require(list.fields[0].name == "form.name" and
                 list.fields[0].kind == .Text and
                 list.fields[0].value == "Alice")
    Swag.require(list.fields[1].name == "form.agree" and
                 list.fields[1].kind == .CheckBox and
                 list.fields[1].value == "Yes")
    Swag.require(list.fields[2].name == "form.country" and
                 list.fields[2].kind == .ComboBox and
                 list.fields[2].value == "France")
    Swag.require(list.fields[2].options.count == 3 and list.fields[2].options[2] == "Brazil")
    Swag.require(list.fields[3].kind == .Signature and list.fields[3].pageIndex == 0)

    // Layers follow the default configuration.
    Swag.require(list.layers.count == 3)
    Swag.require(list.layers[0].name == "Background" and list.layers[0].visible and not list.layers[0].locked)
    Swag.require(list.layers[1].name == "Draft" and not list.layers[1].visible)
    Swag.require(list.layers[2].name == "Print marks" and list.layers[2].visible and list.layers[2].locked)

    // The signature value is reported as stored, not verified.
    Swag.require(list.signatures.count == 1)
    let signature = list.signatures[0]
    Swag.require(signature.fieldName == "form.signature" and
                 signature.signed and
                 signature.signer == "Test Signer")
    Swag.require(signature.reason == "Approval" and
                 signature.location == "Lyon" and
                 signature.date == "D:20260103040506Z")
    Swag.require(signature.subFilter == "adbe.pkcs7.detached" and
                 signature.contentsBytes == 32 and
                 not signature.coversFile)

    // Script actions are located, never read.
    Swag.require(list.scripts.count == 5)
    var origins: [5] u64
    for script in list.scripts
    {
        origins[cast(u64, script.origin)] += 1
        Swag.require(script.size > 0)
    }

    Swag.require(origins[cast(u64, ScriptOrigin.Document)] == 1 and origins[cast(u64, ScriptOrigin.OpenAction)] == 1)
    Swag.require(origins[cast(u64, ScriptOrigin.Page)] == 1 and origins[cast(u64, ScriptOrigin.Annotation)] == 1)
    Swag.require(origins[cast(u64, ScriptOrigin.Field)] == 1)
    Swag.require(not list.permissions.encrypted and list.permissions.canPrint and list.permissions.canCopy)
}

// Image XObjects are listed per page, including those inside forms, and a DCT stream is returned
// as the original JPEG file: the bytes Poppler's `pdfimages -j` writes for the same object.
#test
{
    var reader = expect Reader.open(guiTestFixturePath("inventory.pdf"))
    Swag.require((expect reader.loadPageImages(0)).isEmpty())
    let images = expect reader.loadPageImages(1)
    Swag.require(images.count == 4)

    var jpeg = images[0]
    var found: [4] bool
    for image in images
    {
        if image.name == "Jpg"
        {
            jpeg = image
            Swag.require(image.encoding == .Jpeg and image.width == 16 and image.height == 16 and image.bits == 8)
            Swag.require(image.colorSpace == "DeviceRGB" and image.storedSize == 717 and not image.isMask)
            found[0] = true
        }
        else if image.name == "Gray"
        {
            Swag.require(image.encoding == .Raw and image.width == 8 and image.colorSpace == "DeviceGray")
            found[1] = true
        }
        else if image.name == "Mask"
        {
            Swag.require(image.isMask and image.bits == 1 and image.colorSpace.isEmpty())
            found[2] = true
        }
        else if image.name == "Nested"
        {
            Swag.require(image.width == 2 and image.height == 2)
            found[3] = true
        }
    }

    for flag in found
    {
        Swag.require(flag)
    }

    let stream = expect reader.readImageStream(jpeg)
    Swag.require(stream.encoding == .Jpeg and stream.bytes.count == 717)
    Swag.require(sha256Text(stream.bytes.toSlice()) == "310392DBA7063FA2816169A20D47500769D9CEDD4D6C149CC08BD3AF1E2A2487")

    var rangeOutcome: Swag.Error
    var beyond:       #decltype(expect reader.loadPageImages(2))
    catch { beyond = try reader.loadPageImages(2) } into rangeOutcome
    Swag.require(rangeOutcome.value() != null)
}

// Strings and streams of an RC4-protected file are decrypted, and the author's restrictions are
// reported as flags: printing, modifying and copying are cleared, commenting is allowed.
#test
{
    var reader = expect Reader.open(guiTestFixturePath("inventory-encrypted.pdf"))
    let list   = reader.loadInventory()
    let rules  = list.permissions
    Swag.require(rules.encrypted and rules.revision == 3)
    Swag.require(not rules.canPrint and not rules.canModify and not rules.canCopy)
    Swag.require(rules.canAnnotate and rules.canFillForms and rules.canExtract and rules.canAssemble)

    Swag.require(list.annotations.count == 1)
    Swag.require(list.annotations[0].contents == "Encrypted comment" and list.annotations[0].author == "Author One")
    Swag.require(list.attachments.count == 1)
    Swag.require(list.attachments[0].key == "secret.txt" and list.attachments[0].fileName == "secret.txt")
    Swag.require(list.attachments[0].description == "Hidden note")
    let bytes = expect reader.readAttachment(list.attachments[0])
    Swag.require(bytes.toSlice() == cast([..] const u8, "Encrypted attachment payload.\n"))
}
