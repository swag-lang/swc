#global internal
#global namespace Pe

using Core

// American English, whose texts Windows shows to everyone when there are no others.
private const Language = 0x0409_u32
private const Unicode  = 0x04B0_u32

private enum ResourceKind: u32
{
    Icon      = 3
    IconGroup = 14
    Version   = 16
    Manifest  = 24
}

private struct Resource
{
    kind:  ResourceKind
    id:    u32
    bytes: Array!{u8}
}

// Asks for the rights of the user, and for the real pixels of each screen: without it, Windows stretches the
// windows. The start of the process is the only time when nothing else can choose first.
private const ManifestText = """
    <?xml version='1.0' encoding='UTF-8' standalone='yes'?>
    <assembly xmlns='urn:schemas-microsoft-com:asm.v1' manifestVersion='1.0'>
      <trustInfo xmlns='urn:schemas-microsoft-com:asm.v3'>
        <security>
          <requestedPrivileges>
            <requestedExecutionLevel level='asInvoker' uiAccess='false' />
          </requestedPrivileges>
        </security>
      </trustInfo>
      <application xmlns='urn:schemas-microsoft-com:asm.v3'>
        <windowsSettings>
          <dpiAwareness xmlns='http://schemas.microsoft.com/SMI/2016/WindowsSettings'>PerMonitorV2</dpiAwareness>
          <dpiAware xmlns='http://schemas.microsoft.com/SMI/2005/WindowsSettings'>true</dpiAware>
        </windowsSettings>
      </application>
    </assembly>
    """

