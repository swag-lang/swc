#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows

using Core, Win32

internal const InstalledFallbackFamilies: [4] string = ["Segoe UI", "Segoe UI Symbol", "Cambria Math", "Segoe UI Emoji"]

private const RegistryFontsKey       = "Software\\Microsoft\\Windows NT\\CurrentVersion\\Fonts"
private const RegistrySubstitutesKey = "Software\\Microsoft\\Windows NT\\CurrentVersion\\FontSubstitutes"

// The longest name a registry value can have with its terminator, and the longest font path read, in UTF-16.
private const RegistryNameCapacity = 16384_u32
private const RegistryPathCapacity = 4096_u32

private func openRegistryKey(root: HKEY, path: string)->HKEY
{
    var result: HKEY
    let key = Utf16.toZeroTerminated(path)
    var status: LSTATUS
    #[Swag.Trusted("The system reads a text that ends with a zero, writes one handle, and keeps no address")]
    {
        status = RegOpenKeyExW(root, key.buffer, 0, KEY_READ, ref result)
    }

    if status != ERROR_SUCCESS
    {
        return null
    }

    return result
}

// Appends the font files one registry key declares. A value is named after the faces of its file, as in
// `Cambria & Cambria Math (TrueType)`, and holds a path, relative to the font directory of the machine.
private func addRegistryFontFiles(files: *Array!{InstalledFontFile}, root: HKEY, fontDirectory: string)
{
    let key = openRegistryKey(root, RegistryFontsKey)
    if not key
    {
        return
    }

    defer
    {
        #[Swag.Trusted("The key was opened above, and nothing else closes it")]
        {
            RegCloseKey(key)
        }
    }
    var name, text: Array!{u16}
    name.resize(RegistryNameCapacity)
    text.resize(RegistryPathCapacity)
    var index = 0_u32
    for
    {
        var nameCount: DWORD = RegistryNameCapacity
        var textSize:  DWORD = RegistryPathCapacity * #sizeof(u16)
        var kind:      DWORD
        var status: LSTATUS
        #[Swag.Trusted("The system writes at most 'nameCount' units of name and 'textSize' bytes of data, which the two arrays have")]
        {
            status = RegEnumValueW(key, index, name.buffer, ref nameCount, null, ref kind, cast(maybe *BYTE, text.buffer), ref textSize)
        }
        index += 1
        if status == ERROR_MORE_DATA
        {
            continue
        }

        if status != ERROR_SUCCESS
        {
            break
        }

        let units = text.toSlice()[until textSize / #sizeof(u16)]
        let path  = Utf8.fromUtf16(units[until Utf16.lengthUntilZero(units)])
        if kind == REG_SZ and isFontCatalogFile(path.toString())
        {
            let title = Utf8.fromUtf16(name.toSlice()[until nameCount])
            addInstalledFontFile(files, title.toString(), path.toString(), fontDirectory)
        }
    }
}

// Adds one declared file, or its title to the file when several values declare the same path.
internal func addInstalledFontFile(files: *Array!{InstalledFontFile}, title, path, fontDirectory: string)
    where ends files
{
    // The suffix names a format, and `@` marks the vertical alias of a face.
    var names  = title
    let suffix = Utf8.lastIndexOf(names, " (")
    if suffix != Swag.U64.Max
    {
        names = names[until suffix]
    }

    if names.count and names[0] == '@'
    {
        names = names[1 to]
    }

    let absolute = Path.isRooted(path) ? String.from(path) : Path.combine(fontDirectory, path)
    for ref file in deref files
    {
        if file.path.count != absolute.count or not Path.equals(file.path.toString(), absolute.toString())
        {
            continue
        }

        if not installedTitleMayName(file.title.toString(), names)
        {
            file.title += " & "
            file.title += names
        }

        return
    }

    files.add({path: absolute, title: String.from(names)})
}

// Lists the fonts Windows declares for the machine and for the user.
internal func installedFontFiles()->Array!{InstalledFontFile}
{
    var result: #returntype
    let fontDirectory = Env.realSpecialDirectory(.Font)
    addRegistryFontFiles(ref result, HKEY_LOCAL_MACHINE, fontDirectory.toString())
    addRegistryFontFiles(ref result, HKEY_CURRENT_USER, fontDirectory.toString())
    if result.isEmpty()
    {
        let files = catch fontFilesIn(fontDirectory.toString()) orelse {}
        for ref file in files
        {
            result.add({path: deref file})
        }
    }

    return result
}

// Returns the family Windows substitutes for a name, or an empty name.
internal func installedFontSubstitute(family: string)->String
{
    let key = openRegistryKey(HKEY_LOCAL_MACHINE, RegistrySubstitutesKey)
    if not key
    {
        return {}
    }

    defer
    {
        #[Swag.Trusted("The key was opened above, and nothing else closes it")]
        {
            RegCloseKey(key)
        }
    }
    let name        = Utf16.toZeroTerminated(family)
    var text: [256] u16
    var size: DWORD = #sizeof(#type [255] u16)
    var kind: DWORD
    var status: LSTATUS
    #[Swag.Trusted("The system writes at most 'size' bytes, which 'text' has, and keeps no address")]
    {
        status = RegQueryValueExW(key, name.buffer, null, ref kind, cast(*BYTE, ref text[0]), ref size)
    }

    if status != ERROR_SUCCESS or kind != REG_SZ
    {
        return {}
    }

    // A character set can follow the family, as in `Arial,238`.
    let substitute = Utf8.fromUtf16(text[until Utf16.lengthUntilZero(text)])
    let comma      = substitute.indexOf(',')
    return comma == Swag.U64.Max ? substitute : String.from(substitute.toString()[until comma])
}
