#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

private const MsgTextLimit      = 256 * 1024_u64
private const MsgEntryLimit     = 64_u64
private const MsgRootHeader     = 32_u64
private const MsgEmbedHeader    = 24_u64
private const MsgChildHeader    = 8_u64
private const MsgProperties     = "__properties_version1.0"
private const MsgAttachPrefix   = "__attach_version1.0_#"
private const MsgRecipPrefix    = "__recip_version1.0_#"
private const MsgSeconds1601    = 265_046_774_399_u64     // 9999-12-31 23:59:59, in seconds since 1601.
private const MapiTypeLong      = 0x0003_u32
private const MapiTypeTime      = 0x0040_u32
private const MapiAttachMessage = 5_u64

// A text value read from a stream, and the directory entry that holds it.
private struct MsgText
{
    value:  String
    offset: u64 = Swag.U64.Max
}

// One storage of an Outlook message: its entries by name, and its table of fixed-size properties.
private struct MsgStorage
{
    id:         u32
    header:     u64
    ids:        Array!{u32}
    names:      Array!{String}
    properties: Array!{u8}
}

private impl MsgStorage
{
    // Returns the position of the entry called `name`, or the maximum value when there is none.
    mtd const find(name: string)->u64
    {
        for entry, index in .names where deref entry == name
        {
            return index
        }

        return Swag.U64.Max
    }

    // Returns the value of the fixed-size property `id` of type `type`, when the table has it.
    mtd const fixed(id, type: u32)->struct {found: bool, value: u64}
    {
        var result: #returntype
        let tag = (id << 16) | type
        var at  = .header
        while at + 16 <= .properties.count
        {
            if msgScalar(.properties.toSlice(), at, 4) == cast(u64, tag)
            {
                result.found = true
                result.value = msgScalar(.properties.toSlice(), at + 8, 8)
                return result
            }

            at += 16
        }

        return result
    }
}

// Reads `size` little-endian bytes at `offset`; a read outside the slice yields zero.
func msgScalar(bytes: [..] const u8, offset, size: u64)->u64
{
    if offset > bytes.count or size > bytes.count - offset
    {
        return 0
    }

    var result = 0_u64
    for index in size
    {
        result |= cast(u64, bytes[offset + index]) << (8 * index)
    }

    return result
}

// Returns a FILETIME, counted in 100 ns since 1601, as the calendar time it names.
private func msgTimeText(value: u64)->String
{
    if not value
    {
        return texts().ui_NotSet
    }

    let seconds = value / Time.TicksPerSecond
    if seconds > MsgSeconds1601
    {
        return texts().ui_NotDate
    }

    let epoch = Time.Timestamp.fromDateTime({1601, 1, 1})
    let stamp = Time.Timestamp.fromTicks(epoch.ticks + value)
    return Format.toString("% UTC", stamp.toDateTime().toString(.DateTimeIso))
}

// Joins a display name and an address the way a mail client shows a participant.
func msgParticipant(name, address: string)->String
{
    if not name.count or name == address
    {
        return address
    }

    return not address.count ? String.from(name) : Format.toString("% <%>", name, address)
}

private struct OutlookMessage
{
    #[Swag.View]
    directory: *CfbDirectory
    #[Swag.View]
    report:    *Report
    limited:   bool
}

private impl OutlookMessage
{
    mtd open(id: u32, header: u64)->MsgStorage fail
    {
        var result: #returntype
        result.id     = id
        result.header = header
        result.ids    = try .directory.children(id)
        for child in result.ids
        {
            let offset = try .directory.entryOffset(child)
            result.names.add(try .directory.entryName(offset))
        }

        let table = result.find(MsgProperties)
        if table != Swag.U64.Max
        {
            result.properties = try .directory.readStream(result.ids[table], MsgTextLimit)
        }

        return result
    }

