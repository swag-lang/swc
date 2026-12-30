#global public
#global namespace Resources
#global #[Swag.StrictSafety]

using Core.Errors

// How the bytes of an embedded resource are stored.
enum EmbeddedCompression
{
    None     // The bytes are the resource itself.
    ZLib     // The bytes are a zlib stream that holds the resource alone.
    Zstd     // The bytes are a Zstandard stream that can hold several resources, one after the other.
}

// One embedded resource: a name and its compile-time bytes.
struct EmbeddedResource
{
    public
    {
        name:             String                  // Resource name, with `/` separators.
        bytes:            maybe [..] const u8     // Compile-time bytes, owned by the program image.
        compression:      EmbeddedCompression     // How `bytes` stores the resource.
        start:            u64                     // First byte of the resource in the decoded stream, 0 unless it shares one.
        uncompressedSize: u64                     // Decoded size of the resource, 0 when it is not compressed.
    }
}

// Resolves a resource name through an ordered chain of providers.
//
// A resource is a run of bytes addressed by a relative name such as `theme/widgets.png`.
// Names always use `/` as separator, whatever the platform. Disk folders are searched
// first, in registration order, so a folder dropped next to the executable overrides
// what a module embeds; embedded bytes come last, which guarantees that a registered
// name always resolves.
//
// ```swag
// var bundle: Resources.Bundle
// bundle.addEmbedded("lang/fr/app.tweak", EmbeddedFrench)
// bundle.addFolder("datas")
// let bytes = try bundle.load("lang/fr/app.tweak")
// ```
struct Bundle
{
    public
    {
        folders:  Array!{String}     // Disk roots, searched in registration order.
        embedded: Array!{EmbeddedResource}     // Compile-time fallback bytes, searched last.
    }
}

impl Bundle
{
    // Appends a disk folder to the search chain.
    //
    // The folder does not need to exist yet: a missing folder never matches a name.
    // Folders registered first win over folders registered later, and every folder
    // wins over embedded bytes.
    mtd addFolder(path: string)
        where ends .folders
    {
        .folders.add(path)
    }

    // Registers compile-time bytes as the fallback provider for `name`.
    //
    // The bundle borrows `bytes` and never frees them; pass a compile-time constant
    // such as the result of `#include`. Registering the same name again replaces the
    // previous bytes, so registration is idempotent.
    mtd addEmbedded(name: string, bytes: [..] const u8)
        where .embedded keeps bytes
        where ends .embedded
    {
        .setEmbedded(name, bytes, .None, 0, 0)
    }

    // Registers zlib-compressed compile-time bytes as the fallback provider for `name`.
    //
    // `load` transparently returns the decoded resource with the same owned-byte contract as
    // [[addEmbedded]]. Compression is useful for large, lossless resources such as bundled fonts.
    mtd addEmbeddedZlib(name: string, bytes: [..] const u8, uncompressedSize: u64)
        where .embedded keeps bytes
        where ends .embedded
    {
        .setEmbedded(name, bytes, .ZLib, 0, uncompressedSize)
    }

    // Registers a part of a Zstandard-compressed stream as the fallback provider for `name`.
    //
    // The resource is the `uncompressedSize` bytes at `start` in the decoded stream. Resources that look alike, such as the
    // styles of a font family, take less room in one stream than in one each: register each of them with the same `bytes`.
    // `load` decodes the whole stream for each resource, with the same owned-byte contract as [[addEmbedded]], and fails with
    // [[Core.Errors.InvalidFormatError]] when the stream ends before the resource does.
    mtd addEmbeddedZstd(name: string, bytes: [..] const u8, start, uncompressedSize: u64)
        where .embedded keeps bytes
        where ends .embedded
    {
        .setEmbedded(name, bytes, .Zstd, start, uncompressedSize)
    }

    private mtd setEmbedded(name: string, bytes: [..] const u8, compression: EmbeddedCompression, start, uncompressedSize: u64)
        where .embedded keeps bytes
        where ends .embedded
    {
        for ref entry in .embedded where entry.name == name
        {
            entry.bytes            = bytes
            entry.compression      = compression
            entry.start            = start
            entry.uncompressedSize = uncompressedSize
            return
        }

        .embedded.add({name, bytes, compression, start, uncompressedSize})
    }

