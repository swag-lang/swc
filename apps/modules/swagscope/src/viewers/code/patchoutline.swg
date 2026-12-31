#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Code

using Core, Gui

private const OutlineByteLimit = 8 * 1024 * 1024_u64
private const OutlineRowLimit  = 4096_u64
private const GitHeader        = "diff --git "
private const NoIndexHeader    = "diff --no-index "

// Unified headers optionally follow the name with a tab and timestamp.
private func patchPath(source: string, git: bool)->string
{
    let tab  = Utf8.indexOf(source, '\t'_rune)
    let name = tab == Swag.U64.Max ? source : source[until tab]
    return git and (Utf8.startsWith(name, "a/") or Utf8.startsWith(name, "b/")) ? name[2 to] : name
}

func patchOutlineHeadings(source: string)->Array!{DocumentHeading} fail
{
    var headings: #returntype
    let hasBom           = source.count >= 3 and source[0] == 0xEF and source[1] == 0xBB and source[2] == 0xBF
    var offset           = hasBom ? 3_u64 : 0_u64
    var file             = Swag.U64.Max
    var previousOld      = Swag.U64.Max
    var oldPath:  string = ""
    var oldLines: u32
    var newLines: u32
    var git:      bool
    while offset < source.count and headings.count <= OutlineRowLimit
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let first = offset
        let end   = Math.min(Utf8.indexOf(source, '\n'_rune, first), source.count)
        offset = end < source.count ? end + 1 : end
        let past = end > first and source[end - 1] == '\r'_u8 ? end - 1 : end
        if past == first
        {
            previousOld = Swag.U64.Max
            continue
        }

        let line     = source[first until past]
        let gitStart = Utf8.startsWith(line, GitHeader) or Utf8.startsWith(line, NoIndexHeader)
        if gitStart
        {
            let prefix = Utf8.startsWith(line, GitHeader) ? GitHeader : NoIndexHeader
            git         = true
            oldLines    = 0
            newLines    = 0
            previousOld = Swag.U64.Max
            file        = headings.count
            headings.add({title: safeMediaText(line[prefix.count to]), level: 1, sourceOffset: first})
            continue
        }

        if oldLines or newLines
        {
            let mark = line[0]
            if mark == '-'_u8 and oldLines
            {
                oldLines -= 1
                continue
            }

            if mark == '+'_u8 and newLines
            {
                newLines -= 1
                continue
            }

            if mark == ' '_u8 and oldLines and newLines
            {
                oldLines -= 1
                newLines -= 1
                continue
            }

            if Utf8.startsWith(line, "\\ No newline at end of file")
            {
                continue
            }

            oldLines = 0
            newLines = 0
        }

        if Utf8.startsWith(line, "--- ")
        {
            previousOld = first
            oldPath     = patchPath(line[4 to], git)
            continue
        }

        if previousOld != Swag.U64.Max and Utf8.startsWith(line, "+++ ")
        {
            let nextPath = patchPath(line[4 to], git)
            let path     = nextPath == "/dev/null" ? oldPath : nextPath
            if git
            {
                headings[file].title = safeMediaText(path)
            }
            else
            {
                file = headings.count
                headings.add({title: safeMediaText(path), level: 1, sourceOffset: previousOld})
            }
        }

        previousOld = Swag.U64.Max

        if file == Swag.U64.Max
        {
            continue
        }

        if git and (Utf8.startsWith(line, "rename to ") or Utf8.startsWith(line, "copy to "))
        {
            let prefix = Utf8.startsWith(line, "rename to ") ? "rename to " : "copy to "
            headings[file].title = safeMediaText(line[prefix.count to])
            continue
        }

        let hunk = patchHunk(line)
        if hunk.valid
        {
            headings.add({title: safeMediaText(line), level: 2, sourceOffset: first})
            oldLines = hunk.oldLines
            newLines = hunk.newLines
        }
    }

    if headings.count > OutlineRowLimit
    {
        fail Errors.UnsupportedFormatError{texts().err_PatchOutlineLimit}
    }

    return headings
}

func loadPatchOutline(fileName: string)->Array!{DocumentHeading} fail
{
    var file    = try File.openReadRegular(fileName)
    let version = try file.version()
    let size    = version.size()
    if size > OutlineByteLimit
    {
        fail Errors.UnsupportedFormatError{texts().err_PatchOutlineLimit}
    }

    var bytes: Array!{u8}
    bytes.resize(size)
    if size and not try file.readExactAt(0, bytes.toSlice()) or not version.sameVersion(try file.version())
    {
        fail Errors.InvalidFormatError{texts().ui_PatchOutlineChanged}
    }

    let source = bytes.toSlice()
    if not Utf8.isValid(source) or Slice.contains(source, 0_u8)
    {
        fail Errors.UnsupportedFormatError{texts().err_PatchOutlineEncoding}
    }

    return try patchOutlineHeadings(cast(string, source))
}
