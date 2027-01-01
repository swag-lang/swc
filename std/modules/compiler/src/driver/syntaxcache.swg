#global #[Swag.StrictSafety]
#global internal
#global namespace Driver

using Core

// Changes when the files that hold the syntax of a module have another form.
private const SyntaxVersion = 1_u32

// Keeps the parsed sources of a module that scripts import, which take longer to parse than to read.
//
// Each module has one file: a header that places the sources, then the lists of each source, one after the other.
// They are those of the memory, so that only the same compiler reads them.
struct SyntaxCache
{
    private
    {
        path:  String     // File of the module, or nothing when it cannot have one
        key:   String     // What the syntax depends on besides the sources
        stamp: u64        // State of the sources before the first one was read
    }
}

// Places the lists of a source.
private struct SyntaxEntry
{
    at, size:    u64     // Bytes in the file, from the end of the header
    sum:         u64     // Hash of these bytes
    text:        u64     // Bytes of the text
    tokens:      u64
    longLengths: u64
    nodes:       u64
    pool:        u64
    root:        NodeId
    skipped:     bool
}

impl SyntaxCache
{
    // Prepares the cache of the module whose sources are in `source`. `stamp` is their state, or zero to look at it.
    mtd open(directory: string, options: *const Options, source: string, stamp: u64)
        where ends .key
        where ends .path
    {
        let compiler = stampOfFile(options.compiler)
        .stamp = stamp != 0 ? stamp : stampOfDirectory(source)
        if compiler == 0 or .stamp == 0
        {
            return
        }

        let name = Format.toString("%\n%", source, options.os)
        .key  = Format.toString("%\n%\n%\n%", SyntaxVersion, name, options.compiler, compiler)
        .path = Path.combine(directory, Format.toString("%.syntax", Hash.xxHash64(cast([..] const u8, name.toString()))))
    }

    mtd const isOpen()->bool => .path.length != 0

    // Returns whether the sources can be kept: each one is read, and says nothing.
    func accepts(sources: *const SourceSet)->bool
    {
        for i in sources.files.count
        {
            if sources.failure(i).count != 0 or not sources.units[i].diagnostics.items.isEmpty()
            {
                return false
            }
        }

        return true
    }

    // Reads the sources from the cache, and returns whether they are there and up to date.
    mtd const load(sources: *SourceSet, workers: u32)->bool
        where ends sources.files
        where ends sources.units
    {
        if not .isOpen() or not isOwned(.path)
        {
            return false
        }

        var mapped = catch File.MappedFile.open(.path, .Read)
        {
            return false
        }

        var region = catch mapped.mapAll()
        {
            return false
        }

        // The header has its size before it, and its hash after it.
        let bytes = region.bytes()
        var outer = CacheReader{bytes: bytes}
        let size  = outer.count()
        let head  = outer.take(size)
        let sum   = outer.value!{u64}()
        if outer.isWrong or Hash.xxHash64(head) != sum
        {
            return false
        }

        var reader = CacheReader{bytes: head}
        if reader.text() != .key or reader.value!{u64}() != .stamp
        {
            return false
        }

        var entries: Array!{SyntaxEntry}
        reader.items(ref entries)
        let body = bytes[outer.at until bytes.count]
        sources.prepare(entries.count)
        for ref entry, i in entries
        {
            sources.files[i].path = reader.text()
            if entry.at > body.count or entry.size > body.count - entry.at
            {
                return false
            }
        }

        if reader.isWrong
        {
            return false
        }

        var wrong: Swag.AtomicValue!{u32}
        let list = entries.toSlice()
        forEachIndex(entries.count, workers, func|ref wrong, sources, list, body|(index: u64)
        {
            let entry = ref list[index]
            if not readEntry(ref sources.files[index], ref sources.units[index], entry, body[entry.at until entry.at + entry.size])
            {
                wrong.store(1)
            }
        })

        return wrong.load() == 0
    }

    // Writes the sources. The next command parses them again when this is not possible.
    mtd const save(sources: *const SourceSet)
    {
        var body:    CacheWriter
        var entries: Array!{SyntaxEntry}
        for ref file, i in sources.files
        {
            let unit  = ref sources.units[i]
            var entry = SyntaxEntry{at: body.bytes.count,
                                    text: file.byteCount,
                                    tokens: unit.tokens.items.count,
                                    longLengths: unit.tokens.longLengths.count,
                                    nodes: unit.tree.nodes.count,
                                    pool: unit.tree.pool.count,
                                    root: unit.tree.root,
                                    skipped: unit.tokens.skipped}
            body.raw(ref file.bytes)
            body.raw(ref unit.tokens.items)
            body.raw(ref unit.tokens.longLengths)
            body.raw(ref unit.tree.nodes)
            body.raw(ref unit.tree.pool)
            entry.size = body.bytes.count - entry.at
            entry.sum  = Hash.xxHash64(body.bytes.toSlice()[entry.at until body.bytes.count])
            entries.add(entry)
        }

        var head: CacheWriter
        head.text(.key)
        head.value(.stamp)
        head.items(ref entries)
        for ref file in sources.files
        {
            head.text(file.path)
        }

        var writer: CacheWriter
        writer.value(head.bytes.count)
        writer.raw(ref head.bytes)
        writer.value(Hash.xxHash64(head.bytes.toSlice()))
        writer.raw(ref body.bytes)
        writeCached(.path, writer.bytes.toSlice())
    }
}

// Fills a source from its bytes, and returns whether they are those that were written.
private func readEntry(file: *SourceFile, unit: *SyntaxUnit, entry: *const SyntaxEntry, bytes: [..] const u8)->bool
{
    if Hash.xxHash64(bytes) != entry.sum
    {
        return false
    }

    var reader = CacheReader{bytes: bytes}
    file.byteCount = entry.text
    reader.raw(ref file.bytes, entry.text + SourceFile.Padding)
    reader.raw(ref unit.tokens.items, entry.tokens)
    reader.raw(ref unit.tokens.longLengths, entry.longLengths)
    reader.raw(ref unit.tree.nodes, entry.nodes)
    reader.raw(ref unit.tree.pool, entry.pool)
    unit.tree.root      = entry.root
    unit.tokens.skipped = entry.skipped
    return not reader.isWrong
}
