#global private

using Swag

// Header addresses spaced like host reservations must use every shard, even with larger alignments.
#test
{
    var allocator: Allocator
    for stride in [65536_u64, 262144, 1048576, 4194304, 33554432, 1073741824]
    {
        var used: [AllocatorHeaderShardCount] bool
        for i in 64_u32
        {
            let header = cast(*AllocatorHeader, ((i + 1) * stride))
            let shard  = allocator.shardOf(header)
            for j in AllocatorHeaderShardCount where shard == ref allocator.shards[j]
            {
                used[j] = true
            }
        }
        for present in used
        {
            Swag.require(present)
        }
    }
}
