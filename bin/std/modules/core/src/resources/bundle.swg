#global public
#global namespace Resources

using Core.Errors

// One embedded resource: a name and its compile-time bytes.
struct EmbeddedResource
{
    public
    {
        name:             String             // Resource name, with `/` separators.
        bytes:            maybe [..] const u8     // Compile-time bytes, owned by the program image.
        zlibCompressed:   bool               // Whether `bytes` is a zlib stream.
        uncompressedSize: u64                // Decoded size, used to reserve the result buffer.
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
    {
        .folders.add(path)
    }

    // Registers compile-time bytes as the fallback provider for `name`.
    //
    // The bundle borrows `bytes` and never frees them; pass a compile-time constant
    // such as the result of `#include`. Registering the same name again replaces the
    // previous bytes, so registration is idempotent.
    mtd addEmbedded(name: string, bytes: [..] const u8)
    {
        for ref entry in .embedded where entry.name == name
        {
            entry.bytes = bytes
            entry.zlibCompressed   = false
            entry.uncompressedSize = 0
            return
        }

        .embedded.add({name, bytes, false, 0})
    }

    // Registers zlib-compressed compile-time bytes as the fallback provider for `name`.
    //
    // `load` transparently returns the decoded resource with the same owned-byte contract as
    // [[addEmbedded]]. Compression is useful for large, lossless resources such as bundled fonts.
    mtd addEmbeddedZlib(name: string, bytes: [..] const u8, uncompressedSize: u64)
    {
        for ref entry in .embedded where entry.name == name
        {
            entry.bytes = bytes
            entry.zlibCompressed   = true
            entry.uncompressedSize = uncompressedSize
            return
        }

        .embedded.add({name, bytes, true, uncompressedSize})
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
        if entry
        {
            if entry.zlibCompressed
            {
                var zlib: Compress.ZLib
                return try zlib.decompress(unwrap entry.bytes, entry.uncompressedSize)
            }

            var result: #returntype
            result.add(entry.bytes)
            return result
        }

        fail FileNotFoundError{fileName: Errors.mkString(name)}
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
            var result: #returntype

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

            result = relativeName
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

        for entry in .embedded where Utf8.startsWith(entry.name, prefix)
        {
            if not result.contains(entry.name)
            {
                result.add(entry.name)
            }
        }

        result.sort()
        return result
    }

    // Returns the full disk path of the first folder providing `name`, or an empty
    // string when no folder does.
    private mtd const diskPath(name: string)->String
    {
        if not isSafeDiskName(name)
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

    private func isSafeDiskName(name: string)->bool
    {
        if not name.count or not Path.isValidPathName(name)
        {
            return false
        }

        if Path.isRooted(name) or name[name.count - 1] == '/'
        {
            return false
        }

        var segmentBegin = 0_u64
        for index in name.count
        {
            let c = name[index]
            if c == '\\'
            {
                return false
            }

            if c != '/' and index != name.count - 1
            {
                continue
            }

            let end     = c == '/' ? index : index + 1
            let segment = name[segmentBegin until end]
            if not segment.count or
               segment == "." or
               segment == ".." or
               not Path.isValidFileName(segment)
            {
                return false
            }

            segmentBegin = index + 1
        }

        return true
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
