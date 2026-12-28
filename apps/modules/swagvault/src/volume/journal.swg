#global #[Swag.StrictSafety]

using Core

// Scalar namespace data that can change without rewriting a file's block map or security data.
// Explorer renames and cleanup timestamps use this form so their cost does not depend on file size
// or fragmentation.
struct NodeMetadataPatch
{
    id:             u64
    parentId:       u64
    name:           String
    attributes:     u32
    creationTime:   u64
    lastAccessTime: u64
    lastWriteTime:  u64
    changeTime:     u64
}

// One metadata change, small enough to append instead of rewriting everything.
//
// Re-serializing the whole node table on every change would make populating a
// container quadratic in the number of files. A journal record describes only
// what changed, so a change costs one small write, and the full metadata image
// is rewritten at a checkpoint instead — every `JournalCapacity` records, or
// when the volume closes.
//
// Records are replayed in sequence order on top of the checkpoint they follow.
// A record that cannot be read stops the replay: everything after it belongs to
// an operation that never completed.
struct JournalRecord
{
    sequence:   u64     // Position in the single sequence shared with checkpoints.
    nextNodeId: u64
    label:      String
    removed:    Array!{u64}      // Nodes this change deleted.
    upserted:   Array!{Node}     // Nodes this change created or modified, in full.
    metadata:   Array!{NodeMetadataPatch}     // Namespace and timestamp-only changes.
}

impl JournalRecord
{
    // Encodes one change. `upserted` borrows the live nodes, so a record costs
    // no copy of a block map on the way out.
    func encode(sequence, nextNodeId: u64, label: string, removed: [..] const u64, upserted, metadata: [..] const (*Node))->Array!{u8}
    {
        var result: #returntype
        var writer = ByteStream.openWrite(ref result)

        writer.writeLittleEndian(sequence)
        writer.writeLittleEndian(nextNodeId)
        writer.writeSizedString(label)

        writer.writeLittleEndian(removed.count)
        for id in removed
        {
            writer.writeLittleEndian(id)
        }

        writer.writeLittleEndian(upserted.count)
        for node in upserted
        {
            node.serialize(ref writer)
        }

        writer.writeLittleEndian(metadata.count)
        for node in metadata
        {
            writer.writeLittleEndian(node.id)
            writer.writeLittleEndian(node.parentId)
            writer.writeSizedString(node.name)
            writer.writeLittleEndian(node.attributes)
            writer.writeLittleEndian(node.creationTime)
            writer.writeLittleEndian(node.lastAccessTime)
            writer.writeLittleEndian(node.lastWriteTime)
            writer.writeLittleEndian(node.changeTime)
        }

        return result
    }

    // Decodes one record. Every count is checked against the container geometry
    // before it drives an allocation, because the plaintext is
    // attacker-controlled once the password is known.
    func decode(plain: [..] const u8, blockCount: u64)->JournalRecord fail
    {
        var result: #returntype
        var reader = ByteStream.openRead(plain)

        result.sequence   = try reader.readLittleEndian!{u64}()
        result.nextNodeId = try reader.readLittleEndian!{u64}()
        result.label      = try reader.readSizedString(MaximumLabelSize)

        let removedCount = try reader.readLittleEndian!{u64}()
        if removedCount > MaximumNodeCount
        {
            fail volumeError(.Corrupted)
        }

        result.removed.reserve(removedCount)
        for _ in removedCount
        {
            result.removed.add(try reader.readLittleEndian!{u64}())
        }

        let upsertCount = try reader.readLittleEndian!{u64}()
        if upsertCount > MaximumNodeCount
        {
            fail volumeError(.Corrupted)
        }

        result.upserted.reserve(upsertCount)
        for _ in upsertCount
        {
            let node = try Node.deserialize(ref reader, blockCount)
            result.upserted.add(#move node)
        }

        // Records written before metadata patches were introduced end after the full-node list.
        // Keeping that form readable preserves every existing container.
        if reader.remainingBytes().count
        {
            let metadataCount = try reader.readLittleEndian!{u64}()
            if metadataCount > MaximumNodeCount
            {
                fail volumeError(.Corrupted)
            }

            result.metadata.reserve(metadataCount)
            for _ in metadataCount
            {
                with var patch: NodeMetadataPatch
                {
                    .id             = try reader.readLittleEndian!{u64}()
                    .parentId       = try reader.readLittleEndian!{u64}()
                    .name           = try reader.readSizedString(MaximumNameSize)
                    .attributes     = try reader.readLittleEndian!{u32}()
                    .creationTime   = try reader.readLittleEndian!{u64}()
                    .lastAccessTime = try reader.readLittleEndian!{u64}()
                    .lastWriteTime  = try reader.readLittleEndian!{u64}()
                    .changeTime     = try reader.readLittleEndian!{u64}()
                }

                result.metadata.add(#move patch)
            }
        }

        if reader.isEof()
        {
            fail volumeError(.Corrupted)
        }

        return result
    }
}
