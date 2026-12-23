#global internal

using Core

// Returns the offset of each line of a text, by the rule of [[Compiler.SourceFile.locationOf]].
func indexLines(file: *const SourceFile)->Array!{u32}
{
    var result: #returntype
    let bytes = file.start()
    result.add(0)
    for i in file.count()
    {
        if bytes[i] == '\n' or (bytes[i] == '\r' and bytes[i + 1] != '\n')
        {
            result.add(cast(u32, i + 1))
        }
    }

    return result
}