    // Returns whether `name` resolves through any provider.
    mtd const has(name: string)->bool => .isOverridden(name) or .findEmbedded(name) != null

    // Returns whether a disk folder provides `name`, hiding any embedded fallback.
    //
    // A caller that caches work derived from embedded bytes can use this to know
    // when the cache does not describe what [[Core.Resources.Bundle.load]] would return.
    mtd const isOverridden(name: string)->bool => not .diskPath(name).isEmpty()

    // Loads the bytes of `name` from the first provider that owns it.
    //
    // The returned bytes are always owned by the caller, embedded content included.
    // Disk names must be relative and cannot contain empty, `.` or `..` path segments.
    // Fails with [[Core.Errors.FileNotFoundError]] when no provider knows `name`, or
    // with the underlying filesystem error when a disk read goes wrong.
    mtd const load(name: string)->Array!{u8} fail
    {
        let path = .diskPath(name)
        if not path.isEmpty()
        {
            return try File.readAllBytes(path)
        }

        let entry = .findEmbedded(name)
        if not entry
        {
            fail FileNotFoundError{fileName: Errors.mkString(name)}
        }

        let bytes = unwrap entry.bytes
        var result: #returntype
        switch entry.compression
        {
        case .None:
            result.add(bytes)

        case .ZLib:
            var zlib: Compress.ZLib
            result = try zlib.decompress(bytes, entry.uncompressedSize)

        case .Zstd:
            let stream = try Compress.Zstd.decompress(bytes, Swag.U64.Max)
            if entry.start > stream.count or entry.uncompressedSize > stream.count - entry.start
            {
                fail InvalidFormatError{"embedded resource past the end of its stream"}
            }

            result.add(stream.toSlice()[entry.start to][0 until entry.uncompressedSize])
        }

        return result
    }

    // Returns the sorted names of every resource starting with `prefix`.
    //
    // The list is the union of what every disk folder and the embedded table provide,
    // without duplicates, so a language picker can discover what is installed with
    // `list("lang/")`. An empty prefix returns every resource. Unreadable folders are
    // skipped rather than reported: a missing optional folder is not an error.
    mtd const list(prefix: string)->Array!{String}
    {
        var result: #returntype

        // Converts an absolute enumerated path back to a `/`-separated resource name.
        func relativeResourceName(root, fullName: string)->String
        {
            // The enumeration returns `root` verbatim as the path prefix. A root spelled with a
            // trailing separator already ends with it; otherwise one follows it.
            var relativeName = fullName
            if fullName.count > root.count and Utf8.startsWith(fullName, root)
            {
                relativeName = fullName[root.count to]
                if Path.isDirectorySeparator(relativeName[0])
                {
                    relativeName = relativeName[1 to]
                }
            }

            var result = String.from(relativeName)
            result.replace("\\", "/")
            return result
        }

        for folder in .folders
        {
            let files = catch Directory.enumerate(deref folder, {recurse: true, wantDirectories: false}) { continue }

            for file in files
            {
                let name = relativeResourceName(deref folder, file.fullName)
                if Utf8.startsWith(name, prefix) and not result.contains(name)
                {
                    result.add(name)
                }
            }
        }

        for entry in .embedded where Utf8.startsWith(entry.name, prefix) and not result.contains(entry.name)
        {
            result.add(entry.name)
        }

        result.sort()
        return result
    }

    // Returns the full disk path of the first folder providing `name`, or an empty
    // string when no folder does.
    private mtd const diskPath(name: string)->String
    {
        if not Path.isContainedPath(name)
        {
            return ""
        }

        for folder in .folders
        {
            let path = Path.combine(deref folder, name)
            if File.exists(path)
            {
                return path
            }
        }

        return ""
    }

    private mtd const findEmbedded(name: string)->maybe *const EmbeddedResource
    {
        for ref entry in .embedded where entry.name == name
        {
            return entry
        }

        return null
    }
}
