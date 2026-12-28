#global #[Swag.StrictSafety, Swag.NeverLocks]
#global #[Swag.LevelOrder("FontSource", "FontPart")]

using Core, Swag

// One directory record from the original bytes of a TrueType or OpenType SFNT face.
public struct SfntTableRecord
{
    public
    {
        tag:      u32     // Four tag bytes in big-endian order.
        offset:   u32     // Byte offset from the start of the file, including for a collection.
        length:   u32     // Table size in bytes before alignment padding.
        checksum: u32     // Recorded checksum from the directory.
    }
}

private struct CMapCacheEntry
{
    range:      FontRange
    glyphCount: u32
    selection:  CMapSelection
}

private struct GlyphLocationCacheEntry
{
    range:      FontRange
    longFormat: bool
    end:        u64
}

private struct FontSourceStorage
{
    late allocator: IAllocator
    bytes: SharedBytes

    #[Swag.Level("FontSource")]
    lock: Swag.Mutex

    // What the faces share, made when the first one asks for it.

    #[Swag.GuardedBy("lock")]
    {
        woffSfnt:        SharedBytes
        type1Program:    Shared!{Type1Font}
        cffPrograms:     Array!{Shared!{CffFont}}
        programTables:   Shared!{ProgramTables}
        cmapSelections:  Array!{CMapCacheEntry}
        verticalMetrics: Array!{Shared!{VerticalMetricTable}}
        postNames:       Array!{Shared!{GlyphNames}}
        glyphLocations:  Array!{GlyphLocationCacheEntry}
    }
}

// Owns immutable font bytes shared by one or more independently loaded faces.
//
// Copies of this value and faces opened from it retain the same bytes. Each face has its
// own size, glyph slot, and drawing workspace. Separate threads may use their own
// source values when the source allocator supports access from those threads.
// A default value holds no font bytes.
#[Swag.Opaque]
public struct FontSource
{
    private storage: Shared!{FontSourceStorage}
}

impl FontSource
{
    private mtd const shared()->*FontSourceStorage
        where result from me => unwrap .storage.getMutable()

    // Face tables use the reconstructed sfnt once prepareBytes has published it.
    mtd const faceBytes()->SharedBytes
        where locks FontSource
    {
        let storage = .storage.getMutable()
        if not storage
        {
            return {}
        }

        Sync.scopedLock(ref storage.lock)
        return storage.woffSfnt.toSlice().count ? storage.woffSfnt : storage.bytes
    }

