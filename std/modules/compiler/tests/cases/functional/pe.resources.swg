#global private
#global #[Swag.StrictSafety]

using Core

const HeaderSize = 6_u64
const EntrySize  = 16_u64

// Builds an `.ico` file with images of three and five bytes.
func buildIcon()->Array!{u8}
{
    var icon: Array!{u8}
    icon.addLittleEndian(0_u16)
    icon.addLittleEndian(1_u16)
    icon.addLittleEndian(2_u16)
    var place = cast(u32, HeaderSize + 2 * EntrySize)
    for size in [3_u32, 5]
    {
        icon.addLittleEndian(0x1010_u32)
        icon.addLittleEndian(0x20_0001_u32)
        icon.addLittleEndian(size)
        icon.addLittleEndian(place)
        place += size
    }

    icon.add([1_u8, 2, 3, 4, 5, 6, 7, 8])
    return icon
}

func buildSample(resources: NativeResources)->Array!{u8} fail
{
    var module: IrModule
    let b = IrWriter.start(ref module, "main", .Void)
    b.retVoid()
    return try buildNative(ref module, {output: .Executable, format: .Pe, entry: 0, resources: resources})
}

// Follows the kind, the number, then the only language of a resource. Returns no byte when it is not there.
func findResource(file: *const PeReader, kind, id: u32)->[..] const u8
{
    let start = file.offsetOf(file.directory(2).address)
    var place = start
    for key in [kind, id, 0x0409_u32]
    {
        let count = file.read!{u16}(place + 14)
        var next  = 0_u64
        for i in count
        {
            let entry = place + 16 + i * 8_u64
            if file.read!{u32}(entry) == key
            {
                next = start + (file.read!{u32}(entry + 4) & 0x7FFF_FFFF)
            }
        }

        if next == 0
        {
            return []
        }

        place = next
    }

    let from = file.offsetOf(file.read!{u32}(place))
    return file.bytes[from until from + file.read!{u32}(place + 4)]
}

func containsText(bytes: [..] const u8, text: string)->bool
{
    let units = Utf16.fromUtf8(cast([..] const u8, text))
    var found: bool
    #[Swag.Trusted("Utf16 owns units.count u16 values at storage, and the byte slice covers exactly those values")]
    {
        found = Utf8.contains(bytes, Swag.makeSlice(cast([*] const u8, units.storage()), units.count * 2))
    }
    return found
}

// Windows finds the images, their list with a number in place of each offset, the texts and the manifest.
#test
{
    let icon  = buildIcon()
    let bytes = expect buildSample({icon: icon.toSlice(), name: "Été", company: "Swag", fileName: "a.exe", version: 1, revision: 2, build: 3})
    let file  = PeReader.openImage(bytes.toSlice())
    Swag.require(findResource(ref file, 3, 1) == [1_u8, 2, 3] and findResource(ref file, 3, 2) == [4_u8, 5, 6, 7, 8])

    let group = findResource(ref file, 14, 1)
    Swag.require(group.count == 6 + 2 * 14 and group[18] == 1 and group[32] == 2)

    let version = findResource(ref file, 16, 1)
    Swag.require(Math.readLittleEndian!{u16}(version, 0) == version.count and Math.readLittleEndian!{u32}(version, 40) == 0xFEEF_04BD)
    Swag.require(Math.readLittleEndian!{u32}(version, 48) == 0x1_0002 and Math.readLittleEndian!{u32}(version, 52) == 0x3_0000)
    for text in ["Été", "Swag", "a.exe", "1.2.3.0"]
    {
        Swag.require(containsText(version, text), text)
    }

    // An XML declaration is only accepted at the very start.
    let manifest = cast(string, findResource(ref file, 24, 1))
    Swag.require(manifest.count > 6 and
                 manifest[until 6] == "<?xml " and
                 Utf8.contains(cast([..] const u8, manifest), "PerMonitorV2"))
}

// A program without a description only has the manifest.
#test
{
    let bytes = expect buildSample({fileName: "a.exe"})
    let file  = PeReader.openImage(bytes.toSlice())
    Swag.require(findResource(ref file, 24, 1).count > 0 and
                 findResource(ref file, 16, 1).count == 0 and
                 findResource(ref file, 14, 1).count == 0)
}

// An icon with a mistake is refused, whatever its place.
#test
{
    func require(icon: [..] const u8, message: string)
    {
        discard catch buildSample({icon: icon}) as e
        {
            let refusal = expect cast(Errors.BadParameterError, e)
            let found   = refusal.message orelse ""
            requirePart(found, message)
            return
        }

        Swag.panic(message, #curlocation)
    }

    var icon = buildIcon()
    require(icon[until 5], "ICO header is truncated")
    require(icon[until 30], "ICO directory is truncated")
    require(icon[until icon.count - 1], "ICO image data is out of bounds")
    icon[4] = 0
    require(icon.toSlice(), "icon contains no images")
    icon[2] = 2
    require(icon.toSlice(), "file is not a Windows icon")
}
