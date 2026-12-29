#global private

using Core

func fileOf(path, content: string)->Usd.PackageFile
{
    var result: #returntype
    result.path = path
    result.bytes.add(cast([..] const u8, content))
    return result
}

func samplePackage()->Array!{u8}
{
    return expect Usd.writePackage([fileOf("root.usda", "#usda 1.0\n"), fileOf("textures/wood.png", "not really a picture"), fileOf("empty.bin", "")])
}

func putU16(bytes: *Array!{u8}, position: u64, value: u16)
{
    bytes[position]     = cast(u8, value & 0xFF)
    bytes[position + 1] = cast(u8, value >> 8)
}

// Returns where the first central directory entry starts.
func directoryOf(bytes: Array!{u8})->u64
{
    for index in bytes.count - 4
        where bytes[index] == 'P' and
              bytes[index + 1] == 'K' and
              bytes[index + 2] == 1 and
              bytes[index + 3] == 2
    {
        return index
    }

    Swag.require(false)
    return 0
}

func isRefused(bytes: Array!{u8})->bool
{
    var isFailed = false
    discard catch Usd.Package.open(bytes.toSlice()) as error
    {
        Swag.require(Utf8.startsWith(Errors.message(error), "USD "))
        isFailed = true
    }

    return isFailed
}

// Files keep their order and content, and their data starts on 64 bytes.
#test
{
    let bytes = samplePackage()
    Swag.require(Usd.isPackage(bytes.toSlice()))

    let package = expect Usd.Package.open(bytes.toSlice())
    Swag.require(package.entries.count == 3)
    Swag.require(package.defaultLayer() == "root.usda")
    for ref entry in package.entries
    {
        Swag.require(entry.offset % 64 == 0)
    }

    let picture = unwrap (expect package.read("textures/wood.png"))
    Swag.require(cast(string, picture) == "not really a picture")
    let empty = unwrap (expect package.read("empty.bin"))
    Swag.require(empty.count == 0)
    Swag.require((expect package.read("absent.png")) == null)
}

// What a USD package cannot have is refused: encryption, compression, a bad path or no file.
#test
{
    let bytes     = samplePackage()
    let directory = directoryOf(bytes)

    var encrypted = bytes
    putU16(ref encrypted, directory + 8, 1)
    Swag.require(isRefused(encrypted))

    var compressed = bytes
    putU16(ref compressed, directory + 10, 8)
    Swag.require(isRefused(compressed))

    var escaping = bytes
    escaping[directory + 46]     = '.'
    escaping[directory + 46 + 1] = '.'
    escaping[directory + 46 + 2] = '/'
    Swag.require(isRefused(escaping))

    var none: Array!{u8}
    Swag.require(isRefused(none))
}

// A file whose bytes changed no longer has its checksum.
#test
{
    var bytes  = samplePackage()
    let offset = (expect Usd.Package.open(bytes.toSlice())).entries[1].offset
    bytes[offset] ^= 1

    let package  = expect Usd.Package.open(bytes.toSlice())
    var isFailed = false
    discard catch package.read("textures/wood.png") as error
    {
        discard error
        isFailed = true
    }

    Swag.require(isFailed)
}

// A name cannot be written twice.
#test
{
    var isFailed = false
    discard catch Usd.writePackage([fileOf("a.usda", "1"), fileOf("a.usda", "2")]) as error
    {
        discard error
        isFailed = true
    }

    Swag.require(isFailed)
}

// Damaged packages fail or read, and never go out of bounds.
#test
{
    let bytes = samplePackage()
    for count in bytes.count
    {
        var cut: Array!{u8}
        cut.add(bytes.toSlice()[0 until count])
        Swag.require(isRefused(cut))
    }

    for index in bytes.count
    {
        for mask in [0x01_u8, 0x80, 0xFF]
        {
            var damaged = bytes
            damaged[index] ^= mask
            catch
            {
                let package = try Usd.Package.open(damaged.toSlice())
                for ref entry in package.entries
                {
                    discard try package.read(entry.path)
                }
            }
        }
    }
}

// Many files, written in parallel, keep their own content and checksum, and the first bad name of
// the list is the one reported.
#test
{
    var files: Array!{Usd.PackageFile}
    for index in 300
    {
        var file: Usd.PackageFile
        file.path = Format.toString("textures/file%.bin", index)
        for position in index * 37
        {
            file.bytes.add(cast(u8, (position * 31 + index) & 0xFF))
        }

        files.add(file)
    }

    let bytes   = expect Usd.writePackage(files.toSlice())
    let package = expect Usd.Package.open(bytes.toSlice())
    Swag.require(package.entries.count == files.count)
    for ref file, index in files
    {
        Swag.require(package.entries[index].offset % 64 == 0)
        Swag.require((unwrap (expect package.read(file.path))) == file.bytes.toSlice())
    }

    files[250].path = "../late.bin"
    files[20].path  = "../early.bin"
    var message: String
    discard catch Usd.writePackage(files.toSlice()) as error
    {
        message = Errors.message(error)
    }

    Swag.require(message.contains("early"))
}

// Composes the package holding `root` and `files`, within `maxValueBytes` of decoded values.
func composePackage(root: string, files: [..] const Usd.PackageFile, maxValueBytes: u64)->Usd.Composition fail
{
    var list: Array!{Usd.PackageFile}
    list.add(fileOf("root.usda", root))
    list.add(files)
    let bytes  = try Usd.writePackage(list.toSlice())
    var source = try Usd.PackageSource.open(bytes.toSlice())
    let layer  = try Usd.readLayer(cast([..] const u8, root), "root.usda")
    return try Usd.compose(layer, ref source, {maxValueBytes: maxValueBytes})
}

// Returns a layer of about `size` bytes, defining the prim `name`.
func bigLayer(name: string, size: u64)->Usd.PackageFile
{
    var text: String = Format.toString("#usda 1.0\ndef \"%\"\n{\n    custom string note = \"", name)
    for _ in size
    {
        text += "a"
    }

    text += "\"\n}\n"
    return fileOf(Format.toString("%.usda", name), text)
}

// The layers of a composed stage share one budget of decoded bytes: each one fits, the sum does not.
#test
{
    let root  = "#usda 1.0\n(\n    subLayers = [@A.usda@, @B.usda@]\n)\n"
    let files = [bigLayer("A", 100000), bigLayer("B", 100000)]
    discard expect composePackage(root, files, 1024 * 1024)

    var isLimit = false
    discard catch composePackage(root, files, 300000) as error
    {
        isLimit = error is Errors.OverflowError
    }

    Swag.require(isLimit)
}

// One file of a package named in several ways is one layer, read once.
#test
{
    let root  = "#usda 1.0\n(\n    subLayers = [@A.usda@, @./A.usda@, @x/A.usda@, @y/z/A.usda@]\n)\n"
    let stage = expect composePackage(root, [bigLayer("A", 100000)], 300000)
    Swag.require(stage.missing.isEmpty())
    Swag.require(stage.layer.findPrim("/A") != Usd.NoPrim)
}
