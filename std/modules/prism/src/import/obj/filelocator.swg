#global namespace Obj

using Core, Core.Math

// Finds the files a document names, never outside its own directory.
//
// Published files are often written on Windows and name their textures with another case, or with
// the absolute path they had on the author's machine.
//
// The files can also be the parts of a package, which nothing outside of it is then read for.
struct FileLocator
{
    baseDirectory: String
    package:       maybe *const ZipPackage     // Holds the files in place of the directory.
    sawAmbiguity:  bool     // Whether a name matched several files that differ from it in case only.

    // Entries of each directory searched without regard to case, by path relative to the base.
    private listings: HashTable!{String, Array!{String}}
}

impl FileLocator
{
    // Returns the path of the file `name`, relative to the base directory, or an empty string.
    //
    // The name is tried from `directory`, relative to the base, then from the base, and last by its
    // file name alone in both.
    mtd locate(directory, name: string)->String
    {
        var authored = String.from(name)
        authored.replace('\\', "/")
        let path     = authored.toString()
        var baseName = path
        for value, index in path where value == '/' or value == ':'
        {
            baseName = path[index + 1 to]
        }

        for candidate in [path, baseName]
        {
            for folder in [directory, ""]
            {
                let relative = relativePath(folder, candidate)
                if not relative.isEmpty()
                {
                    let found = .existingPath(relative)
                    if not found.isEmpty()
                    {
                        return found
                    }
                }
            }
        }

        return {}
    }

    mtd const fullPath(relative: string)->String => Path.combine(.baseDirectory, relative)

    // Returns the bytes of the file that `locate` found at `relative`. Fails beyond `limit` bytes.
    mtd const read(relative: string, limit: u64)->Array!{u8} fail
    {
        if let package = .package
        {
            var budget = limit
            return try package.read(relative, ref budget)
        }

        return try File.readAllBytes(.fullPath(relative), limit)
    }

    // Returns `relative` with the case its file has on disk, or an empty string without such a file.
    mtd existingPath(relative: string)->String
    {
        if let package = .package
        {
            return package.nameOf(relative)
        }

        if File.exists(.fullPath(relative))
        {
            return relative
        }

        var result: String
        var start = 0_u64
        for end in relative.count + 1 where end == relative.count or relative[end] == '/'
        {
            let entry = .existingEntry(result, relative[start until end])
            if entry.isEmpty()
            {
                return {}
            }

            if not result.isEmpty()
            {
                result += '/'
            }

            result += entry
            start  = end + 1
        }

        return result
    }

    private mtd existingEntry(directory, name: string)->String
    {
        if not .listings.contains(directory)
        {
            var names: Array!{String}
            let files = catch Directory.enumerate(.fullPath(directory), {}) orelse {}
            for file in files
            {
                names.add(Path.fileName(file.fullName) orelse "")
            }

            .listings.add(directory, #move names)
        }

        // Nothing tells which one a name means when several differ from it in case only.
        var result:  String
        var matches: u32
        for entry in .listings[directory] where Latin1.compare(entry.toString(), name, ignoreCase: true) == 0
        {
            if entry.toString() == name
            {
                return deref entry
            }

            result   = deref entry
            matches += 1
        }

        .sawAmbiguity = .sawAmbiguity or matches > 1
        return matches == 1 ? result : String{}
    }
}

// Joins two relative paths and removes their dot segments. Returns an empty string for a path that
// is absolute or leaves the base directory.
private func relativePath(directory, name: string)->String
{
    var result: String
    if name.count
    {
        discard Path.resolveContained(ref result, name, directory)
    }

    return result
}
