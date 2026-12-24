#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

struct WorksheetNote
{
    address: Address
    author:  String
    text:    String
}

impl WorksheetNote
{
    mtd const message()->String
    {
        if .author.isEmpty()
        {
            return String.from(.text)
        }

        return Format.toString("%\n\n%", .author, .text)
    }
}

func readWorksheetNotes(parts: *const Package.PartReader, sheetPath: string)->Array!{WorksheetNote} fail
{
    let relationships = try parts.relationships(sheetPath)
    let path = Package.relationshipPath(relationships.toSlice(), "/comments")
    if path.isEmpty()
    {
        return {}
    }

    return readNotes(try parts.text(path, limit: 2 * 1024 * 1024))
}

private func readNotes(source: string)->Array!{WorksheetNote}
{
    var notes:   #returntype
    var authors: Array!{String}
    var scan        = Package.Scanner.create(source)
    var token:   Package.Token
    var note:    WorksheetNote
    var authorIndex = Swag.U64.Max
    var inAuthor    = false
    var validNote   = false
    var inText      = false
    var phonetic    = false
    while notes.count < 4096 and scan.next(ref token)
    {
        if token.kind == .Start
        {
            if token.isElement("author")
            {
                authors.add(String{})
                inAuthor = not token.empty
            }
            else if token.isElement("comment")
            {
                note      = {}
                validNote = false
                if token.empty
                {
                    continue
                }

                note.address = catch Address.parse(token.attribute("ref") orelse "") { continue; }
                authorIndex  = catch StrConv.toU64(token.attribute("authorId") orelse "") orelse Swag.U64.Max
                validNote    = true
            }
            else if validNote and token.isElement("rPh")
            {
                phonetic = not token.empty
            }
            else if validNote and token.isElement("t")
            {
                inText = not token.empty and not phonetic
            }
        }
        else if token.kind == .End
        {
            if token.isElement("author")
            {
                inAuthor = false
            }
            else if token.isElement("rPh")
            {
                phonetic = false
            }
            else if token.isElement("t")
            {
                inText = false
            }
            else if token.isElement("comment")
            {
                if validNote and not note.text.isEmpty()
                {
                    if authorIndex < authors.count
                    {
                        let name  = authors[authorIndex].toString()
                        var count = Math.min(name.count, 512)
                        while count < name.count and count > 0 and (name[count] & 0xC0) == 0x80
                        {
                            count -= 1
                        }

                        note.author = name[until count]
                    }

                    notes.add(#move note)
                }

                validNote = false
                phonetic  = false
                inText    = false
            }
        }
        else if inAuthor
        {
            authors[authors.count - 1] += token.text
        }
        else if inText
        {
            note.text += token.text
        }
    }

    return notes
}

impl Sheet
{
    mtd const noteAt(address: Address)->maybe *const WorksheetNote
    {
        for ref note in .notes where note.address.row == address.row and note.address.column == address.column
        {
            return note
        }

        return null
    }
}

impl Grid
{
    // The triangle in the upper-right corner of the cell, empty when the cell is too small for it.
    mtd noteMarkerRect(address: Address)->Math.Rectangle
    {
        let range = .mergedRange(address)
        let rect  = .cellRect(range.first, range.last)
        let size  = Math.min(Math.min(rect.width, rect.height), 7)
        if size < 4
        {
            return {}
        }

        return {rect.right() - size, rect.y, size, size}
    }

    // Tells whether a local point lies on the note marker of the cell at `address`.
    mtd noteMarkerAt(local: Math.Point, address: Address)->bool
    {
        let range = .mergedRange(address)
        return .sheet!.noteAt(range.first) != null and .noteMarkerRect(address).contains(local)
    }

    mtd paintNotes(painter: *Painter, data: Math.Rectangle)
        where ends painter
    {
        let sheet  = unwrap .sheet
        let splitX = data.x + .frozenWidth()
        let splitY = data.y + cast(f32, .frozenOffset())
        let color  = .themeColors().arc.ensuredContrast(Color.fromArgb(Argb.White), 3)
        let brush  = Brush.createSolid(color)
        for ref note in sheet.notes
        {
            let address = note.address
            let frozenX = .frozenColumn(address.column)
            let frozenY = address.row < sheet.frozenRows
            let left    = frozenX ? data.x : splitX
            let right   = frozenX ? splitX : data.right()
            let top     = frozenY ? data.y : splitY
            let bottom  = frozenY ? splitY : data.bottom()
            let pane    = Math.Rectangle.intersect(data, {left, top, right - left, bottom - top})
            let corner  = .noteMarkerRect(address)
            if corner.isEmpty() or pane.isEmpty() or not pane.intersects(corner)
            {
                continue
            }

            var path: LinePath
            path.start(corner.x, corner.y)
            path.lineTo(corner.right(), corner.y)
            path.lineTo(corner.right(), corner.bottom())
            path.close()
            painter.pushClippingRect(pane)
            painter.fillPolygon(ref path, brush)
            painter.popClippingRect()
        }
    }

    mtd showSelectedNote()
    {
        let sheet = unwrap .sheet
        if let note = sheet.noteAt(.mergedRange(.selected).first)
        {
            MessageDlg.ok(unwrap .surface, note.message(), {title: texts().ui_ReadNote})
        }
    }
}
