#global internal
#global namespace Viewers.Binary

using Core

private
{
    const SqliteCatalogPageLimit  = 128_u64
    const SqliteCatalogDepthLimit = 16_u64
    const SqliteCatalogNameLimit  = 1024_u64

    struct SqliteVarint
    {
        value: u64
        next:  u64
    }

    struct SqliteField
    {
        serial: u64
        offset: u64
        length: u64
    }

    // The walker follows only the table b-tree rooted at page one.
    struct SqliteCatalog
    {
        late image:  *BinaryImage
        late report: *Report
        pageSize:    u64
        usable:      u64
        pages:       u64
        locations:   HashSet!{u64}
        visited:     HashSet!{u64}
        cells:       u64
        records:     u64
        partial:     bool
    }
}

// SQLite puts seven bits in the first eight varint bytes and eight bits in the ninth.
private func sqliteVarint(image: *BinaryImage, offset, end: u64)->SqliteVarint
{
    var value = 0_u64
    for index in 9_u32
    {
        if offset + index >= end
        {
            break
        }

        let byte = image.u8At(offset + index)
        if index == 8
        {
            return {value << 8 | byte, offset + 9}
        }

        value = value << 7 | (byte & 0x7F)
        if not (byte & 0x80)
        {
            return {value, offset + index + 1}
        }
    }

    return {}
}

private func sqliteSerialLength(code: u64)->u64
{
    switch code
    {
    case 0, 8, 9:    return 0
    case 1, 2, 3, 4: return code
    case 5:          return 6
    case 6, 7:       return 8
    case 10, 11:     return Swag.U64.Max
    default:         return (code - 12) / 2
    }
}

private func sqliteText(field: SqliteField)->bool => field.serial >= 13 and field.serial & 1

private impl SqliteCatalog
{
    // Visits cells in b-tree order, independent of where their content sits on a page.
    mtd visit(page, depth: u64)
    {
        if not page or
           page > .pages or
           depth == SqliteCatalogDepthLimit or
           .visited.count == SqliteCatalogPageLimit or
           .visited.contains(page)
        {
            .partial = true
            return
        }

        .visited.add(page)
        let start  = (page - 1) * .pageSize
        let header = start + (page == 1 ? SqliteHeaderSize : 0)
        let end    = start + .usable
        if not .image.has(start, .pageSize)
        {
            .partial = true
            return
        }

        let kind   = .image.u8At(header)
        let branch = kind == 5
        if not branch and kind != 13
        {
            .partial = true
            return
        }

        let count    = cast(u64, .image.u16At(header + 3))
        let pointers = header + (branch ? 12 : 8)
        let content  = pointers + count * 2
        if content > end
        {
            .partial = true
            return
        }

        for index in count
        {
            if .cells == ListLimit
            {
                .partial = true
                return
            }

            .cells += 1
            let cell = start + cast(u64, .image.u16At(pointers + index * 2))
            if cell < content or cell >= end or .locations.contains(cell)
            {
                .partial = true
                continue
            }

            .locations.add(cell)
            if branch
            {
                if end - cell < 5 or not sqliteVarint(.image, cell + 4, end).next
                {
                    .partial = true
                    continue
                }

                .visit(.image.u32At(cell), depth + 1)
            }
            else if not .record(cell, end)
            {
                .partial = true
            }
        }

        if branch
        {
            .visit(.image.u32At(header + 8), depth + 1)
        }
    }

    // Reads one complete local sqlite_schema record. Overflow chains and SQL contents
    // are outside this catalog, and one unsupported record does not discard its neighbors.
    mtd record(cell, pageEnd: u64)->bool
    {
        let length = sqliteVarint(.image, cell, pageEnd)
        if not length.next or length.value > .usable - 35
        {
            return false
        }

        let rowId = sqliteVarint(.image, length.next, pageEnd)
        if not rowId.next or length.value > pageEnd - rowId.next
        {
            return false
        }

        let start = rowId.next
        let end   = start + length.value
        let size  = sqliteVarint(.image, start, end)
        if not size.next or size.value < size.next - start or size.value > length.value
        {
            return false
        }

        let headerEnd = start + size.value
        var header    = size.next
        var body      = headerEnd
        var fields: [5] SqliteField
        for index in fields.count
        {
            let serial = sqliteVarint(.image, header, headerEnd)
            if not serial.next
            {
                return false
            }

            let bytes = sqliteSerialLength(serial.value)
            if bytes > end - body
            {
                return false
            }

            fields[index] = {serial.value, body, bytes}
            header        = serial.next
            body          += bytes
        }

        let root = fields[3]
        if header != headerEnd or
           body != end or
           not sqliteText(fields[0]) or
           not sqliteText(fields[1]) or
           not sqliteText(fields[2]) or
           not (root.serial >= 1 and root.serial <= 6 or root.serial == 8 or root.serial == 9) or
           not (fields[4].serial == 0 or sqliteText(fields[4]))
        {
            return false
        }

        let kind  = .identifier(fields[0])
        let name  = .identifier(fields[1])
        let owner = .identifier(fields[2])
        if not name.count or
           not owner.count or
           (kind != "table" and kind != "index" and kind != "view" and kind != "trigger")
        {
            return false
        }

        if root.length and .image.u8At(root.offset) & 0x80
        {
            return false
        }

        let page = root.length ? .image.scalarAt(root.offset, root.length) : cast(u64, root.serial == 9)
        if page > Swag.U32.Max
        {
            return false
        }

        let detail = page ? Format.toString(texts().sqlite_CatalogRoot, owner, page) : Format.toString(texts().sqlite_CatalogNoRoot, owner)
        .report.field(fields[1].offset, fields[1].length, name, kind, detail)
        .records += 1
        return true
    }

    mtd identifier(field: SqliteField)->string
    {
        if field.length > SqliteCatalogNameLimit
        {
            return ""
        }

        let bytes = .image.bytes[field.offset until field.offset + field.length]
        for byte in bytes where byte < 32 or byte == 127
        {
            return ""
        }

        return Utf8.isValid(bytes) ? cast(string, bytes) : ""
    }
}

func reportSqliteCatalog(image: *BinaryImage, report: *Report, pageSize, usable, pages: u64, encoding: u32)
    where ends report.rows
{
    let strings  = texts()
    let position = report.rows.count
    report.beginGroup("sqlite_schema", offset: SqliteHeaderSize, length: Math.min(usable, image.bytes.count) - SqliteHeaderSize, open: true)
    defer report.endGroup()

    if encoding > 1
    {
        report.note(strings.sqlite_CatalogEncoding)
        return
    }

    with var reader: SqliteCatalog
    {
        .image    = image
        .report   = report
        .pageSize = pageSize
        .usable   = usable
        .pages    = pages
    }

    reader.visit(1, 0)
    report.rows[position].value = Format.toString("%", reader.records)
    if reader.partial
    {
        report.note(strings.sqlite_CatalogPartial)
    }
}
