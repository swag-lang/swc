#global internal
#global namespace Viewers.PdfDocument

using Core, Gui

// The most rows one component list adds to the Information sheet.
private const MaxComponentRows = 40_u64

// The largest embedded file the viewer extracts.
private const MaxAttachmentBytes = 512 * 1024 * 1024_u64

// Returns the final path component of an author-supplied name with every character a file system
// treats specially replaced, or `fallback` when nothing usable remains.
//
// The original name is data, never a path: separators cannot lead outside the destination folder.
func safeComponentName(name, fallback: string)->String
{
    var start = 0_u64
    for index in name.count
    {
        if name[index] == '/' or name[index] == '\\'
        {
            start = index + 1
        }
    }

    var bytes: Array!{u8}
    for index in start until name.count
    {
        let byte = name[index]
        let bad  = byte < 0x20 or
                   byte == 0x7F or
                   byte == '<' or
                   byte == '>' or
                   byte == ':' or
                   byte == '"' or
                   byte == '|' or
                   byte == '?' or
                   byte == '*'
        bytes.add(bad ? '_'_u8 : byte)
    }

    while bytes.count and (bytes.back() == '.' or bytes.back() == ' ')
    {
        discard bytes.popBack()
    }

    let result = String.from(cast(string, bytes.toSlice()))
    return result.isEmpty() ? String.from(fallback) : result
}

