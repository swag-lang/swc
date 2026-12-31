#global #[Swag.StrictSafety]
#global public
#global namespace Driver

using Core

// Replaces a range of bytes of a source.
struct SourceEdit
{
    public
    {
        first: u64        // Offset of the first byte to replace
        last:  u64        // Offset that follows the last one
        text:  String     // What replaces them
    }
}

// Holds the changes of one source.
struct EditedFile
{
    public
    {
        path:      String     // Absolute path of the source
        digest:    String     // First sixteen digits of the SHA-256 of the text that the changes are made for
        edits:     Array!{SourceEdit}     // Changes, in the order of the records
        isDivided: bool       // The records were made for several texts, so that they cannot all be right
    }
}

// Holds the changes that the output of the compiler describes with its `edit` records.
//
// ```swag
// var changes: Driver.EditSet
// changes.read(output, try Directory.currentPath())
// for ref file in changes.files
// {
//     var bytes = try File.readAllBytes(file.path)
//     let fault = file.applyTo(ref bytes)
// }
// ```
struct EditSet
{
    public
    {
        files: Array!{EditedFile}     // One for each source
        left:  u32     // Number of records with an unsupported byte escape
    }
}

impl EditSet
{
    // Adds the changes that `output` describes. Its relative paths start from `directory`. Other lines change nothing,
    // and neither does a record that repeats another one.
    mtd read(output, directory: string)
        where ends .files
    {
        for line in Tokenize.split(output, '\n'_u8)
        {
            var path, digest: String
            var edit:         SourceEdit
            if not readRecord(Latin1.trim(line), ref path, ref digest, ref edit)
            {
                continue
            }

            if edit.text == "\\x0A"
            {
                edit.text = "\n"
            }
            else if Utf8.contains(cast([..] const u8, edit.text), "\\x")
            {
                .left += 1
                continue
            }

            .fileAt(absolutePath(directory, path), digest).add(#move edit)
        }
    }

    // Returns the number of changes.
    mtd const count()->u64
    {
        var result = 0_u64
        for ref file in .files
        {
            result += file.edits.count
        }

        return result
    }

    private mtd fileAt(path, digest: string)->*EditedFile
    {
        for ref file in .files where Path.equals(file.path, path)
        {
            file.isDivided = file.isDivided or file.digest != digest
            return file
        }

        .files.add(EditedFile{path: path, digest: digest})
        return .files.backPtr()
    }
}

impl EditedFile
{
    // Adds a change, unless it is there already.
    mtd add(edit: SourceEdit)
        where ends .edits
    {
        for ref known in .edits where known.first == edit.first and known.last == edit.last and known.text == edit.text
        {
            return
        }

        .edits.add(edit)
    }

