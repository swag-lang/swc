#global namespace Blender

using Core, Core.Errors

private const MaxLibraries       = 64_u64
private const MaxLibraryDepth    = 8_u64
private const MaxLibraryNotices  = 16_u64     // Scene notices are compared with each other.
private const MaxPlaceholderHops = 16_u64

// A data-block named in one file and stored in another.
private struct Placeholder
{
    block:   u64        // Index of the placeholder block.
    library: u64        // Segment of the file that stores the data.
    name:    String     // With its two-character data-block code.
}

// Reads the library files that a document links, all below the directory of the main file.
private struct Libraries
{
    document:    *Document
    scene:       *Scene
    options:     ImportOptions
    loadedBytes: u64
    files:       Obj.FileLocator
    loaded:      HashTable!{String, u64}     // Segment of each file read, by its relative path.
    depths:      Array!{u64}
    pending:     Array!{Placeholder}
    notices:     u64
}

impl Document
{
    // Loads the libraries the document links, and makes each placeholder of a linked data-block
    // stand for the data-block of its library. A library that cannot be read is named in the scene.
    mtd linkLibraries(baseDirectory: maybe string, options: ImportOptions, loadedBytes: *u64, scene: *Scene) fail
    {
        var libraries = Libraries{document: me, scene: scene, options: options, loadedBytes: deref loadedBytes}
        if let directory = baseDirectory
        {
            libraries.files = {baseDirectory: String.from(directory)}
        }

        libraries.depths.add(0)
        var segment = 0_u64
        while segment < libraries.depths.count
        {
            try libraries.scan(segment, baseDirectory != null)
            segment += 1
        }

        try libraries.resolve()
        deref loadedBytes = libraries.loadedBytes
    }
}

impl Libraries
{
    mtd note(message: string)
    {
        if .notices < MaxLibraryNotices
        {
            .notices += 1
            .scene.noteIgnored(message)
        }
    }

    // Reads the placeholders of the file `segment`, and loads the libraries they name.
    mtd scan(segment: u64, hasDirectory: bool) fail
    {
        let document = .document
        let first    = segment ? document.segments[segment].firstBlock : 0
        let last     = segment + 1 < document.segments.count ? document.segments[segment + 1].firstBlock : document.blocks.count
        var known: HashTable!{u64, u64}     // Segment of each library block, or 0 when it was not read.
        for index in first until last
        {
            let block = document.blocks[index]
            if block.code != #run blockCode("ID")
            {
                continue
            }

            let placeholder = try document.record(block, "ID")
            let address     = try document.pointer(placeholder, try document.field(placeholder, "lib"))
            if not address
            {
                continue
            }

            var library = 0_u64
            if let entry = known.tryFind(address)
            {
                library = entry.value
            }
            else
            {
                library = try .load(try document.requireBlock(address), segment, hasDirectory)
                known.add(address, library)
            }

            if library
            {
                let name = try document.name(placeholder, try document.field(placeholder, "name"))
                .pending.add({index, library, name})
            }
        }
    }

    // Returns the segment of the library that `block` names, or 0 when it cannot be read.
    mtd load(block: Block, from: u64, hasDirectory: bool)->u64 fail
    {
        let document = .document
        let record   = try document.record(block, "Library")
        let path     = try document.name(record, try document.fieldAny(record, "filepath", "name"))
        let stored   = path.toString()
        if not hasDirectory
        {
            .note("Blender linked libraries")
            return 0
        }

        var relative: String
        if not Utf8.startsWith(stored, "//") or
           not Path.resolveContained(ref relative, stored[2 until], document.directoryOf(record)) or
           relative.isEmpty()
        {
            .note(Format.toString("Blender linked library outside the folder of the file: %", stored).toString())
            return 0
        }

        let found = .files.existingPath(relative.toString())
        if found.isEmpty()
        {
            .note(Format.toString("Blender linked library not found: %", stored).toString())
            return 0
        }

        if let entry = .loaded.tryFind(found)
        {
            return entry.value
        }

        let depth = .depths[from] + 1
        if .loaded.count >= MaxLibraries or depth > MaxLibraryDepth
        {
            .note(Format.toString("Blender linked library beyond the limit of the import: %", stored).toString())
            return 0
        }

        let segment = catch .read(found.toString())
        {
            try checkImportCancellation("Blender")
            .note(Format.toString("Blender unreadable linked library: %", stored).toString())
            .loaded.add(found, 0)
            return 0
        }

        .loaded.add(found, segment)
        .depths.add(depth)
        return segment
    }

