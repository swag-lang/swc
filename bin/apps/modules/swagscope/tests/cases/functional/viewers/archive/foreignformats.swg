#global private

using Core, Gui, Gui.Testing, Viewers

const CsvText = "id,reading\n1,20.5\n2,21.0\n3,19.75\n\n"

// Loads one member and returns its bytes as text, or fails the test.
func memberText(fileName, member: string)->String
{
    let archive = expect Archive.Zip.load(fileName)
    let entry   = unwrap archive.tryFindEntry(member)
    let bytes   = expect Archive.Zip.loadEntry(fileName, entry)
    return String.from(cast(string, bytes.toSlice()))
}

// Every format exposes the same field kit with the same member sizes.
func requireFieldKit(fileName: string)
{
    let archive = expect Archive.Zip.load(fileName)
    var files   = 0
    for entry in archive.entries where not entry.isDirectory and entry.path != "data/big.txt"
    {
        files += 1
    }

    Swag.require(files == 3)
    Swag.require(archive.tryFindEntry("data/observations.csv")!.uncompressedSize == 45)
    Swag.require(archive.tryFindEntry("notes/README.txt")!.uncompressedSize == 29)
    Swag.require(archive.tryFindEntry("src/sensor.cpp")!.uncompressedSize == 28)
    Swag.require(Utf8.startsWith(memberText(fileName, "notes/README.txt").toString(), "Field kit notes"))
    Swag.require(Utf8.startsWith(memberText(fileName, "src/sensor.cpp").toString(), "int sensor()"))
}

#test
{
    requireFieldKit(scopeTestFixturePath("bz2/field-kit.tar.bz2"))
    requireFieldKit(scopeTestFixturePath("xz/field-kit.tar.xz"))
}

// A bare bzip2 or xz file shows its one decoded payload under the stem of its name.
#test
{
    for fileName, index in ["bz2/field-notes.txt.bz2", "xz/field-notes.txt.xz"]
    {
        let path    = scopeTestFixturePath(fileName)
        let archive = expect Archive.Zip.load(path)
        Swag.require(archive.entries.count == 1 and archive.entries[0].path == "field-notes.txt")
        Swag.require(memberText(path, "field-notes.txt").toString() == "Plain text compressed on its own.\n")
        Swag.require(archive.entries[0].codec == index + 1)
    }
}

// 7z reads encoded headers and decodes copy, LZMA2, deflate and bzip2 folders.
#test
{
    for name in ["7z/field-kit.7z", "7z/field-kit-copy.7z", "7z/field-kit-deflate.7z", "7z/field-kit-bzip2.7z"]
    {
        requireFieldKit(scopeTestFixturePath(name))
    }
}

// A BCJ filter chain is listed but its members report an unsupported method.
#test
{
    let path    = scopeTestFixturePath("7z/field-kit-bcj.7z")
    let archive = expect Archive.Zip.load(path)
    Swag.require(archive.entries.count == 3)
    var failure: Swag.Error
    discard catch Archive.Zip.loadEntry(path, unwrap archive.tryFindEntry("notes/README.txt")) into failure
    Swag.require(failure.value() != null)
}

// ISO 9660 uses the Joliet names and strips version suffixes from the plain ones.
#test
{
    let path = scopeTestFixturePath("iso/field-kit.iso")
    requireFieldKit(path)
    let archive = expect Archive.Zip.load(path)
    Swag.require(archive.tryFindEntry("data")!.isDirectory)
    Swag.require(archive.tryFindEntry("data/observations.csv")!.modified.year == 2026)
}

// CAB stores or inflates its folders, carrying the deflate window across blocks.
#test
{
    requireFieldKit(scopeTestFixturePath("cab/field-kit.cab"))
    let path = scopeTestFixturePath("cab/field-kit-mszip.cab")
    requireFieldKit(path)
    let big = memberText(path, "data/big.txt")
    Swag.require(big.count == 90000 and Utf8.startsWith(big.toString(), "The quick brown fox"))
}

// RAR5 and RAR4 list their members and extract the stored ones.
#test
{
    requireFieldKit(scopeTestFixturePath("rar/field-kit.rar"))
    requireFieldKit(scopeTestFixturePath("rar/field-kit-v4.rar"))
}

// A compressed RAR member is listed, but extraction says the method is unsupported.
#test
{
    let path    = scopeTestFixturePath("rar/field-kit-packed.rar")
    let archive = expect Archive.Zip.load(path)
    Swag.require(archive.entries.count == 3)
    Swag.require(Utf8.startsWith(memberText(path, "src/sensor.cpp").toString(), "int sensor()"))
    var failure: Swag.Error
    discard catch Archive.Zip.loadEntry(path, unwrap archive.tryFindEntry("notes/README.txt")) into failure
    Swag.require(failure.value() != null)
}

// The registry picks the archive viewer for every new container suffix.
#test
{
    let registry = createViewerPluginRegistry()
    for name in ["a.7z", "a.rar", "a.cab", "a.iso", "a.tar.bz2", "a.tbz2", "a.tar.xz", "a.txz"]
    {
        let choices = registry.choices(name)
        Swag.require(choices.count and choices[0].key == "archive")
    }
}
