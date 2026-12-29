#global #[Swag.StrictSafety]

using Core

impl Volume
{
    // Reads and authenticates the header slot `slot`. An unusable slot comes back with `valid` false.
    mtd readHeader(slot: u32)->HeaderCandidate fail
    {
        var result: #returntype
        result.plain = try .readFramedRecord(HeaderAreaOffset + slot * HeaderSlotSize,
                                             HeaderSlotSize,
                                             HeaderLocatorKind,
                                             HeaderKind,
                                             slot,
                                             HeaderPlainSize)
        if result.plain.isEmpty()
        {
            return result
        }

        let sequence = catch parseHeaderSequence(result.plain.toSlice()) { return result }

        result.sequence = sequence
        result.valid    = true
        return result
    }

    // Serializes the volume header: the scalars, and the index of the blocks
    // that hold the metadata image. The node table itself is not here, which is
    // what removes the ceiling on how many files a container can hold.
    mtd serializeHeader()->Array!{u8} fail
    {
        var result: #returntype
        var writer = ByteStream.openWrite(ref result)

        writer.writeBytes(HeaderMagic)
        writer.writeLittleEndian(FormatVersion)
        writer.writeLittleEndian(.sequence)
        writer.writeLittleEndian(.containerSize)
        writer.writeLittleEndian(.blockCount)
        writer.writeLittleEndian(.nextNodeId)
        writer.writeSizedString(.label)
        writer.writeLittleEndian(.keySlotMask)
        writer.writeLittleEndian(.metadataSize)

        // The page index is stored as runs, so a container whose metadata sits
        // in one contiguous stretch costs a single record.
        var runCount = 0_u64
        var index    = 0_u64
        while index < .metadataPages.count
        {
            runCount += 1
            index    += .pageRunLength(index)
        }

        writer.writeLittleEndian(runCount)
        index = 0
        while index < .metadataPages.count
        {
            let count = .pageRunLength(index)
            writer.writeLittleEndian(.metadataPages[index])
            writer.writeLittleEndian(count)
            index += count
        }

        // The authenticated physical size separates the logical capacity from
        // the random camouflage tail.
        writer.writeLittleEndian(.physicalSize)

        if result.count > HeaderPlainSize
        {
            fail volumeError(.DiskFull)
        }

        return result
    }

    // How many metadata pages, from `index`, are stored in consecutive blocks.
    mtd const pageRunLength(index: u64)->u64
    {
        var result = 1_u64
        while index + result < .metadataPages.count and
              .metadataPages[index + result] == .metadataPages[index] + result
        {
            result += 1
        }

        return result
    }

