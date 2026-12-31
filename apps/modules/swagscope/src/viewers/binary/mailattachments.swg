#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

// The folder an extraction writes into, as the extraction command receives it.
struct MailExtractRequest
{
    #[CommandLine.ArgParams(help: "Folder that receives the attachments.")]
    folder: String
}

// What an extraction did with the attachments of a message.
struct MailExtractResult
{
    written: u32     // Files created.
    kept:    u32     // Attachments left alone because a file of that name already existed.
}

// Returns a file name a folder can hold for the attachment `name`, or `attachment-N` when the
// message gave none: the last path component, without control characters or the characters a
// platform refuses.
func attachmentFileName(name: string, index: u64)->String
{
    var result: String
    var last = 0_u64
    for byte, position in name where byte == '/' or byte == '\\'
    {
        last = position + 1
    }

    for byte in name[last to]
    {
        let refused = byte < 32 or
                      byte == '<' or
                      byte == '>' or
                      byte == ':' or
                      byte == '"' or
                      byte == '|' or
                      byte == '?' or
                      byte == '*'
        result.append(refused ? '_'_u8 : byte)
    }

    let trimmed = Latin1.trim(result.toString())
    if not trimmed.count or trimmed == "." or trimmed == ".."
    {
        return Format.toString("attachment-%", index + 1)
    }

    return String.from(trimmed)
}

// Writes the attachments `report` kept into `folder`, creating it. A file that is already there is
// kept, and two attachments of one name get a number before the extension.
func extractMailAttachments(report: *const Report, folder: string)->MailExtractResult fail
{
    var result: #returntype
    try Directory.create(folder, recurse: true)
    var used: Array!{String}
    for attachment, index in report.attachments
    {
        let original = attachmentFileName(attachment.name.toString(), index)
        var name     = original
        var copy     = 1_u32
        for
        {
            var duplicate = false
            for other in used where Utf8.compare(other.toString(), name.toString(), .Latin1NoCase) == 0
            {
                duplicate = true
                break
            }

            if not duplicate
            {
                break
            }

            copy += 1
            let base = Path.fileNameWithoutExtension(original.toString()) orelse ""
            let tail = Path.extension(original.toString()) orelse ""
            name = Format.toString("% (%)%", attachmentFileName(base, index), copy, tail)
        }

        used.add(name)
        let path = Path.combine(folder, name.toString())
        if File.exists(path)
        {
            result.kept += 1
            continue
        }

        try File.writeAllBytesAtomic(path.toString(), attachment.data.toSlice(), replace: false)
        result.written += 1
    }

    return result
}
