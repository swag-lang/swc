#global #[Swag.StrictSafety]
#global private

using Swag

const EmbeddedHello = [104_u8, 101, 108, 108, 111]
const EmbeddedOther = [111_u8, 107]

// Compressed embedded resources retain the ordinary owned-byte load contract.
#test
{
    var zlib: Compress.ZLib
    let compressed = expect zlib.compress(EmbeddedHello, .BestCompression)

    var bundle: Resources.Bundle
    bundle.addEmbeddedZlib("font.ttf", compressed.toSlice(), EmbeddedHello.count)

    Swag.require(bundle.has("font.ttf"))
    Swag.require(not bundle.isOverridden("font.ttf"))
    let bytes = expect bundle.load("font.ttf")
    Swag.require(Slice.equals(bytes.toSlice(), EmbeddedHello))
}

// Resources that share a compressed stream each load their own part of it.
#test
{
    var stream: Array!{u8}
    stream.add(EmbeddedHello)
    stream.add(EmbeddedOther)
    let compressed = Compress.Zstd.compress(stream.toSlice())

    var bundle: Resources.Bundle
    bundle.addEmbeddedZstd("hello.ttf", compressed.toSlice(), 0, EmbeddedHello.count)
    bundle.addEmbeddedZstd("other.ttf", compressed.toSlice(), EmbeddedHello.count, EmbeddedOther.count)
    bundle.addEmbeddedZstd("long.ttf", compressed.toSlice(), EmbeddedHello.count, EmbeddedOther.count + 1)
    Swag.require(Slice.equals((expect bundle.load("hello.ttf")).toSlice(), EmbeddedHello))
    Swag.require(Slice.equals((expect bundle.load("other.ttf")).toSlice(), EmbeddedOther))

    var failure: Swag.Error
    discard catch bundle.load("long.ttf") into failure
    Swag.require((unwrap failure.value()) is Errors.InvalidFormatError)
}

// Embedded-only resolution: a registered name always resolves, an unknown one fails.
#test
{
    var bundle: Resources.Bundle
    bundle.addEmbedded("lang/fr/app.tweak", EmbeddedHello)

    Swag.require(bundle.has("lang/fr/app.tweak"))
    Swag.require(not bundle.has("lang/de/app.tweak"))
    Swag.require(not bundle.isOverridden("lang/fr/app.tweak"))

    let bytes = expect bundle.load("lang/fr/app.tweak")
    Swag.require(bytes.count == 5)
    Swag.require(bytes[0] == 'h'_u8)

    var errOutcome: Swag.Error
    discard catch bundle.load("lang/de/app.tweak") into errOutcome
    let err = errOutcome.value()
    Swag.require(err != null)
    Swag.require((err is Errors.FileNotFoundError))
}

// Re-registering an embedded name replaces the previous bytes.
#test
{
    var bundle: Resources.Bundle
    var zlib:   Compress.ZLib
    let compressed = expect zlib.compress(EmbeddedHello, .BestCompression)
    bundle.addEmbeddedZlib("data.bin", compressed.toSlice(), EmbeddedHello.count)
    bundle.addEmbedded("data.bin", EmbeddedOther)

    let bytes = expect bundle.load("data.bin")
    Swag.require(bytes.count == 2)
    Swag.require(bytes[0] == 'o'_u8)
}

// A disk folder overrides embedded bytes, and a missing folder never matches.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_bundle_override")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)

    let sub = Path.combine(root.toString(), "lang")
    expect Directory.create(sub)
    discard expect File.writeAllBytes(Path.combine(sub.toString(), "fr.tweak"), [49_u8, 50, 51])

    var bundle: Resources.Bundle
    bundle.addFolder("missing_bundle_folder_that_does_not_exist")
    bundle.addFolder(root.toString())
    var zlib: Compress.ZLib
    let compressed = expect zlib.compress(EmbeddedHello, .BestCompression)
    bundle.addEmbeddedZlib("lang/fr.tweak", compressed.toSlice(), EmbeddedHello.count)

    Swag.require(bundle.isOverridden("lang/fr.tweak"))
    let bytes = expect bundle.load("lang/fr.tweak")
    Swag.require(bytes.count == 3)
    Swag.require(bytes[0] == '1'_u8)

    // A name only the embedded table knows still resolves through it.
    bundle.addEmbedded("only/embedded.bin", EmbeddedOther)
    Swag.require(not bundle.isOverridden("only/embedded.bin"))
    Swag.require(bundle.has("only/embedded.bin"))
}