    // Returns the stream `__substg1.0_<tag><type>` of a storage, or nothing when it has none.
    mtd stream(storage: *const MsgStorage, tag, type: string)->struct {id: u32, found: bool}
    {
        var name = String.from("__substg1.0_")
        name += tag
        name += type
        let index = storage.find(name)
        if index == Swag.U64.Max
        {
            return {0, false}
        }

        return {storage.ids[index], true}
    }

    // Returns a string property, stored either as UTF-16 or as an 8-bit string.
    mtd text(storage: *const MsgStorage, tag: u32)->MsgText
    {
        var result: #returntype
        let hex = hexText(tag, 4)
        let key = hex[2 to]
        for type in ["001F", "001E"]
        {
            let found = .stream(storage, key, type)
            if not found.found
            {
                continue
            }

            let bytes = catch .directory.readStream(found.id, MsgTextLimit)
            {
                .limited = true
                return result
            }

            let encoding = type == "001F" ? Text.Encoding.Utf16Le : Text.Encoding.Windows1252
            var text     = Text.decode(bytes.toSlice(), encoding)
            while text.count and text[text.count - 1] == 0
            {
                text.removeBack()
            }

            result.value  = text
            result.offset = catch .directory.entryOffset(found.id) orelse Swag.U64.Max
            return result
        }

        return result
    }

    // Reports one string property as a field of the open group.
    mtd field(label: string, text: MsgText)
    {
        if not text.value.isEmpty()
        {
            .report.field(text.offset, CfbEntrySize, label, mailSingleLine(text.value))
        }
    }

    mtd participant(name, address: MsgText)->MsgText
    {
        var result: #returntype
        result.value  = msgParticipant(mailSingleLine(name.value), mailSingleLine(address.value))
        result.offset = name.offset != Swag.U64.Max ? name.offset : address.offset
        return result
    }

    mtd timeField(label: string, storage: *const MsgStorage, id: u32)
    {
        let time = storage.fixed(id, MapiTypeTime)
        if time.found and time.value
        {
            .report.derived(label, msgTimeText(time.value))
        }
    }

    mtd envelope(storage: *const MsgStorage)
    {
        let texts = texts()
        .report.beginGroup(texts.eml_Envelope, open: true)
        defer .report.endGroup()

        .field(texts.msg_Class, .text(storage, 0x001A))
        var sender = .text(storage, 0x5D01)
        if sender.value.isEmpty()
        {
            sender = .text(storage, 0x0C1F)
        }

        .field("From", .participant(.text(storage, 0x0C1A), sender))
        .field("To", .text(storage, 0x0E04))
        .field("Cc", .text(storage, 0x0E03))
        .field("Bcc", .text(storage, 0x0E02))
        .timeField(texts.msg_Sent, storage, 0x0039)
        .timeField(texts.msg_Received, storage, 0x0E06)
        .field("Subject", .text(storage, 0x0037))
    }

    mtd body(storage: *const MsgStorage)
    {
        let texts = texts()
        let plain = .text(storage, 0x1000)
        if not plain.value.isEmpty()
        {
            .report.beginGroup(texts.eml_PlainText, offset: plain.offset, length: CfbEntrySize, open: true)
            reportMailText(.report, mailBodyText(plain.value))
            .report.endGroup()
        }

        let html = .text(storage, 0x1013)
        if not html.value.isEmpty() or .stream(storage, "1013", "0102").found
        {
            .report.note(texts.eml_HtmlOmitted)
        }

        if .stream(storage, "1009", "0102").found
        {
            .report.note(texts.msg_RtfOmitted)
        }
    }

