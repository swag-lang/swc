#global internal
#global namespace Shading

// Each view owns both partitions. The first is for camera samples, the second is for
// masked shadows and indirect hits. Saturating either partition cannot consume the other.
const VirtualFeedbackCapacity = 1024_u32
const VirtualFeedbackPartitionWords = 1 + VirtualFeedbackCapacity * 2
const VirtualFeedbackWords = 2 * VirtualFeedbackPartitionWords

func recordVirtualPage(descriptor, page, partition: u32)
{
    if descriptor == 0 or page == 0
    {
        return
    }

    let words = Swag.Shader.coherentBuffer!{u32}(TableSet, BufferTable, descriptor)
    let base = partition * VirtualFeedbackPartitionWords
    let mask = VirtualFeedbackCapacity - 1
    let hash = (page ^ (page >> 16)) * 0x9E3779B1_u32
    for attempt in 8_u32
    {
        let slot = base + 1 + ((hash + attempt) & mask) * 2
        let previous = Swag.Shader.atomicCompareExchange(ref words[slot], 0, page)
        if previous == 0 or previous == page
        {
            discard Swag.Shader.atomicAdd(ref words[slot + 1], 1)
            return
        }
    }

    discard Swag.Shader.atomicAdd(ref words[base], 1)
}