// The first registered folder wins when multiple folders contain the same resource.
#test
{
    let firstRoot  = CoreTests.makeFilesystemTestPath("core_bundle_first_folder")
    let secondRoot = CoreTests.makeFilesystemTestPath("core_bundle_second_folder")
    expect Directory.create(firstRoot)
    expect Directory.create(secondRoot)
    defer discard catch Directory.delete(firstRoot, recurse: true)
    defer discard catch Directory.delete(secondRoot, recurse: true)

    discard expect File.writeAllBytes(Path.combine(firstRoot.toString(), "shared.bin"), [1_u8])
    discard expect File.writeAllBytes(Path.combine(secondRoot.toString(), "shared.bin"), [2_u8])

    var bundle: Resources.Bundle
    bundle.addFolder(firstRoot.toString())
    bundle.addFolder(secondRoot.toString())
    bundle.addEmbedded("shared.bin", [3_u8])

    let bytes = expect bundle.load("shared.bin")
    Swag.require(bytes.count == 1 and bytes[0] == 1)

    let names = bundle.list("")
    Swag.require(names.count == 1 and names[0] == "shared.bin")
}

// Listing merges disk and embedded names, without duplicates, sorted.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_bundle_list")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)

    let sub = Path.combine(root.toString(), "lang")
    expect Directory.create(sub)
    discard expect File.writeAllBytes(Path.combine(sub.toString(), "fr.tweak"), [102_u8])
    discard expect File.writeAllBytes(Path.combine(sub.toString(), "de.tweak"), [100_u8])

    var bundle: Resources.Bundle
    bundle.addFolder(root.toString())
    bundle.addEmbedded("lang/fr.tweak", EmbeddedHello)
    bundle.addEmbedded("lang/es.tweak", EmbeddedOther)
    bundle.addEmbedded("theme/widgets.png", EmbeddedOther)

    let names = bundle.list("lang/")
    Swag.require(names.count == 3)
    Swag.require(names[0] == "lang/de.tweak")
    Swag.require(names[1] == "lang/es.tweak")
    Swag.require(names[2] == "lang/fr.tweak")

    let all = bundle.list("")
    Swag.require(all.count == 4)
}

// Directory.delete removes an empty directory, refuses a filled one without recurse.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_directory_delete")
    expect Directory.create(root)
    discard expect File.writeAllBytes(Path.combine(root.toString(), "keep.bin"), [1_u8])

    requireError(try Directory.delete(root))
    Swag.require(Directory.exists(root))

    expect Directory.delete(root, recurse: true)
    Swag.require(not Directory.exists(root))
}

// A folder registered with a trailing separator lists the same names as one without.
#test
{
    let root = CoreTests.makeFilesystemTestPath("core_bundle_trailing")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)

    let sub = Path.combine(root.toString(), "lang")
    expect Directory.create(sub)
    discard expect File.writeAllBytes(Path.combine(sub.toString(), "fr.tweak"), [102_u8])

    var folder = String.from(root.toString())
    folder += '/'
    var bundle: Resources.Bundle
    bundle.addFolder(folder.toString())

    let names = bundle.list("")
    Swag.require(names.count == 1)
    Swag.require(names[0] == "lang/fr.tweak")
}

// Listing skips a missing optional folder and still returns embedded resources.
#test
{
    var bundle: Resources.Bundle
    bundle.addFolder(CoreTests.makeFilesystemTestPath("core_bundle_missing_list").toString())
    bundle.addEmbedded("fallback.bin", EmbeddedOther)

    let names = bundle.list("")
    Swag.require(names.count == 1 and names[0] == "fallback.bin")
}

// Disk resource names cannot escape their registered folder through parent segments.
#test
{
    let root    = CoreTests.makeFilesystemTestPath("core_bundle_containment")
    let outside = Format.toString("%-outside.txt", root.toString())
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    defer discard catch File.delete(outside.toString())
    discard expect File.writeAllText(outside.toString(), "outside")

    let name = Format.toString("../%", Path.fileName(outside.toString()) orelse "")

    var bundle: Resources.Bundle
    bundle.addFolder(root.toString())
    Swag.require(not bundle.has(name.toString()) and not bundle.isOverridden(name.toString()))

    for invalidName in ["", ".", "../outside.txt", "nested/../outside.txt", "nested//file.txt", "nested/", "nested\\file.txt"]
    {
        Swag.require(not bundle.isOverridden(invalidName))
    }

    requireError(try bundle.load(name.toString()), Errors.FileNotFoundError)
}