    mtd recipients(root: *const MsgStorage)
    {
        let texts = texts()
        var shown = 0_u64
        for name, index in root.names where Utf8.startsWith(deref name, MsgRecipPrefix)
        {
            if shown == MsgEntryLimit
            {
                .report.note(texts.eml_InspectionLimit)
                break
            }

            let storage = catch .open(root.ids[index], MsgChildHeader)
            {
                continue
            }

            let address = .text(ref storage, 0x39FE)
            let person  = .participant(.text(ref storage, 0x3001), address.value.isEmpty() ? .text(ref storage, 0x3003) : address)
            if person.value.isEmpty()
            {
                continue
            }

            if not shown
            {
                .report.beginGroup(texts.msg_Recipients, open: true)
            }

            let kind  = storage.fixed(0x0C15, MapiTypeLong)
            let label = kind.found and kind.value == 2 ? "Cc" : (kind.found and kind.value == 3 ? "Bcc" : "To")
            .report.field(person.offset, CfbEntrySize, label, person.value)
            shown += 1
        }

        if shown
        {
            .report.endGroup()
        }
    }

    mtd attachment(root: *const MsgStorage, index: u64)
    {
        let texts   = texts()
        let storage = catch .open(root.ids[index], MsgChildHeader)
        {
            return
        }

        var name = .text(ref storage, 0x3707)
        if name.value.isEmpty()
        {
            name = .text(ref storage, 0x3704)
        }

        if name.value.isEmpty()
        {
            name = .text(ref storage, 0x3001)
        }

        let media  = .text(ref storage, 0x370E)
        let method = storage.fixed(0x3705, MapiTypeLong)
        let entry  = catch .directory.entryOffset(root.ids[index]) orelse Swag.U64.Max
        .report.beginGroup(texts.eml_Attachment, mailSingleLine(name.value), mailSingleLine(media.value), offset: entry, length: CfbEntrySize, open: true)
        defer .report.endGroup()

        if method.found and method.value == MapiAttachMessage
        {
            let nested = storage.find("__substg1.0_3701000D")
            if nested != Swag.U64.Max
            {
                let message = catch .open(storage.ids[nested], MsgEmbedHeader)
                {
                    return
                }

                .report.derived(texts.msg_Embedded, mailSingleLine(.text(ref message, 0x0037).value))
            }

            return
        }

        let data = .stream(ref storage, "3701", "0102")
        if data.found
        {
            let size = catch .directory.streamSize(data.id)
            {
                return
            }

            .report.derived(texts.eml_DecodedSize, displaySize(size))
            let bytes = catch .directory.readStream(data.id, MailAttachmentBytes - .report.attachmentBytes)
            {
                return
            }

            discard .report.keepAttachment(name.value, bytes.toSlice())
        }
    }

    mtd attachments(root: *const MsgStorage)
    {
        var shown = 0_u64
        for name, index in root.names where Utf8.startsWith(deref name, MsgAttachPrefix)
        {
            if shown == MsgEntryLimit
            {
                .report.note(texts().eml_InspectionLimit)
                break
            }

            .attachment(root, index)
            shown += 1
        }
    }
}

// Reports an Outlook message, a compound file whose streams hold MAPI properties, and returns
// whether `directory` is one. The message is shown through the same envelope, text and attachment
// groups as a MIME message; the directory catalog still follows it.
func reportOutlookMessage(directory: *CfbDirectory, report: *Report)->bool
    where ends directory.miniFat
    where ends report.attachments
    where ends report.rows
    where ends directory.rootChain
    where ends report.summary
    where ends report.formatName
{
    var reader = OutlookMessage{directory, report}
    let root   = catch reader.open(0, MsgRootHeader)
    {
        return false
    }

    if root.find(MsgProperties) == Swag.U64.Max
    {
        return false
    }

    let texts   = texts()
    let subject = mailSingleLine(reader.text(ref root, 0x0037).value)
    report.formatName = texts.msg_Name
    report.summary    = subject.isEmpty() ? String.from(texts.msg_Name) : subject
    reader.envelope(ref root)
    reader.body(ref root)
    reader.recipients(ref root)
    reader.attachments(ref root)
    if reader.limited
    {
        report.note(texts.eml_InspectionLimit)
    }

    return true
}