    // Appends the file at `relative` to the document and returns its segment.
    mtd read(relative: string)->u64 fail
    {
        let limit = .options.maxInputBytes
        if .loadedBytes >= limit
        {
            fail limitError("Blender libraries exceed the byte limit")
        }

        let remaining = limit - .loadedBytes
        var bytes     = try File.readAllBytes(.files.fullPath(relative).toString(), remaining)
        .loadedBytes += bytes.count
        if bytes.count >= 4 and bytes[0] == 0x28 and bytes[1] == 0xB5 and bytes[2] == 0x2F and bytes[3] == 0xFD
        {
            bytes = try Compress.Zstd.decompress(bytes.toSlice(), remaining)
        }
        else if bytes.count >= 2 and bytes[0] == 0x1F and bytes[1] == 0x8B
        {
            var gzip: Compress.Gzip
            bytes = try gzip.decompress(bytes.toSlice(), maxOutputSize: remaining)
        }

        var library = Document{reader: {bytes: bytes.toSlice()}}
        try library.read()
        try .document.append(ref library, relative)
        return .document.segments.count - 1
    }

    // Matches each placeholder with the data-block of the same name in its library, which can
    // itself only be the placeholder of a data-block of a further library.
    mtd resolve() fail
    {
        if .pending.isEmpty()
        {
            return
        }

        let document = .document
        var stored:  HashTable!{String, u64}
        var further: HashTable!{String, u64}     // Index in `pending`.
        for segment in 1 until document.segments.count
        {
            let first = document.segments[segment].firstBlock
            let last  = segment + 1 < document.segments.count ? document.segments[segment + 1].firstBlock : document.blocks.count
            for index in first until last
            {
                let block = document.blocks[index]
                let placeholderCode = #run blockCode("ID")
                if block.code & 0xFFFF != 0 or
                   block.code == placeholderCode or
                   block.structure >= document.schema.structures.count
                {
                    continue
                }

                let type   = document.schema.structures[block.structure].name.toString()
                let record = try document.record(block, type)
                if not document.schema.find(record.structure, "id")
                {
                    continue
                }

                let id   = try document.embedded(record, try document.field(record, "id"))
                let name = try document.name(id, try document.field(id, "name"))
                discard stored.add(Format.toString("%:%", segment, name), index, updateValue: false)
            }
        }

        for placeholder, index in .pending
        {
            let segment = document.segmentOf(document.blocks[placeholder.block].offset)
            discard further.add(Format.toString("%:%", segment, placeholder.name), index, updateValue: false)
        }

        for placeholder, position in .pending
        {
            var wanted = position
            for _ in MaxPlaceholderHops
            {
                let entry = .pending[wanted]
                let key   = Format.toString("%:%", entry.library, entry.name)
                if let found = stored.tryFind(key)
                {
                    document.redirect(placeholder.block, found.value)
                    break
                }

                if let next = further.tryFind(key)
                {
                    wanted = next.value
                    continue
                }

                let name = placeholder.name.toString()
                if name.count > 2
                {
                    let file = document.segments[entry.library].path
                    .note(Format.toString("Blender linked data % missing from the library %", name[2 until], file).toString())
                }

                break
            }

            if position % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }
    }
}