    // Rebuilds the volume from a header, its metadata pages, and any journal
    // records written after the checkpoint that header describes.
    mtd restore(plain: [..] const u8) fail
        where ends .blocks.free
        where ends .metadataPages
        where ends .blocks.deferredFree
        where ends .nodes
        where ends .label
        where ends .nodeLookup.byId
        where ends .nodeLookup.byParent
        where ends .nodeLookup.childLists
        where ends .nodeLookup.siblings
    {
        var reader = ByteStream.openRead(plain)
        .sequence     = try readHeaderPrefix(ref reader)
        .checkpointAt = .sequence
        if .sequence == Swag.U64.Max
        {
            fail volumeError(.Corrupted)
        }

        let actualSize = .physicalSize
        let storedSize = try reader.readLittleEndian!{u64}()
        .blockCount   = try reader.readLittleEndian!{u64}()
        .nextNodeId   = try reader.readLittleEndian!{u64}()
        .label        = try reader.readSizedString(MaximumLabelSize)
        .keySlotMask  = try reader.readLittleEndian!{u32}()
        .metadataSize = try reader.readLittleEndian!{u64}()
        if storedSize < MinimumSize or
           storedSize > actualSize or
           .blockCount != (storedSize - DataOffset) / BlockRecordSize
        {
            fail volumeError(.Corrupted)
        }

        .containerSize = storedSize

        var expectedPages = .metadataSize / BlockSize
        if .metadataSize % BlockSize
        {
            expectedPages += 1
        }

        if expectedPages > .blockCount
        {
            fail volumeError(.Corrupted)
        }

        let runCount = try reader.readLittleEndian!{u64}()
        if runCount > expectedPages
        {
            fail volumeError(.Corrupted)
        }

        .metadataPages.reserve(expectedPages)
        for _ in runCount
        {
            let first = try reader.readLittleEndian!{u64}()
            let count = try reader.readLittleEndian!{u64}()
            if not count or
               first >= .blockCount or
               count > .blockCount - first or
               count > expectedPages - .metadataPages.count
            {
                fail volumeError(.Corrupted)
            }

            for i in count
            {
                .metadataPages.add(first + i)
            }
        }

        if .metadataPages.count != expectedPages
        {
            fail volumeError(.Corrupted)
        }

        let storedPhysicalSize = try reader.readLittleEndian!{u64}()
        if storedPhysicalSize < storedSize or storedPhysicalSize > actualSize
        {
            fail volumeError(.Corrupted)
        }

        .physicalSize = storedPhysicalSize

        var image: Array!{u8}
        defer Core.Crypto.secureClear(image.toSlice())
        image.resize(.metadataPages.count * BlockSize)
        for page, i in .metadataPages
        {
            try .readMetadataPage(page, image[i * BlockSize until (i + 1) * BlockSize])
        }

        image.resize(.metadataSize)
        try .loadNodes(image.toSlice())

        // Reading the checkpoint back is not a change, so the volume starts clean here and the
        // replay is what decides: journal records above the checkpoint are precisely what is not
        // consolidated yet. Clearing this after the replay instead would tell a recovered volume
        // it has nothing to write, so its close would skip the checkpoint and the same records
        // would be replayed again on every open, forever.
        .dirty = false
        try .replayJournal()

        let root = .nodeById(RootNodeId)
        if not root or not root.isDirectory() or root.parentId != RootNodeId
        {
            fail volumeError(.Corrupted)
        }

        var maximumNodeId = 0_u64
        for node in .nodes
        {
            maximumNodeId = Math.max(maximumNodeId, node.id)
            if node.id != RootNodeId
            {
                let parent = .nodeById(node.parentId)
                if not parent or not parent.isDirectory()
                {
                    fail volumeError(.Corrupted)
                }
            }
        }

        if not .nextNodeId or .nextNodeId <= maximumNodeId
        {
            fail volumeError(.Corrupted)
        }

        try .rebuildFreeList()
    }