// Returns the content of `.rsrc`, which goes at the distance `address` from the start of the file.
//
// The icon must have no fault, according to [[faultOfIcon]].
func buildResources(source: *const NativeResources, address: u64)->Array!{u8}
{
    var list: Array!{Resource}
    addIcons(ref list, source.icon)
    if source.hasVersion()
    {
        list.add(Resource{.Version, 1, versionBytes(source)})
    }

    var manifest: Array!{u8}
    manifest.add(cast([..] const u8, Latin1.trim(ManifestText)))     // Nothing can come before its first line
    list.add(Resource{.Manifest, 1, #move manifest})
    return writeTree(ref list, address)
}

////////////////////////////////////////////////////////////////////////////////////////////////
// Icons

private const IconHeaderSize = 6_u64
private const IconEntrySize  = 16_u64

// Returns why an `.ico` file cannot be used, or nothing.
func faultOfIcon(bytes: [..] const u8)->string
{
    if bytes.count < IconHeaderSize
    {
        return "ICO header is truncated"
    }

    let count = cast(u64, half(bytes, 4))
    if half(bytes, 0) != 0 or half(bytes, 2) != 1
    {
        return "file is not a Windows icon"
    }

    if count == 0
    {
        return "icon contains no images"
    }

    if bytes.count < IconHeaderSize + count * IconEntrySize
    {
        return "ICO directory is truncated"
    }

    for i in count
    {
        let entry = IconHeaderSize + i * IconEntrySize
        if cast(u64, word(bytes, entry + 12)) + word(bytes, entry + 8) > bytes.count
        {
            return "ICO image data is out of bounds"
        }
    }

    return ""
}

private func half(bytes: [..] const u8, at: u64)->u16 => Math.readLittleEndian!{u16}(bytes, at)

private func word(bytes: [..] const u8, at: u64)->u32 => Math.readLittleEndian!{u32}(bytes, at)

// Adds each image of an icon, then their list, where a number replaces the place in the file.
private func addIcons(list: *Array!{Resource}, icon: [..] const u8)
{
    if icon.count == 0
    {
        return
    }

    var group: Array!{u8}
    group.add(icon[until IconHeaderSize])
    for i in cast(u64, half(icon, 4))
    {
        let entry = IconHeaderSize + i * IconEntrySize
        let start = cast(u64, word(icon, entry + 12))
        let id    = cast(u32, i + 1)
        var image: Array!{u8}
        image.add(icon[start until start + word(icon, entry + 8)])
        list.add(Resource{.Icon, id, #move image})
        group.add(icon[entry until entry + 12])
        group.addLittleEndian(cast(u16, id))
    }

    list.add(Resource{.IconGroup, 1, #move group})
}

////////////////////////////////////////////////////////////////////////////////////////////////
// Version

// Writes a block of a version: its size, that of its value, whether it is a text, its name, then its content.
private struct VersionWriter
{
    bytes: Array!{u8}
}

private impl VersionWriter
{
    mtd align()
    {
        while .bytes.count & 3
        {
            .bytes.add(0_u8)
        }
    }

    mtd text(value: string)
    {
        for unit in Utf16.fromUtf8(cast([..] const u8, value))
        {
            .bytes.addLittleEndian(unit)
        }

        .bytes.addLittleEndian(0_u16)
    }

    mtd open(name: string, valueSize: u16, isText: bool)->u64
    {
        .align()
        let start = .bytes.count
        .bytes.addLittleEndian(0_u16)
        .bytes.addLittleEndian(valueSize)
        .bytes.addLittleEndian(isText ? 1_u16 : 0_u16)
        .text(name)
        .align()
        return start
    }

    mtd close(start: u64)
    {
        Math.writeLittleEndian(.bytes.storage() + start, cast(u16, .bytes.count - start))
    }

    mtd item(name, value: string)
    {
        if value.count
        {
            let units = Utf16.fromUtf8(cast([..] const u8, value)).count + 1
            let start = .open(name, cast(u16, units), true)
            .text(value)
            .close(start)
        }
    }
}

private func versionBytes(source: *const NativeResources)->Array!{u8}
{
    const FixedSize = 52_u16
    const Signature = 0xFEEF_04BD_u32

    let major  = Math.min(source.version, 0xFFFF)
    let minor  = Math.min(source.revision, 0xFFFF)
    let build  = Math.min(source.build, 0xFFFF)
    let number = Format.toString("%.%.%.0", major, minor, build)
    let name   = source.name.count ? source.name : Path.fileNameWithoutExtension(source.fileName) orelse ""

    var writer: VersionWriter
    let root = writer.open("VS_VERSION_INFO", FixedSize, false)
    writer.bytes.addLittleEndian(Signature)
    writer.bytes.addLittleEndian(0x1_0000_u32)
    for 2
    {
        // The version of the file, then that of the product.
        writer.bytes.addLittleEndian(major << 16 | minor)
        writer.bytes.addLittleEndian(build << 16)
    }

    for value in [0x3F_u32, 0, 0x4_0004, 1, 0, 0, 0]
    {
        // The flags in use and their values, Windows on 32 bits or more, a program, then no date.
        writer.bytes.addLittleEndian(value)
    }

    let texts = writer.open("StringFileInfo", 0, true)
    let table = writer.open("040904b0", 0, true)
    writer.item("CompanyName", source.company)
    writer.item("FileDescription", source.description.count ? source.description : name)
    writer.item("FileVersion", number)
    writer.item("InternalName", name)
    writer.item("LegalCopyright", source.copyright)
    writer.item("OriginalFilename", source.fileName)
    writer.item("ProductName", name)
    writer.item("ProductVersion", number)
    writer.close(table)
    writer.close(texts)

    let variables   = writer.open("VarFileInfo", 0, true)
    let translation = writer.open("Translation", 4, false)
    writer.bytes.addLittleEndian(Unicode << 16 | Language)
    writer.close(translation)
    writer.close(variables)
    writer.close(root)
    return #move writer.bytes
}

////////////////////////////////////////////////////////////////////////////////////////////////
// Tree

// Writes the directories, which lead to a resource by its kind, its number, then its language. The resources are
// in the order of these.
private func writeTree(list: *const Array!{Resource}, address: u64)->Array!{u8}
{
    const HeaderSize  = 16_u64
    const EntrySize   = 8_u64
    const IsDirectory = 0x8000_0000_u32

    func addHeader(bytes: *Array!{u8}, count: u64)
    {
        // No date, no version and no name.
        bytes.addLittleEndian(0_u64)
        bytes.addLittleEndian(0_u32)
        bytes.addLittleEndian(0_u16)
        bytes.addLittleEndian(cast(u16, count))
    }

    var kinds = 0_u64
    for ref item, i in deref list
    {
        kinds += i == 0 or list[i - 1].kind != item.kind ? 1 : 0
    }

    // One directory for the kinds, one for the numbers of each kind, then one for the language of each resource,
    // and one description for each.
    let count     = list.count
    let numbers   = HeaderSize + kinds * EntrySize
    let languages = numbers + kinds * HeaderSize + count * EntrySize
    let items     = languages + count * (HeaderSize + EntrySize)
    var bytes: #returntype
    addHeader(ref bytes, kinds)
    var place = numbers
    for ref item, i in deref list where i == 0 or list[i - 1].kind != item.kind
    {
        bytes.addLittleEndian(cast(u32, item.kind))
        bytes.addLittleEndian(cast(u32, place) | IsDirectory)
        place += HeaderSize
        for ref other in deref list where other.kind == item.kind
        {
            place += EntrySize
        }
    }

    for ref item, i in deref list
    {
        if i == 0 or list[i - 1].kind != item.kind
        {
            var size = 0_u64
            for ref other in deref list where other.kind == item.kind
            {
                size += 1
            }

            addHeader(ref bytes, size)
        }

        bytes.addLittleEndian(item.id)
        bytes.addLittleEndian(cast(u32, languages + i * (HeaderSize + EntrySize)) | IsDirectory)
    }

    for i in count
    {
        addHeader(ref bytes, 1)
        bytes.addLittleEndian(Language)
        bytes.addLittleEndian(cast(u32, items + i * 16))
    }

    var next = items + count * 16
    for ref item in deref list
    {
        bytes.addLittleEndian(cast(u32, address + next))
        bytes.addLittleEndian(cast(u32, item.bytes.count))
        bytes.addLittleEndian(0_u64)
        next += (item.bytes.count + 7) & ~7_u64
    }

    for ref item in deref list
    {
        bytes.add(item.bytes.toSlice())
        while bytes.count & 7
        {
            bytes.add(0_u8)
        }
    }

    return bytes
}
