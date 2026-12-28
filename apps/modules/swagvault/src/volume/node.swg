#global #[Swag.StrictSafety]

using Core

// One run of consecutive file blocks stored in consecutive container blocks.
struct BlockMapping
{
    logical:  u64     // First block of the run, counted from the start of the file.
    physical: u64     // Container block that holds it.
    count:    u64     // Number of blocks in the run.
}

// One file or directory of the volume namespace, with the block map of its contents.
struct Node
{
    id:             u64
    parentId:       u64
    name:           String
    attributes:     u32
    size:           u64
    creationTime:   u64
    lastAccessTime: u64
    lastWriteTime:  u64
    changeTime:     u64
    blocks:         Array!{BlockMapping}
    security:       Array!{u8}
}

impl Node
{
    mtd const isDirectory()->bool => (.attributes & FileAttributeDirectory) != 0

    // Returns the index of the first mapping that ends after `logical`, and whether that mapping
    // contains it. When it does not, `index` is where a mapping for `logical` would be inserted.
    mtd blockSearch(logical: u64)->struct {found: bool, index: u64}
    {
        var low  = 0_u64
        var high = .blocks.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .blocks[middle].logical + .blocks[middle].count <= logical
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return {found: low < .blocks.count and .blocks[low].logical <= logical, index: low}
    }

    // Adds one mapping while preserving the canonical coalesced representation.
    mtd appendMapping(mapping: BlockMapping)
        where ends .blocks
    {
        if not mapping.count
        {
            return
        }

        if not .blocks.isEmpty()
        {
            let previous = .blocks.backPtr()
            if previous.logical + previous.count == mapping.logical and previous.physical + previous.count == mapping.physical
            {
                previous.count += mapping.count
                return
            }
        }

        .blocks.add(mapping)
    }

    // Replaces a logical range with one physical run and defers the old physical ranges until
    // the metadata commit makes the new mapping durable.
    mtd replaceBlockRun(blocks: *BlockAllocator, logical, physical, count: u64)
        where ends blocks.deferredFree
        where ends .blocks
    {
        Swag.assert(count != 0 and logical <= Swag.U64.Max - count)
        let end = logical + count
        var updated: Array!{BlockMapping}
        updated.reserve(.blocks.count + 2)
        var inserted = false

        for mapping in .blocks
        {
            let mappingEnd = mapping.logical + mapping.count
            if mappingEnd <= logical
            {
                updated.add(deref mapping)
                continue
            }

            if mapping.logical >= end
            {
                if not inserted
                {
                    updated.add(BlockMapping{logical, physical, count})
                    inserted = true
                }

                updated.add(deref mapping)
                continue
            }

            if mapping.logical < logical
            {
                updated.add(BlockMapping{mapping.logical, mapping.physical, logical - mapping.logical})
            }

            let overlapFirst = Math.max(mapping.logical, logical)
            let overlapEnd   = Math.min(mappingEnd, end)
            blocks.deferReleaseRun(mapping.physical + overlapFirst - mapping.logical, overlapEnd - overlapFirst)

            if mappingEnd > end
            {
                if not inserted
                {
                    updated.add(BlockMapping{logical, physical, count})
                    inserted = true
                }

                updated.add(BlockMapping{end, mapping.physical + end - mapping.logical, mappingEnd - end})
            }
        }

        if not inserted
        {
            updated.add(BlockMapping{logical, physical, count})
        }

        .blocks.clear()
        for mapping in updated
        {
            .appendMapping(deref mapping)
        }
    }

    // Releases, at the next commit, the blocks past `newSize`.
    mtd trimBlocks(blocks: *BlockAllocator, newSize: u64)
        where ends blocks.deferredFree
        where ends .blocks
    {
        var keepBlocks = newSize / BlockSize
        if newSize % BlockSize
        {
            keepBlocks += 1
        }

        for index in reversed(.blocks.count)
        {
            let mapping = .blocks[index]
            if mapping.logical >= keepBlocks
            {
                blocks.deferReleaseRun(mapping.physical, mapping.count)
                .blocks.removeAtOrdered(index)
                continue
            }

            if mapping.logical + mapping.count > keepBlocks
            {
                let removed = mapping.logical + mapping.count - keepBlocks
                blocks.deferReleaseRun(mapping.physical + mapping.count - removed, removed)
                .blocks[index].count -= removed
            }

            break
        }
    }

    // Writes this node into a metadata image or a journal record. Both use the
    // same encoding, so a replayed node and a checkpointed one cannot disagree.
    mtd const serialize(writer: *ByteStream)
        where ends writer.writeBuffer.buffer
    {
        writer.writeLittleEndian(.id)
        writer.writeLittleEndian(.parentId)

        #[Swag.Trusted("'writeSizedString' accepts a text of the list that it writes in")]
        {
            writer.writeSizedString(.name)
        }

        writer.writeLittleEndian(.attributes)
        writer.writeLittleEndian(.size)
        writer.writeLittleEndian(.creationTime)
        writer.writeLittleEndian(.lastAccessTime)
        writer.writeLittleEndian(.lastWriteTime)
        writer.writeLittleEndian(.changeTime)
        writer.writeLittleEndian(cast(u32, .security.count))

        #[Swag.Trusted("'writeBytes' accepts bytes of the list that it writes in")]
        {
            writer.writeBytes(.security.toSlice())
        }

        writer.writeLittleEndian(.blocks.count)
        for mapping in .blocks
        {
            writer.writeLittleEndian(mapping.logical)
            writer.writeLittleEndian(mapping.physical)
            writer.writeLittleEndian(mapping.count)
        }
    }

    // Reads a node written by `serialize`.
    //
    // The plaintext is attacker-controlled once the password is known, so every
    // count that drives an allocation is checked against the container geometry
    // before it is used.
    func deserialize(reader: *ByteStream, blockCount: u64)->Node fail
    {
        with var result: #returntype
        {
            .id             = try reader.readLittleEndian!{u64}()
            .parentId       = try reader.readLittleEndian!{u64}()
            .name           = try reader.readSizedString(MaximumNameSize)
            .attributes     = try reader.readLittleEndian!{u32}()
            .size           = try reader.readLittleEndian!{u64}()
            .creationTime   = try reader.readLittleEndian!{u64}()
            .lastAccessTime = try reader.readLittleEndian!{u64}()
            .lastWriteTime  = try reader.readLittleEndian!{u64}()
            .changeTime     = try reader.readLittleEndian!{u64}()
        }

        let securitySize = try reader.readLittleEndian!{u32}()
        if securitySize > MaximumSecuritySize
        {
            fail volumeError(.Corrupted)
        }

        result.security.resize(securitySize)
        if securitySize
        {
            try reader.readBytes(result.security.toSlice())
        }

        let runCount = try reader.readLittleEndian!{u64}()
        if runCount > blockCount
        {
            fail volumeError(.Corrupted)
        }

        var mapped = 0_u64
        var previousLogical = 0_u64
        for _ in runCount
        {
            let logical  = try reader.readLittleEndian!{u64}()
            let physical = try reader.readLittleEndian!{u64}()
            let count    = try reader.readLittleEndian!{u64}()
            if not count or
               physical >= blockCount or
               count > blockCount - physical or
               count > blockCount - mapped or
               logical > Swag.U64.Max - count or
               (not result.blocks.isEmpty() and logical < previousLogical)
            {
                fail volumeError(.Corrupted)
            }

            result.appendMapping({logical, physical, count})
            previousLogical = logical + count
            mapped += count
        }

        if reader.isEof()
        {
            fail volumeError(.Corrupted)
        }

        return result
    }
}
