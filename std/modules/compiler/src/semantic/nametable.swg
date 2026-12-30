#global internal
#global namespace Semantic

using Core

// Refers to an interned name; zero is the empty name.
alias NameId = u32

// The name of the receiver, which every table holds first since most expressions look for it.
const ReceiverName: NameId = 1

// Gives equal names the same number, so that the rest of the analysis compares numbers.
struct NameTable
{
    private
    {
        text:    Array!{u8}      // Characters of every name, one after the other
        starts:  Array!{u32}     // Start of each name in `text`, then the end of the last one
        hashes:  Array!{u32}     // Hash of each name
        buckets: Array!{u32}     // Open-addressed table of names, whose count is a power of two
    }
}

impl NameTable
{
    private const InitialBuckets = 256_u64

    // Forgets every name and keeps the storage.
    mtd clear()
        where ends .buckets
        where ends .hashes
        where ends .starts
    {
        .text.clear()
        .starts.clear()
        .hashes.clear()
        .buckets.resize(InitialBuckets)
        .buckets.fill(0)
        .starts.add(0)
        .starts.add(0)
        .hashes.add(0)
        discard .intern("me")
    }

    // Returns the number of `name`, adding it the first time.
    mtd intern(name: string)->NameId
        where ends .buckets
        where ends .hashes
        where ends .starts
    {
        if name.count == 0
        {
            return 0
        }

        let hash = Hash.hash32(name)
        let slot = .slotOf(name, hash)
        if .buckets[slot] != 0
        {
            return .buckets[slot]
        }

        let id = cast(u32, .hashes.count)
        .hashes.add(hash)
        .text.add(cast([..] const u8, name))
        .starts.add(cast(u32, .text.count))
        .buckets[slot] = id
        if .hashes.count * 2 > .buckets.count
        {
            .grow()
        }

        return id
    }

    // Returns the number of `name`, or zero when nothing has this name.
    mtd const find(name: string)->NameId
        where never writes
    {
        return .buckets[.slotOf(name, Hash.hash32(name))]
    }

    // Returns the bucket of `name`, or the free one that would receive it.
    private mtd const slotOf(name: string, hash: u32)->u64
        where never writes
    {
        let mask = .buckets.count - 1
        var slot = hash & mask
        while .buckets[slot] != 0
        {
            let id = .buckets[slot]
            if .hashes[id] == hash and .get(id) == name
            {
                return slot
            }

            slot = (slot + 1) & mask
        }

        return slot
    }

    // Returns the text of a name, valid until the next one is added.
    mtd const get(id: NameId)->string
        where never writes
    {
        let start = .starts[id]
        return Swag.makeString(.text.storage() + start, cast(u64, .starts[id + 1] - start))
    }

    private mtd grow()
    {
        let count = .buckets.count * 2
        .buckets.resize(count)
        .buckets.fill(0)
        for id in 1 until cast(u32, .hashes.count)
        {
            var slot = .hashes[id] & (count - 1)
            while .buckets[slot] != 0
            {
                slot = (slot + 1) & (count - 1)
            }

            .buckets[slot] = id
        }
    }
}
