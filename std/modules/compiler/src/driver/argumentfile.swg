#global #[Swag.StrictSafety]
#global internal
#global namespace Driver

using Core

// Replaces each argument `@path` by those that the file holds, and returns false after an error.
//
// Blanks separate the arguments of a file, and quotes keep them inside one. A file can name another one, from its own
// directory.
func expandArguments(arguments: [..] const string, directory: string, result: *Array!{String}, writer: *RecordWriter)->bool
    where ends result.buffer
    where result.buffer apart from arguments
{
    var reader = ArgumentFiles{result: result, writer: writer, root: directory}
    for argument in arguments
    {
        if not reader.add(argument, directory)
        {
            return false
        }
    }

    return true
}

private struct ArgumentFiles
{
    #[Swag.View]
    result: *Array!{String}
    #[Swag.View]
    writer: *RecordWriter
    root:   string             // Directory that the shown paths start from
    open:   Array!{String}     // Files that are being read, each one named by the one before
}

private impl ArgumentFiles
{
    mtd add(argument, directory: string)->bool
        where ends .result.buffer
        where ends .open
    {
        if argument.count < 2 or argument[0] != '@'
        {
            .result.add(argument)
            return true
        }

        let path = absolutePath(directory, argument[1 to])
        if Slice.findLinear(.open.toSlice(), path) != Swag.U64.Max
        {
            return .refuse("cmd_err_rsp_file_cycle", path, "response file '%' includes itself directly or through another response file", "remove an inclusion in the cycle")
        }

        let text = catch File.readAllText(path)
        {
            let shown = displayPath(.root, path)
            .writer.error("cmd_err_rsp_file_failed", Format.toString("cannot read response file '%': %", shown, File.exists(path) ? "the file cannot be read" : "path does not exist"))
            return false
        }

        var parts: Array!{String}
        if not splitArguments(text, ref parts)
        {
            return .refuse("cmd_err_rsp_file_unterminated", path, "quoted argument in response file '%' has no closing quote", "close it with the same quote character")
        }

        .open.add(path)
        for ref part in parts
        {
            if not .add(part.toString(), Path.directoryName(path) orelse "")
            {
                return false
            }
        }

        .open.removeBack()
        return true
    }

    mtd refuse(id, path, message, help: string)->bool
    {
        .writer.error(id, Format.toString(message, displayPath(.root, path)), "", help)
        return false
    }
}

// Splits a text at its blanks outside quotes, and returns false when a quote is not closed.
private func splitArguments(text: string, result: *Array!{String})->bool
    where ends result.buffer
{
    var part:   String
    var quote:  u8
    var isOpen: bool
    for c in text
    {
        if quote != 0
        {
            if c == quote
            {
                quote = 0
            }
            else
            {
                part.append(c)
            }
        }
        else if c == '"' or c == '\''
        {
            quote  = c
            isOpen = true
        }
        else if c != ' ' and (c < '\t' or c > '\r')
        {
            part.append(c)
            isOpen = true
        }
        else if isOpen
        {
            result.add(part)
            part.clear()
            isOpen = false
        }
    }

    if isOpen and quote == 0
    {
        result.add(part)
    }

    return quote == 0
}