    // Applies the changes to the bytes of the source. Returns why it cannot, and then changes nothing, or an empty text.
    mtd const applyTo(bytes: *Array!{u8})->String
        where ends bytes
    {
        let current = digestOf(bytes.toSlice())
        if .isDivided or .digest != current
        {
            return Format.toString("it changed since the compiler measured its edits (recorded source %, found %)", .digest, current)
        }

        // Changes at the same place keep the order of the records.
        var order: Array!{u32}
        for i in .edits.count
        {
            var place = order.count
            while place > 0 and .edits[order[place - 1]].first > .edits[i].first
            {
                place -= 1
            }

            order.insertAt(place, cast(u32, i))
        }

        var result: Array!{u8}
        var done = 0_u64
        for index in order
        {
            let edit = ref .edits[index]
            if edit.last > bytes.count or edit.first > edit.last
            {
                return "an edit reaches past the end of the file"
            }

            if edit.first < done
            {
                return "two edits overlap"
            }

            result.add(bytes.toSlice()[done until edit.first])
            result.add(cast([..] const u8, edit.text.toString()))
            done = edit.last
        }

        result.add(bytes.toSlice()[done until bytes.count])
        deref bytes = #move result
        return {}
    }
}

internal
{
    // Returns the digest that an `edit` record gives of a source.
    func digestOf(bytes: [..] const u8)->String
    {
        const Digits = "0123456789abcdef"
        let digest = Hash.Sha256.compute(bytes)
        var result: #returntype
        for i in 16_u32
        {
            result.append(Digits[digest[i / 8] >> (28 - i % 8 * 4) & 15])
        }

        return result
    }

    // Applies the changes that a saved output describes to the files that they name.
    //
    // Nothing is written when one of the files is not the one that the compiler read.
    struct Fixer
    {
        #[Swag.View]
        options: *const Options
        #[Swag.View]
        writer:  *RecordWriter
    }

    impl Fixer
    {
        mtd run()->s32
        {
            let options = .options
            let output  = catch File.readAllText(absolutePath(options.directory, options.editsFile))
            {
                return .refuse(options.editsFile, "the file cannot be read")
            }

            var changes: EditSet
            changes.read(output, options.directory)
            if changes.files.isEmpty()
            {
                let because = changes.left ? "it holds no edit record that can be applied" : "it holds no edit record"
                return .refuse(options.editsFile, because, "save the compiler output that reports 'edit' lines")
            }

            var texts: Array!{Array!{u8}}
            for ref file in changes.files
            {
                let shown = displayPath(options.directory, file.path)
                var bytes = catch File.readAllBytes(file.path)
                {
                    return .refuse(shown, "the file cannot be read")
                }

                let because = file.applyTo(ref bytes)
                if because.length
                {
                    return .refuse(shown, because, "run the compiler again to get current edits")
                }

                texts.add(#move bytes)
            }

            var text = String.from(options.isDryRun ? "Would apply:\n" : "Applied:\n")
            for ref file, i in changes.files
            {
                let shown = displayPath(options.directory, file.path)
                if not options.isDryRun
                {
                    catch File.writeAllBytes(file.path, texts[i].toSlice())
                    {
                        return .refuse(shown, "the file cannot be written")
                    }
                }

                appendField(ref text, shown, countText(file.edits.count, "edit"))
            }

            if changes.left
            {
                appendField(ref text, "Left out", Format.toString("%, whose text is not printable ASCII", countText(changes.left, "edit")))
            }

            if not options.isSilent
            {
                .writer.write(text)
            }

            return ExitCode.Success
        }

        private mtd refuse(path, because: string, help = "")->s32
        {
            .writer.error("cmd_err_invalid_file", Format.toString("cannot use file '%': %", path, because), "", help)
            return ExitCode.CommandError
        }
    }
}

// Reads a line `<path>:<line>:<column>-<end>: edit: replace bytes <first>-<last> of source <digest> with '<text>'`, and
// returns whether it is one.
private func readRecord(line: string, path, digest: *String, edit: *SourceEdit)->bool
{
    const Mark      = ": edit: replace bytes "
    const DigestLen = 16
    let bytes = cast([..] const u8, line)
    let mark  = Utf8.indexOf(bytes, Mark)
    if mark == Swag.U64.Max
    {
        return false
    }

    var place = mark + Mark.count
    if not readNumber(line, ref place, ref edit.first) or
       not accept(line, ref place, "-") or
       not readNumber(line, ref place, ref edit.last) or
       not accept(line, ref place, " of source ") or
       line.count - place < DigestLen
    {
        return false
    }

    deref digest = line[place until place + DigestLen]
    place        += DigestLen
    if not accept(line, ref place, " with '") or line.count == place or line[line.count - 1] != '\''
    {
        return false
    }

    // The path itself can hold `:`, as after the letter of a drive.
    var name = line[until mark]
    for _ in 2
    {
        let colon = Utf8.lastIndexOf(cast([..] const u8, name), ":")
        if colon == Swag.U64.Max
        {
            return false
        }

        name = name[until colon]
    }

    deref path = name
    edit.text  = line[place until line.count - 1]
    return name.count != 0 and edit.first <= edit.last
}

private func accept(line: string, place: *u64, text: string)->bool
{
    if not Utf8.startsWith(cast([..] const u8, line[deref place to]), text)
    {
        return false
    }

    deref place += text.count
    return true
}

private func readNumber(line: string, place, value: *u64)->bool
{
    let first = deref place
    deref value = 0
    while deref place < line.count and
          line[deref place] >= '0' and
          line[deref place] <= '9' and
          deref value < Swag.U32.Max
    {
        deref value = deref value * 10 + (line[deref place] - '0'_u8)
        deref place += 1
    }

    return deref place != first
}
