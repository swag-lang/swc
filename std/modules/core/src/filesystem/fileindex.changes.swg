#global internal
#global namespace FileIndex
#global #[Swag.StrictSafety]

struct VolumeChanges
{
    updated: HashTable!{u64, VolumeName}
    deleted: HashSet!{u64}
}

impl VolumeChanges
{
    mtd set(name: #move VolumeName)
        where ends .updated
    {
        .deleted.remove(name.id)
        discard .updated.add(name.id, #move name)
    }

    mtd remove(id: u64)
        where ends .deleted
    {
        .updated.remove(id)
        .deleted.add(id)
    }

    mtd apply(records: *Array!{VolumeName}, checkpoint: maybe Checkpoint)->bool
        where ends records
        where ends .updated
        where records apart from me
    {
        if not .updated.count and .deleted.isEmpty()
        {
            return true
        }

        var next: u64
        for ref record, index in records
        {
            if index % 4096 == 0 and not checkIndexWork(checkpoint)
            {
                return false
            }

            if .deleted.contains(record.id)
            {
                continue
            }

            if let update = .updated.tryFind(record.id)
            {
                deref record = #move update.value
                .updated.remove(record.id)
            }

            if next != index
            {
                records[next] = #move deref record
            }

            next += 1
        }

        records.resize(next)
        for ref identity, update in .updated
        {
            discard identity
            records.add(#move deref update)
        }

        return true
    }
}