    // Reads the node table out of a decrypted metadata image.
    mtd loadNodes(image: [..] const u8) fail
        where ends .nodes
        where ends .nodeLookup.byId
        where ends .nodeLookup.byParent
        where ends .nodeLookup.childLists
        where ends .nodeLookup.siblings
    {
        var reader    = ByteStream.openRead(image)
        let nodeCount = try reader.readLittleEndian!{u64}()
        if not nodeCount or nodeCount > MaximumNodeCount
        {
            fail volumeError(.Corrupted)
        }

        .nodes.reserve(nodeCount)
        for _ in nodeCount
        {
            let node      = try Node.deserialize(ref reader, .blockCount)
            let nodeIndex = .nodes.count
            .nodes.add(#move node)
            if not .nodeLookup.add(ref .nodes[nodeIndex], nodeIndex)
            {
                fail volumeError(.Corrupted)
            }
        }
    }

    // Derives the free list from what is actually referenced.
    //
    // Storing it would make the header grow with fragmentation, and would make
    // every journal record have to describe extents it does not own. The
    // complement of the referenced blocks is the same answer and cannot drift.
    mtd rebuildFreeList() fail
        where ends .blocks.free
        where ends .blocks.deferredFree
    {
        var used: BitArray
        used.resize(.blockCount)

        for page in .metadataPages
        {
            if page >= .blockCount or used.get(page)
            {
                fail volumeError(.Corrupted)
            }

            used.set(page, true)
        }

        for node in .nodes
        {
            for mapping in node.blocks
            {
                if mapping.physical >= .blockCount or
                   not mapping.count or
                   mapping.count > .blockCount - mapping.physical
                {
                    fail volumeError(.Corrupted)
                }

                for physical in mapping.physical until mapping.physical + mapping.count
                {
                    if used.get(physical)
                    {
                        fail volumeError(.Corrupted)
                    }

                    used.set(physical, true)
                }
            }
        }

        .blocks.rebuild(ref used, .blockCount)
    }

    // Reads the record of block `physical` and decrypts it into `destination`, failing as
    // corrupted when it was not sealed as a record of `kind` at that block.
    mtd readRecord(physical: u64, kind: u32, destination: [..] u8) fail
        where lends destination
    {
        Swag.assert(destination.count == BlockSize)
        var record: [BlockRecordSize] u8
        scope
        {
            Sync.scopedLock(ref .ioLock)
            if not (try .file.readExactAt(DataOffset + physical * BlockRecordSize, record))
            {
                fail volumeError(.Io)
            }
        }

        let nonce      = record[0 until Crypto.NonceSize]
        let ciphertext = record[Crypto.NonceSize until Crypto.NonceSize + BlockSize]
        let tag        = record[Crypto.NonceSize + BlockSize until BlockRecordSize]
        if not (try Crypto.open(ref .keys, kind, physical, nonce, ciphertext, tag, destination))
        {
            fail volumeError(.Corrupted)
        }
    }

    // Reads the metadata page stored at block `physical`.
    mtd readMetadataPage(physical: u64, destination: [..] u8) fail
        where lends destination
    {
        try .readRecord(physical, MetadataPageKind, destination)
    }

    // Encrypts a metadata page under a fresh nonce and stores it at block `physical`.
    mtd writeMetadataPage(physical: u64, source: [..] const u8) fail
    {
        Swag.assert(source.count == BlockSize)
        var record: [BlockRecordSize] u8
        let nonce      = record[0 until Crypto.NonceSize]
        let ciphertext = record[Crypto.NonceSize until Crypto.NonceSize + BlockSize]
        let tag        = record[Crypto.NonceSize + BlockSize until BlockRecordSize]
        try Crypto.seal(ref .keys, MetadataPageKind, physical, source, nonce, ciphertext, tag)
        Sync.scopedLock(ref .ioLock)
        try .file.writeAllAt(DataOffset + physical * BlockRecordSize, record)
    }

    // Writes a full checkpoint: the metadata image into fresh pages, then the
    // header into whichever slot is not active.
    //
    // Nothing that the previous checkpoint still needs is released until the new
    // header is on disk, so an interrupted checkpoint leaves the previous one
    // entirely usable.
    mtd checkpoint() fail
        where ends .blocks.free
        where ends .blocks.deferredFree
        where ends .metadataPages
        where ends .metadataTouched
        where ends .removed
        where ends .touched
        where ends .metadataTouchedSet
        where ends .touchedSet
    {
        try .requireWritable()
        if not .dirty
        {
            return
        }

        if .sequence >= Swag.U64.Max - 1
        {
            fail volumeError(.DiskFull)
        }

        var previousPages: Array!{u64}
        previousPages.add(.metadataPages.toSlice())
        var previousFree: Array!{FreeExtent}
        previousFree.add(.blocks.free.toSlice())
        let previousFreeBlocksCount = .blocks.freeBlocksCount
        let previousMetadataSize    = .metadataSize
        let previousSequence        = .sequence

        var committed = false
        defer
        {
            if not committed
            {
                .blocks.free   = #move previousFree
                .blocks.freeBlocksCount = previousFreeBlocksCount
                .metadataPages = #move previousPages
                .metadataSize  = previousMetadataSize
                .sequence      = previousSequence
            }
        }

        var image = .serializeNodes()
        defer Core.Crypto.secureClear(image.toSlice())
        let imageSize = image.count
        var pageCount = imageSize / BlockSize
        if imageSize % BlockSize
        {
            pageCount += 1
        }

        if pageCount > Swag.U64.Max / BlockSize
        {
            fail volumeError(.DiskFull)
        }

        image.resize(pageCount * BlockSize)

        // The pages are allocated before anything is released, so a checkpoint
        // never writes over a block the previous one still needs.
        var pages: Array!{u64}
        pages.reserve(pageCount)
        for _ in pageCount
        {
            pages.add(try .blocks.allocate())
        }

        for page, i in pages
        {
            try .writeMetadataPage(page, image[i * BlockSize until (i + 1) * BlockSize])
        }

        .metadataPages = #move pages
        .metadataSize  = imageSize
        .sequence      += 1

        let slot  = 1_u32 - .activeSlot
        var plain = try .serializeHeader()
        defer Core.Crypto.secureClear(plain.toSlice())
        try .writeFramedRecord(HeaderAreaOffset + slot * HeaderSlotSize, HeaderSlotSize, HeaderLocatorKind, HeaderKind, slot, plain.toSlice())

        // The header is durable, so the blocks the previous checkpoint held can
        // finally go back to the free list.
        for page in previousPages
        {
            .blocks.release(page)
        }

        .blocks.publishDeferred()
        .blocks.completeCommit()

        .checkpointAt = .sequence
        .activeSlot   = slot
        .clearPending()
        .dirty    = false
        committed = true
    }

    // Writes one locator-prefixed, sealed record into a fixed-size area.
    //
    // The locator is key-dependent, so the area carries no signature a scanner
    // could recognize, and the padding is random so two writes of the same
    // record never look alike.
    mtd writeFramedRecord(offset, area: u64, locatorKind, recordKind: u32, recordId: u64, plain: [..] const u8) fail
    {
        let used = HeaderRecordPrefixSize + plain.count + Crypto.TagSize
        if used > area
        {
            fail volumeError(.DiskFull)
        }

        // Only the bytes the record occupies are written. The rest of the area
        // still holds the noise the container was created with, or an older
        // record's ciphertext, and rewriting it every time would cost a full
        // slot of random bytes per checkpoint for nothing.
        var record: Array!{u8}
        record.resize(used)

        var locator = try Crypto.recordLocator(.keys.locator, locatorKind, recordId)
        defer Core.Crypto.secureClear(locator)
        Slice.copy(record[until HeaderLocatorCheckSize], locator[until HeaderLocatorCheckSize])
        Crypto.store32(record[HeaderLocatorCheckSize until HeaderLocatorCheckSize + 4], cast(u32, plain.count) ^ Crypto.load32(locator[HeaderLocatorCheckSize until HeaderLocatorCheckSize + 4]))

        // The ciphertext goes to the tasks of the seal, so that it is cut apart from what is beside it.
        let head       = Swag.splitAt(record.toSlice(), HeaderRecordPrefixSize)
        let body       = Swag.splitAt(head.after, plain.count)
        let nonce      = head.before[Crypto.RecordLocatorSize until HeaderRecordPrefixSize]
        let ciphertext = body.before
        let tag        = body.after
        try Crypto.seal(ref .keys, recordKind, recordId, plain, nonce, ciphertext, tag)
        Sync.scopedLock(ref .ioLock)
        try .file.writeAllAt(offset, record.toSlice())
        try .file.flush()
    }

    // Reads a record written by `writeFramedRecord`. An empty result means the
    // area holds no record for this key.
    mtd readFramedRecord(offset, _: u64, locatorKind, recordKind: u32, recordId, maximumPlain: u64)->Array!{u8} fail
    {
        var result: #returntype

        var prefix: [Crypto.RecordLocatorSize] u8
        if not (try .file.readExactAt(offset, prefix))
        {
            return result
        }

        var locator = try Crypto.recordLocator(.keys.locator, locatorKind, recordId)
        defer Core.Crypto.secureClear(locator)
        if not Core.Crypto.constantTimeEqual(prefix[until HeaderLocatorCheckSize], locator[until HeaderLocatorCheckSize])
        {
            return result
        }

        let plainSize = Crypto.load32(prefix[HeaderLocatorCheckSize until HeaderLocatorCheckSize + 4]) ^ Crypto.load32(locator[HeaderLocatorCheckSize until HeaderLocatorCheckSize + 4])
        if not plainSize or plainSize > maximumPlain
        {
            return result
        }

        var record: Array!{u8}
        record.resize(Crypto.NonceSize + plainSize + Crypto.TagSize)
        if not (try .file.readExactAt(offset + #sizeof(prefix), record.toSlice()))
        {
            return result
        }

        var plain: Array!{u8}
        plain.resize(plainSize)
        let nonce      = record[0 until Crypto.NonceSize]
        let ciphertext = record[Crypto.NonceSize until Crypto.NonceSize + plainSize]
        let tag        = record[Crypto.NonceSize + plainSize until record.count]
        if not (try Crypto.open(ref .keys, recordKind, recordId, nonce, ciphertext, tag, plain.toSlice()))
        {
            return result
        }

        result = #move plain
        return result
    }

    // Serializes the node table. This is the only thing the metadata image
    // holds; the scalars live in the header and the free list is derived.
    mtd serializeNodes()->Array!{u8}
    {
        var result: #returntype
        var writer = ByteStream.openWrite(ref result)
        writer.writeLittleEndian(.nodes.count)
        for node in .nodes
        {
            node.serialize(ref writer)
        }

        return result
    }

    // Records that `id` changed. The next `commit` folds every touched node into
    // one journal record.
    mtd touch(id: u64)
        where ends .touched
        where ends .metadataTouched
        where ends .touchedSet
    {
        .dirty = true
        if .metadataTouchedSet.contains(id)
        {
            .metadataTouchedSet.remove(id)
            for value, i in .metadataTouched
            {
                if value == id
                {
                    .metadataTouched.removeAtOrdered(i)
                    break
                }
            }
        }

        if not .touchedSet.contains(id)
        {
            .touchedSet.add(id)
            .touched.add(id)
        }
    }

    // Records a namespace, attribute, or timestamp change without serializing the file's data map.
    mtd touchMetadata(id: u64)
        where ends .metadataTouched
        where ends .metadataTouchedSet
    {
        .dirty = true
        if .touchedSet.contains(id) or .metadataTouchedSet.contains(id)
        {
            return
        }

        .metadataTouchedSet.add(id)
        .metadataTouched.add(id)
    }

    // Records that `id` was deleted, and withdraws any pending change to it.
    mtd drop(id: u64)
        where ends .removed
        where ends .metadataTouched
        where ends .touched
    {
        .dirty = true
        if .touchedSet.contains(id)
        {
            .touchedSet.remove(id)
            for value, i in .touched
            {
                if value == id
                {
                    .touched.removeAtOrdered(i)
                    break
                }
            }
        }

        if .metadataTouchedSet.contains(id)
        {
            .metadataTouchedSet.remove(id)
            for value, i in .metadataTouched
            {
                if value == id
                {
                    .metadataTouched.removeAtOrdered(i)
                    break
                }
            }
        }

        .removed.add(id)
    }

    // Records that a volume-wide value changed, such as the label or the next
    // node identifier.
    mtd touchScalars()
    {
        .scalarsDirty = true
        .dirty        = true
    }

    // Forgets every pending change, once committed or abandoned.
    mtd clearPending()
        where ends .metadataTouched
        where ends .removed
        where ends .touched
        where ends .metadataTouchedSet
        where ends .touchedSet
    {
        .touched.clear()
        .touchedSet.clear()
        .metadataTouched.clear()
        .metadataTouchedSet.clear()
        .removed.clear()
        .scalarsDirty = false
    }

    mtd hasPendingChanges()->bool => not .touched.isEmpty() or
                                     not .metadataTouched.isEmpty() or
                                     not .removed.isEmpty() or
                                     .scalarsDirty

    // Makes every pending change durable.
    //
    // The common path appends one journal record, which is a single small write
    // whatever the size of the node table. A checkpoint happens only when the
    // journal is full, when the change is too large to fit one record, or when
    // the volume closes.
    mtd commit() fail
        where ends .blocks.deferredFree
        where ends .blocks.free
        where ends .metadataPages
        where ends .metadataTouched
        where ends .removed
        where ends .touched
        where ends .metadataTouchedSet
        where ends .touchedSet
    {
        try .requireWritable()
        if not .dirty
        {
            return
        }

        if not .hasPendingChanges()
        {
            return try .checkpoint()
        }

        if .sequence - .checkpointAt >= JournalCapacity
        {
            return try .checkpoint()
        }

        if .sequence >= Swag.U64.Max - 1
        {
            fail volumeError(.DiskFull)
        }

        var upserted: Array!{*Node}
        upserted.reserve(.touched.count)
        for id in .touched
        {
            let node = .nodeById(id)
            if node
            {
                upserted.add(node)
            }
        }

        var metadata: Array!{*Node}
        metadata.reserve(.metadataTouched.count)
        for id in .metadataTouched
        {
            let node = .nodeById(id)
            if node
            {
                metadata.add(node)
            }
        }

        var plain = JournalRecord.encode(.sequence + 1, .nextNodeId, .label, .removed.toSlice(), upserted.toSlice(), metadata.toSlice())
        defer Core.Crypto.secureClear(plain.toSlice())

        // A change that does not fit one record is rare — a file with a very
        // fragmented block map, or a large security descriptor. Rewriting the
        // whole image is the honest answer rather than a second record format.
        if plain.count > JournalPlainSize
        {
            return try .checkpoint()
        }

        let sequence = .sequence + 1
        try .writeFramedRecord(JournalAreaOffset + (sequence % JournalCapacity) * JournalRecordSize,
                               JournalRecordSize,
                               JournalLocatorKind,
                               JournalKind,
                               sequence % JournalCapacity,
                               plain.toSlice())
        .sequence = sequence

        // The record that dropped these blocks is durable, so they are genuinely
        // unreferenced now. Holding them back until the next checkpoint would
        // make a busy volume report itself full while it still has room.
        .blocks.publishDeferred()
        .blocks.completeCommit()
        .clearPending()
    }

    // Applies the consecutive journal records written after the checkpoint that was just loaded.
    //
    // A sequence owns `sequence % JournalCapacity`, so replay starts at the one slot that can
    // follow the checkpoint and stops at the first missing, damaged, stale, or misplaced record.
    // Besides rejecting a record in the wrong slot, this keeps a clean mount from decrypting all
    // 256 stale records left behind by earlier checkpoints.
    mtd replayJournal() fail
        where ends .nodes
        where ends .label
        where ends .nodeLookup.byId
        where ends .nodeLookup.byParent
        where ends .nodeLookup.childLists
        where ends .nodeLookup.siblings
    {
        #static if #command == Swag.CompilerCommand.Test
        {
            .journalRecordsRead = 0
        }

        var expected = .checkpointAt + 1
        for _ in JournalCapacity
        {
            let slot = expected % JournalCapacity
            #static if #command == Swag.CompilerCommand.Test
            {
                .journalRecordsRead += 1
            }

            let plain = try .readFramedRecord(JournalAreaOffset + slot * JournalRecordSize,
                                              JournalRecordSize,
                                              JournalLocatorKind,
                                              JournalKind,
                                              slot,
                                              JournalPlainSize)
            if plain.isEmpty()
            {
                break
            }

            var decodeErrorOutcome: Swag.Error
            var record: #decltype(expect JournalRecord.decode(plain.toSlice(), .blockCount))
            catch { record = try JournalRecord.decode(plain.toSlice(), .blockCount) } into decodeErrorOutcome
            let decodeError = decodeErrorOutcome.value()
            if decodeError != null or record.sequence != expected
            {
                break
            }

            if record.sequence == Swag.U64.Max
            {
                fail volumeError(.Corrupted)
            }

            try .applyJournal(record)
            .sequence = record.sequence
            expected  += 1
        }

        .dirty = .sequence != .checkpointAt
    }

    // Replays one journal record: removes, replaces, and patches the nodes it names.
    mtd applyJournal(record: *const JournalRecord) fail
        where ends .nodes
        where ends .label
        where ends .nodeLookup.byId
        where ends .nodeLookup.byParent
        where ends .nodeLookup.childLists
        where ends .nodeLookup.siblings
    {
        for id in record.removed
        {
            let index = .nodeIndex(id)
            if index != Swag.U64.Max
            {
                .removeNodeAt(index)
            }
        }

        for node in record.upserted
        {
            let index = .nodeIndex(node.id)
            if index != Swag.U64.Max
            {
                .removeNodeAt(index)
            }
            else if .nodes.count >= MaximumNodeCount
            {
                fail volumeError(.Corrupted)
            }

            var copy   = deref node
            let target = .nodes.count
            .nodes.add(#move copy)
            if not .nodeLookup.add(ref .nodes[target], target)
            {
                fail volumeError(.Corrupted)
            }
        }

        for patch in record.metadata
        {
            let node = .nodeById(patch.id)
            if not node
            {
                fail volumeError(.Corrupted)
            }

            if patch.id != RootNodeId
            {
                let parent = .nodeById(patch.parentId)
                if not parent or
                   not parent.isDirectory() or
                   not .nodeLookup.changeParent(node, patch.parentId, patch.name)
                {
                    fail volumeError(.Corrupted)
                }
            }

            node.attributes     = patch.attributes
            node.creationTime   = patch.creationTime
            node.lastAccessTime = patch.lastAccessTime
            node.lastWriteTime  = patch.lastWriteTime
            node.changeTime     = patch.changeTime
        }

        .nextNodeId = record.nextNodeId
        .label      = record.label
    }
}
