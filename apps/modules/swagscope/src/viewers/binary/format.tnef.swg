#global internal
#global namespace Viewers.Binary

using Core

private const TnefMagic: [4] u8  = [0x78, 0x9F, 0x3E, 0x22]
private const TnefAttributeLimit = 4096_u64
private const TnefPropertyLimit  = 4096_u64
private const TnefEntryLimit     = 64_u64
private const TnefTextLimit      = 256 * 1024_u64
private const TnefOverhead       = 11_u64     // Level, identifier, length and trailing checksum.
private const TnefMessageClass   = 0x0007_8008_u32
private const TnefSubject        = 0x0001_8004_u32
private const TnefDateSent       = 0x0003_8005_u32
private const TnefDateReceived   = 0x0003_8006_u32
private const TnefBody           = 0x0002_800C_u32
private const TnefMessageProps   = 0x0006_9003_u32
private const TnefAttachStart    = 0x0006_9002_u32
private const TnefAttachProps    = 0x0006_9005_u32
private const TnefAttachData     = 0x0006_800F_u32
private const TnefAttachTitle    = 0x0001_8010_u32

func isTnef(bytes: [..] const u8)->bool
{
    if bytes.count < TnefMagic.count + 2
    {
        return false
    }

    for index in TnefMagic.count where bytes[index] != TnefMagic[index]
    {
        return false
    }

    return true
}

// One property found in a MAPI property block: where its value is and how it is encoded.
private struct TnefProperty
{
    found:  bool
    type:   u32
    at:     u64
    length: u64
}

// Returns the number of bytes a fixed-size MAPI value of `type` occupies, or zero when it varies.
private func tnefFixedSize(type: u32)->u64
{
    switch type
    {
    case 0x0002, 0x0003, 0x0004, 0x000A, 0x000B: return 4
    case 0x0005, 0x0006, 0x0007, 0x0014, 0x0040: return 8
    case 0x0048: return 16
    }

    return 0
}

// Walks a MAPI property block, as stored in a TNEF attribute, and locates the property `wanted`.
//
// The walk stops at a type it cannot size, so a block that uses one reports only what precedes it.
private func tnefProperty(block: [..] const u8, wanted: u32)->TnefProperty
{
    var result: #returntype
    let count = Math.min(msgScalar(block, 0, 4), TnefPropertyLimit)
    var at    = 4_u64
    for _ in count
    {
        if at + 4 > block.count
        {
            return result
        }

        let tag  = cast(u32, msgScalar(block, at, 4))
        let id   = tag >> 16
        var type = tag & 0xFFFF
        at += 4
        if id >= 0x8000
        {
            // A named property carries a GUID, then either a number or a UTF-16 name.
            if at + 24 > block.count
            {
                return result
            }

            let named = msgScalar(block, at + 16, 4)
            at += 20
            if named
            {
                at += 4 + ((msgScalar(block, at, 4) + 3) & ~3_u64)
            }
            else
            {
                at += 4
            }
        }

        let multiple = (type & 0x1000) != 0
        type &= 0x0FFF
        let fixed = tnefFixedSize(type)
        if fixed
        {
            var values = 1_u64
            if multiple
            {
                values = msgScalar(block, at, 4)
                at     += 4
            }

            at += values * fixed
            continue
        }

        if type != 0x001E and type != 0x001F and type != 0x0102 and type != 0x000D
        {
            return result
        }

        let values = Math.min(msgScalar(block, at, 4), TnefPropertyLimit)
        at += 4
        for _ in values
        {
            let length = msgScalar(block, at, 4)
            at += 4
            if at > block.count or length > block.count - at
            {
                return result
            }

            if id == wanted and not result.found
            {
                result.found  = true
                result.type   = type
                result.at     = at
                result.length = length
            }

            at += (length + 3) & ~3_u64
        }
    }

    return result
}

// Decodes the string property `wanted` of a MAPI block, or returns an empty string.
private func tnefString(block: [..] const u8, wanted: u32)->String
{
    let property = tnefProperty(block, wanted)
    if not property.found or
       (property.type != 0x001E and property.type != 0x001F) or
       property.length > TnefTextLimit
    {
        return {}
    }

    let encoding = property.type == 0x001F ? Text.Encoding.Utf16Le : Text.Encoding.Windows1252
    var text     = Text.decode(block[property.at until property.at + property.length], encoding)
    while text.count and text[text.count - 1] == 0
    {
        text.removeBack()
    }

    return text
}

private struct TnefAttachment
{
    offset: u64
    dataAt: u64
    name:   String
    media:  String
    size:   u64
}

private struct TnefMessage
{
    messageClass: String
    subject:      String
    sent:         String
    received:     String
    body:         String
    properties:   Array!{u8}
    attachments:  Array!{TnefAttachment}
}

// Returns the 8-bit text of an attribute without its terminating NUL.
private func tnefAttributeText(bytes: [..] const u8)->String
{
    var text = Text.decode(bytes, .Windows1252)
    while text.count and text[text.count - 1] == 0
    {
        text.removeBack()
    }

    return text
}

// Returns the date of an attribute made of year, month, day, hour, minute and second words.
private func tnefDateText(bytes: [..] const u8)->String
{
    if bytes.count < 12
    {
        return {}
    }

    let year  = msgScalar(bytes, 0, 2)
    let month = msgScalar(bytes, 2, 2)
    let day   = msgScalar(bytes, 4, 2)
    if year < 1 or year > 9999 or month < 1 or month > 12 or day < 1 or day > 31
    {
        return texts().ui_NotDate
    }

    return Format.toString("%-%{02}-%{02} %{02}:%{02}:%{02}",
                           year,
                           month,
                           day,
                           msgScalar(bytes, 6, 2),
                           msgScalar(bytes, 8, 2),
                           msgScalar(bytes, 10, 2))
}