// Chooses the file name each attachment is saved under, unique within the batch.
func attachmentFileNames(attachments: [..] const Pdf.Attachment)->Array!{String}
{
    var result: #returntype
    for attachment, index in attachments
    {
        let own  = attachment.fileName.isEmpty() ? attachment.key.toString() : attachment.fileName.toString()
        var name = safeComponentName(own, Format.toString("attachment-%", index + 1).toString())
        for earlier in result
        {
            if earlier == name
            {
                name = Format.toString("%-%", index + 1, name)
                break
            }
        }

        result.add(#move name)
    }

    return result
}

// Writes every attachment of `view` into `folder` under its own name, with the bytes the file stores.
//
// Existing files are never replaced: the call fails before writing when any target exists.
func saveAttachments(view: *PdfView, inventory: *const Pdf.Inventory, folder: string)->u64 fail
    where ends view
{
    let names = attachmentFileNames(inventory.attachments.toSlice())
    for name in names
    {
        if File.exists(Path.combine(folder, name.toString()))
        {
            fail Errors.InvalidFormatError{texts().ui_ExportExists}
        }
    }

    for attachment, index in inventory.attachments
    {
        let bytes = #move try view.readAttachment(attachment, MaxAttachmentBytes)
        let data  = bytes.toSlice()
        try writePdfExport(Path.combine(folder, names[index].toString()), ref data)
    }

    return inventory.attachments.count
}

// Returns the file extension of an image stream kept in its own format, or empty for samples.
func imageExtension(encoding: Pdf.ImageEncoding)->string
{
    switch encoding
    {
    case .Jpeg:     return ".jpg"
    case .Jpeg2000: return ".jp2"
    case .Ccitt, .Jbig2, .Raw: return ""
    }
}

// Writes the JPEG and JPEG 2000 images of page `pageIndex` as the file stores them.
//
// Images in other encodings are samples rather than image files and are skipped.
func saveImages(view: *PdfView, pageIndex: u64, stem, folder: string)->u64 fail
    where ends view
{
    let images = try view.loadPageImages(pageIndex)
    var targets: Array!{String}
    for image in images where image.objectNumber != 0 and imageExtension(image.encoding).count
    {
        let name   = Format.toString("%-page-%-object-%.%", stem, pageIndex + 1, image.objectNumber, imageExtension(image.encoding)[1 until])
        let target = Path.combine(folder, name.toString())
        if File.exists(target)
        {
            fail Errors.InvalidFormatError{texts().ui_ExportExists}
        }

        targets.add(String.from(target))
    }

    var written = 0_u64
    for image in images where image.objectNumber != 0 and imageExtension(image.encoding).count
    {
        let stream = #move try view.readImageStream(image)
        let data   = stream.bytes.toSlice()
        try writePdfExport(targets[written].toString(), ref data)
        written += 1
    }

    return written
}

impl Panel
{
    // Returns the components the document lists, read on first use.
    mtd documentComponents()->*const Pdf.Inventory
    {
        if not .componentsRead
        {
            .components     = #move .pdfView.loadInventory()
            .componentsRead = true
        }

        return ref .components
    }

    // Lists the passive components of the document: what its author allows, its annotations,
    // attachments, form fields, layers, signatures and script actions, and the images of the page
    // in view. Nothing listed is opened, decoded or run.
    mtd describeComponents(sheet: *InfoSheet)
    {
        let labels    = texts()
        let inventory = .documentComponents()
        if inventory.permissions.encrypted
        {
            sheet.addSection(labels.ui_Permissions)
            let rules = inventory.permissions
            sheet.addReading(labels.ui_PermPrint, rules.canPrint ? labels.ui_Allowed : labels.ui_NotAllowed)
            sheet.addReading(labels.ui_PermModify, rules.canModify ? labels.ui_Allowed : labels.ui_NotAllowed)
            sheet.addReading(labels.ui_PermCopy, rules.canCopy ? labels.ui_Allowed : labels.ui_NotAllowed)
            sheet.addReading(labels.ui_PermAnnotate, rules.canAnnotate ? labels.ui_Allowed : labels.ui_NotAllowed)
            sheet.addReading(labels.ui_PermFillForms, rules.canFillForms ? labels.ui_Allowed : labels.ui_NotAllowed)
            sheet.addReading(labels.ui_PermAccessibility, rules.canExtract ? labels.ui_Allowed : labels.ui_NotAllowed)
            sheet.addReading(labels.ui_PermAssemble, rules.canAssemble ? labels.ui_Allowed : labels.ui_NotAllowed)
            sheet.addReading(labels.ui_PermHighQuality, rules.canPrintHighQuality ? labels.ui_Allowed : labels.ui_NotAllowed)
        }

        .describeAnnotations(sheet, inventory)
        if not inventory.attachments.isEmpty()
        {
            sheet.addSection(labels.ui_Attachments)
            for attachment, index in inventory.attachments where index < MaxComponentRows
            {
                var parts: Array!{String}
                if not attachment.mimeType.isEmpty()
                {
                    parts.add(attachment.mimeType)
                }

                if attachment.size != Swag.U64.Max
                {
                    parts.add(Format.toString(labels.ui_Bytes, attachment.size))
                }

                if attachment.pageIndex != Swag.U64.Max
                {
                    parts.add(Format.toString(labels.ui_PageNumber, attachment.pageIndex + 1))
                }

                let name = attachment.fileName.isEmpty() ? (attachment.key.isEmpty() ? String.from(labels.ui_Unnamed) : attachment.key) : attachment.fileName
                sheet.addReading(name.toString(), joinParts(parts.toSlice()).toString())
            }

            .describeMoreRows(sheet, inventory.attachments.count)
        }

        if not inventory.fields.isEmpty()
        {
            sheet.addSection(labels.ui_FormFields)
            for field, index in inventory.fields where index < MaxComponentRows
            {
                var parts: Array!{String}
                parts.add(String.from(fieldKindText(field.kind)))
                if not field.value.isEmpty()
                {
                    parts.add(field.value)
                }

                sheet.addReading(field.name.toString(), joinParts(parts.toSlice()).toString())
            }

            .describeMoreRows(sheet, inventory.fields.count)
        }

        if not inventory.layers.isEmpty()
        {
            sheet.addSection(labels.ui_Layers)
            for layer, index in inventory.layers where index < MaxComponentRows
            {
                var state = String.from(layer.visible ? labels.ui_LayerShown : labels.ui_LayerHidden)
                if layer.locked
                {
                    state = Format.toString("% · %", state, labels.ui_LayerLocked)
                }

                sheet.addReading(layer.name.isEmpty() ? labels.ui_Unnamed : layer.name.toString(), state.toString())
            }

            .describeMoreRows(sheet, inventory.layers.count)
        }

        if not inventory.signatures.isEmpty()
        {
            sheet.addSection(labels.ui_Signatures)
            for signature, index in inventory.signatures where index < MaxComponentRows
            {
                var parts: Array!{String}
                if not signature.signed
                {
                    parts.add(String.from(labels.ui_SignatureUnsigned))
                }
                else
                {
                    if not signature.signer.isEmpty()
                    {
                        parts.add(signature.signer)
                    }

                    let date = pdfDateText(signature.date.toString())
                    if not date.isEmpty()
                    {
                        parts.add(date)
                    }

                    parts.add(String.from(labels.ui_SignatureUnverified))
                }

                sheet.addReading(signature.fieldName.toString(), joinParts(parts.toSlice()).toString())
            }

            .describeMoreRows(sheet, inventory.signatures.count)
        }

        if not inventory.scripts.isEmpty()
        {
            sheet.addSection(labels.ui_Scripts)
            sheet.addReading(labels.ui_ScriptActions, Format.toString(labels.ui_ScriptsInert, inventory.scripts.count).toString())
        }

        let images = catch .pdfView.loadPageImages(.pdfView.pageIndex) orelse {}
        if not images.isEmpty()
        {
            sheet.addSection(labels.ui_PageImages)
            for image, index in images where index < MaxComponentRows
            {
                let encoding = imageEncodingText(image.encoding)
                let value    = Format.toString("% × % · % · %", image.width, image.height, encoding, Format.toString(labels.ui_Bytes, image.storedSize))
                sheet.addReading(image.name.toString(), value.toString())
            }

            .describeMoreRows(sheet, images.count)
        }
    }

    mtd describeAnnotations(sheet: *InfoSheet, inventory: *const Pdf.Inventory)
        where ends sheet
    {
        if inventory.annotations.isEmpty()
        {
            return
        }

        // One count per subtype, in the order each subtype first appears.
        var subtypes: Array!{String}
        var counts:   Array!{u64}
        for annotation in inventory.annotations
        {
            var found = false
            for subtype, index in subtypes where subtype == annotation.subtype
            {
                counts[index] += 1
                found         = true
                break
            }

            if not found
            {
                subtypes.add(annotation.subtype)
                counts.add(1)
            }
        }

        let labels = texts()
        sheet.addSection(labels.ui_Annotations)
        for subtype, index in subtypes
        {
            sheet.addReading(subtype.toString(), Format.toString("%", counts[index]).toString())
        }

        var commented = 0_u64
        for annotation in inventory.annotations where not annotation.contents.isEmpty()
        {
            if commented == 0
            {
                sheet.addSection(labels.ui_Comments)
            }

            if commented >= MaxComponentRows
            {
                commented += 1
                continue
            }

            commented += 1
            let label = Format.toString("% · %", Format.toString(labels.ui_PageNumber, annotation.pageIndex + 1), annotation.subtype)
            sheet.addReading(label.toString(), annotation.contents.toString())
        }

        .describeMoreRows(sheet, commented)
    }

    mtd describeMoreRows(sheet: *InfoSheet, total: u64)
        where ends sheet
    {
        if total > MaxComponentRows
        {
            sheet.addReading("…", Format.toString(texts().ui_MoreRows, total - MaxComponentRows).toString())
        }
    }
}

private func joinParts(parts: [..] const String)->String
{
    var result: String
    for part, index in parts
    {
        if index
        {
            result += " · "
        }

        result += deref part
    }

    return result
}

private func fieldKindText(kind: Pdf.FormFieldKind)->string
{
    let labels = texts()
    switch kind
    {
    case .Text:        return labels.ui_FieldText
    case .CheckBox:    return labels.ui_FieldCheckBox
    case .RadioButton: return labels.ui_FieldRadio
    case .PushButton:  return labels.ui_FieldPush
    case .ComboBox:    return labels.ui_FieldCombo
    case .ListBox:     return labels.ui_FieldList
    case .Signature:   return labels.ui_FieldSignature
    case .Unknown:     return labels.ui_FieldUnknown
    }
}

private func imageEncodingText(encoding: Pdf.ImageEncoding)->string
{
    switch encoding
    {
    case .Jpeg:     return "JPEG"
    case .Jpeg2000: return "JPEG 2000"
    case .Ccitt:    return "CCITT"
    case .Jbig2:    return "JBIG2"
    case .Raw:      return texts().ui_ImageRaw
    }
}