    private mtd prepareBytes(faceIndex: u32)->SharedBytes fail
        where waits
    {
        let input = .bytes()
        if peekU32(input, 0) != TAG_WOFF
        {
            let storage = .storage.get()
            return storage ? storage.bytes : {}
        }

        if faceIndex
        {
            try fault(.FaceIndex)
        }

        scope
        {
            let ready = .faceBytes()
            if ready.toSlice().buffer != input.buffer
            {
                return ready
            }
        }

        // Two faces that open together can both do it, and the first one that ends gives its bytes to all.
        let storage = .shared()
        var sfnt: Array!{u8}
        Memory.withAllocator(storage.allocator)
        {
            sfnt = try inflateWoff(input)
        }

        Sync.scopedLock(ref storage.lock)
        if not storage.woffSfnt.toSlice().count
        {
            storage.woffSfnt = SharedBytes.create(#move sfnt)
        }

        return storage.woffSfnt
    }

    mtd cachedType1(bytes: [..] const u8)->Shared!{Type1Font} fail
        where locks FontSource
        where ends .storage
    {
        let storage = .shared()
        Sync.scopedLock(ref storage.lock)
        if not storage.type1Program.hasValue()
        {
            Memory.withAllocator(storage.allocator)
            {
                var parsed = try parseType1Font(bytes)
                storage.type1Program = Shared!{Type1Font}.create(#move parsed)
            }
        }

        return storage.type1Program
    }

    // Different faces of a collection can reference the same CFF byte range.
    mtd cachedCff(table: FontTable, cff2: bool)->Shared!{CffFont} fail
        where locks FontSource
        where ends .storage
    {
        let storage = .shared()
        Sync.scopedLock(ref storage.lock)
        for ref program in storage.cffPrograms
        {
            let font = unwrap program.get()
            if font.table.range == table.range and font.isCff2 == cff2
            {
                return deref program
            }
        }

        var result: #returntype
        Memory.withAllocator(storage.allocator)
        {
            var parsed = try parseCffProgram(table, cff2)
            result = Shared!{CffFont}.create(#move parsed)
        }

        storage.cffPrograms.add(result)
        return result
    }

    // Only a bare program uses these tables. It occupies the entire source.
    mtd cachedProgramTables(face: *Face)->Shared!{ProgramTables} fail
        where locks FontSource
        where ends .storage
    {
        let storage = .shared()
        Sync.scopedLock(ref storage.lock)
        if not storage.programTables.hasValue()
        {
            Memory.withAllocator(storage.allocator)
            {
                var tables = ProgramTables{advances: try buildCharstringMetrics(face), cmap: buildSyntheticCMap(face)}
                storage.programTables = Shared!{ProgramTables}.create(#move tables)
            }
        }

        return storage.programTables
    }

    // A shared table can occur on faces with different glyph bounds.
    mtd cachedCMap(bytes: [..] const u8, range: FontRange, glyphCount: u32)->CMapSelection fail
        where locks FontSource
        where ends .storage
    {
        let storage = .shared()
        Sync.scopedLock(ref storage.lock)
        for entry in storage.cmapSelections where entry.range == range and entry.glyphCount == glyphCount
        {
            return entry.selection
        }

        let selection = try selectCMap(range.of(bytes), glyphCount)
        storage.cmapSelections.add({range: range, glyphCount: glyphCount, selection: selection})
        return selection
    }

    mtd cachedVerticalMetrics(table: FontTable, glyphCount, longMetricCount: u32)->Shared!{VerticalMetricTable}
        where locks FontSource
        where ends .storage
    {
        let storage = .shared()
        Sync.scopedLock(ref storage.lock)
        for ref entry in storage.verticalMetrics
        {
            let metrics = unwrap entry.get()
            if metrics.table.range == table.range and
               metrics.glyphCount == glyphCount and
               metrics.longCount == longMetricCount
            {
                return deref entry
            }
        }

        var metrics = VerticalMetricTable.create(table, glyphCount, longMetricCount)
        let result  = Shared!{VerticalMetricTable}.create(#move metrics, storage.allocator)
        storage.verticalMetrics.add(result)
        return result
    }

    mtd cachedPostNames(table: FontTable, glyphCount, format: u32)->Shared!{GlyphNames} fail
        where locks FontSource
        where ends .storage
    {
        let storage = .shared()
        Sync.scopedLock(ref storage.lock)
        for ref entry in storage.postNames
        {
            let names = unwrap entry.get()
            if names.table.range == table.range and names.glyphCount == glyphCount
            {
                return deref entry
            }
        }

        var result: #returntype
        Memory.withAllocator(storage.allocator)
        {
            var names = try parsePostGlyphNames(table, glyphCount, format)
            result = Shared!{GlyphNames}.create(#move names)
        }

        storage.postNames.add(result)
        return result
    }

    mtd validatedGlyphEnd(bytes: [..] const u8, range: FontRange, glyphCount: u32, longFormat: bool)->u64 fail
        where locks FontSource
        where ends .storage
    {
        let storage = .shared()
        Sync.scopedLock(ref storage.lock)

        // The bounded range and the format identify the glyph count.
        for entry in storage.glyphLocations where entry.range == range and entry.longFormat == longFormat
        {
            return entry.end
        }

        let end = try validateGlyphEnd(range.of(bytes), glyphCount, longFormat)
        storage.glyphLocations.add({range, longFormat, end})
        return end
    }

    func takeBytes(bytes: #move Array!{u8}, allocator: IAllocator)->FontSource
    {
        var storage: FontSourceStorage
        storage.allocator = allocator
        storage.bytes     = SharedBytes.create(#move bytes)
        return {Shared!{FontSourceStorage}.create(#move storage, allocator)}
    }
}

public impl FontSource
{
    // Takes a snapshot of a font file for subsequent face loads. File errors propagate.
    //
    // Decoding is deferred until [[TrueType.FontSource.loadFace]]. Later writes to or removal
    // of the file do not affect the snapshot. The supplied allocator, or the allocator active
    // at the start of the call, must remain alive until all source copies and faces are gone.
    func loadFile(fileName: string, allocator: maybe IAllocator = null)->FontSource fail
        where waits
    {
        let resolvedAllocator = unwrap (allocator orelse Swag.getContext().allocator)
        var bytes: Array!{u8}
        Memory.withAllocator(resolvedAllocator)
        {
            bytes = try readFontSnapshot(fileName)
        }

        return takeBytes(#move bytes, resolvedAllocator)
    }

    // Takes a private snapshot of bytes already in memory.
    //
    // The caller can overwrite or release the input after this call. Allocator lifetime and font
    // decoding follow [[TrueType.FontSource.loadFile]].
    func copy(bytes: [..] const u8, allocator: maybe IAllocator = null)->FontSource
    {
        let resolvedAllocator = unwrap (allocator orelse Swag.getContext().allocator)
        var owned: Array!{u8}
        Memory.withAllocator(resolvedAllocator)
        {
            owned.add(bytes)
        }

        return takeBytes(#move owned, resolvedAllocator)
    }

    // Borrows the original bytes for inspection, including the original container header.
    //
    // The slice stays valid while this source is alive and retains the same snapshot.
    // A default source answers an empty slice.
    mtd const bytes()->[..] const u8
        where result from me
    {
        let storage = .storage.get()
        return storage ? storage.bytes.toSlice() : ""
    }

    // Reads metadata for a zero-based member using this source's shared tables.
    //
    // The result owns its strings. Index and format checks follow [[TrueType.Face.metadataAt]].
    // For WOFF1, metadata and face loading share one reconstructed sfnt.
    mtd const metadataAt(faceIndex: u32 = 0)->FaceMetadata fail
        where waits
    {
        // A copy shares the same storage, and can keep what it makes there.
        var source = deref me
        let bytes  = try source.prepareBytes(faceIndex)
        return try Face.metadataAt(bytes.toSlice(), faceIndex)
    }

    // Reads optional identity records for a zero-based face in this snapshot.
    //
    // The result owns its strings. Record selection follows [[TrueType.Face.identityAt]].
    mtd const identityAt(faceIndex: u32 = 0)->FaceIdentity fail
        where waits
    {
        // A copy shares the same storage, and can keep what it makes there.
        var source = deref me
        let bytes  = try source.prepareBytes(faceIndex)
        return try Face.identityAt(bytes.toSlice(), faceIndex)
    }

    // Reads the original table directory of a zero-based SFNT or TTC face in source order.
    //
    // Checks that the directory and each table lie within the snapshot. The result owns only
    // the records. WOFF and bare PostScript programs fail, and stored checksums are not recomputed.
    mtd const sfntTableDirectory(faceIndex: u32 = 0)->Array!{SfntTableRecord} fail
    {
        let bytes     = .bytes()
        let offset    = try findFaceOffset(bytes, faceIndex)
        let count     = try readU16(bytes, offset + 4)
        let directory = try getSlice(bytes, offset + 12, cast(u64, count) * 16)
        var records: #returntype
        records.reserve(count)
        for index in count
        {
            let position = cast(u64, index) * 16
            let record   = SfntTableRecord{tag: peekU32(directory, position),
                                           offset: peekU32(directory, position + 8),
                                           length: peekU32(directory, position + 12),
                                           checksum: peekU32(directory, position + 4)}
            try assertRange(bytes, record.offset, record.length)
            records.add(record)
        }

        return records
    }

    // Loads one zero-based face while retaining this snapshot.
    //
    // Formats and index checks follow [[TrueType.Face.loadAt]]. The face allocator covers
    // per-face state. The source allocator covers the shared character maps, PostScript
    // programs and advances, glyph locations, glyph names, vertical metrics, and WOFF1
    // reconstruction.
    // A default source or invalid input fails.
    // Destroy the face with [[TrueType.Face.destroy]]. It can outlive this source value.
    mtd const loadFace(faceIndex: u32 = 0, allocator: maybe IAllocator = null)->*Face fail
        where result from nothing
        where waits
    {
        // A copy shares the same storage, and can keep what it makes there.
        var source = deref me
        discard try source.prepareBytes(faceIndex)
        return try loadFaceBytes("", faceIndex, "", allocator, source: ref source)
    }
}