// Reads every attribute of a TNEF stream, such as the `winmail.dat` Outlook attaches to a message
// whose formatting or attachments the receiving mail system could not carry.
//
// Returns whether the stream ended inside an attribute or beyond the loaded prefix.
private func tnefRead(image: *const BinaryImage, message: *TnefMessage)->bool
{
    var at        = 6_u64
    var attached  = false
    var attribute = 0_u64
    while at + TnefOverhead <= image.bytes.count
    {
        if attribute == TnefAttributeLimit or Swag.isCancelled()
        {
            return true
        }

        attribute += 1
        let level  = image.bytes[at]
        let id     = cast(u32, msgScalar(image.bytes, at + 1, 4))
        let length = msgScalar(image.bytes, at + 5, 4)
        let start  = at + 9
        if length > image.bytes.count - start or image.bytes.count - start - length < 2
        {
            return true
        }

        let data = image.bytes[start until start + length]
        if level == 1
        {
            switch id
            {
            case TnefMessageClass: message.messageClass = tnefAttributeText(data)
            case TnefSubject:      message.subject = tnefAttributeText(data)
            case TnefDateSent:     message.sent = tnefDateText(data)
            case TnefDateReceived: message.received = tnefDateText(data)
            case TnefBody:         message.body = length <= TnefTextLimit ? tnefAttributeText(data) : String{}
            case TnefMessageProps: message.properties.add(data)
            }
        }
        else if level == 2
        {
            if id == TnefAttachStart or not attached
            {
                if message.attachments.count == TnefEntryLimit
                {
                    return true
                }

                message.attachments.add(TnefAttachment{offset: at})
                attached = true
            }

            let current = message.attachments.backPtr()
            switch id
            {
            case TnefAttachTitle:
                current.name = tnefAttributeText(data)

            case TnefAttachData:
                current.size   = length
                current.dataAt = start

            case TnefAttachProps:
                let long = tnefString(data, 0x3707)
                if not long.isEmpty()
                {
                    current.name = long
                }

                current.media = tnefString(data, 0x370E)
                let binary = tnefProperty(data, 0x3701)
                if binary.found and not current.size
                {
                    current.size = binary.length
                }
            }
        }

        at = start + length + 2
    }

    return at < image.bytes.count or image.isBounded()
}

// Reports a TNEF stream as a message: its envelope, plain text body and attachments.
func reportTnef(image: *BinaryImage, report: *Report)
{
    let texts = texts()
    image.bigEndian   = false
    report.formatName = texts.tnef_Name
    report.summary    = texts.tnef_Name
    var message = TnefMessage{}
    let clipped = tnefRead(image, ref message)

    var subject = mailSingleLine(message.subject)
    if subject.isEmpty()
    {
        subject = mailSingleLine(tnefString(message.properties.toSlice(), 0x0037))
    }

    let sender = tnefString(message.properties.toSlice(), 0x0C1A)
    let from   = tnefString(message.properties.toSlice(), 0x5D01)
    if not subject.isEmpty()
    {
        report.summary = subject
    }

    report.beginGroup(texts.eml_Envelope, offset: 0, length: 6, open: true)
    report.numField(4, 2, texts.tnef_Key, cast(u64, image.u16At(4)))
    if not message.messageClass.isEmpty()
    {
        report.derived(texts.msg_Class, mailSingleLine(message.messageClass))
    }

    if not sender.isEmpty() or not from.isEmpty()
    {
        report.derived("From", msgParticipant(mailSingleLine(sender), mailSingleLine(from)))
    }

    let primary = mailSingleLine(tnefString(message.properties.toSlice(), 0x0E04))
    if not primary.isEmpty()
    {
        report.derived("To", primary)
    }

    let cc = mailSingleLine(tnefString(message.properties.toSlice(), 0x0E03))
    if not cc.isEmpty()
    {
        report.derived("Cc", cc)
    }

    if not message.sent.isEmpty()
    {
        report.derived(texts.msg_Sent, message.sent)
    }

    if not message.received.isEmpty()
    {
        report.derived(texts.msg_Received, message.received)
    }

    if not subject.isEmpty()
    {
        report.derived("Subject", subject)
    }

    report.endGroup()

    var body = message.body
    if body.isEmpty()
    {
        body = tnefString(message.properties.toSlice(), 0x1000)
    }

    if not body.isEmpty()
    {
        report.beginGroup(texts.eml_PlainText, open: true)
        reportMailText(report, mailBodyText(body))
        report.endGroup()
    }

    if tnefProperty(message.properties.toSlice(), 0x1013).found
    {
        report.note(texts.eml_HtmlOmitted)
    }

    if tnefProperty(message.properties.toSlice(), 0x1009).found
    {
        report.note(texts.msg_RtfOmitted)
    }

    for attachment in message.attachments
    {
        report.beginGroup(texts.eml_Attachment, mailSingleLine(attachment.name), mailSingleLine(attachment.media), offset: attachment.offset, length: 9, open: true)
        report.derived(texts.eml_DecodedSize, displaySize(attachment.size))
        if attachment.dataAt and attachment.size
        {
            discard report.keepAttachment(attachment.name, image.bytes[attachment.dataAt until attachment.dataAt + attachment.size])
        }

        report.endGroup()
    }

    if clipped
    {
        image.truncated = true
        report.note(texts.eml_InspectionLimit)
    }
}
