#global internal

using Core

// Constants that passes write as they record, for their shaders to read through the buffer table.
//
// A record holds what every draw of a pass reads and push constants cannot carry, such as the
// frame constants of the forward shaders: at most [[GraphRecords.RecordBytes]] bytes. Each part of
// a pass has the number of record slots declared for it in a buffer of upload memory, so jobs
// recording parts in parallel never share a slot. Every slot has its own buffer table entry
// and a shader reads its record at index zero whatever its type.
// The graph flushes the slots between the recording and the submission. A buffer is written again
// only once the submissions of the execution that last wrote it are complete; until then, the
// next execution takes another.
#[Swag.NoCopy]
struct GraphRecords
{
    buffers: Array!{GraphRecordBuffer}
    current: u64             // One more than the buffer of the execution in progress, zero for none.
    ranges:  Array!{GraphRecordRange}     // One reserved range per command list.
}

// The slots one recording job may write and the number it did write.
struct GraphRecordRange
{
    first:      u64
    capacity:   u32
    written:    u32
    overflowed: bool
}

// One buffer of record slots, with an entry per slot.
struct GraphRecordBuffer
{
    buffer:  BufferHandle
    bytes:   [..] u8 = []
    entries: Array!{Descriptor}
    tickets: Array!{SubmitTicket}     // Submissions of the last execution that wrote the buffer.
}

impl GraphRecords
{
    // Bytes of one record slot, which every buffer table entry the shaders read starts on.
    const RecordBytes = 1024_u64

    mtd opDrop()
    {
        Swag.assert(.buffers.isEmpty(), "release the graph records before dropping them")
    }

    // Gives live lists the slots their passes reserved, backed by an idle upload buffer.
    mtd begin(device: IDevice, passes: [..] const GraphPassEntry, lists: u64) fail
        where ends .ranges
    {
        .current = 0
        .ranges.clear()
        .ranges.resize(lists)
        var slots = 0_u64
        var limit = 0_u64
        for pass in passes where pass.live and pass.recordSlots and pass.listCount
        {
            if not slots
            {
                let descriptors = device.features().maxBindlessBuffers
                limit = descriptors ? descriptors - 1 : 0     // The descriptor table reserves index zero.
            }

            let reservation = cast(u64, pass.listCount) * pass.recordSlots
            if reservation > limit - slots
            {
                let message = Format.toString("render graph pass '%' brings the record reservation to % slots, above the limit of %",
                                              pass.name, slots + reservation, limit)
                fail Errors.BadParameterError{Errors.mkString(message)}
            }

            for part in pass.listCount
            {
                .ranges[pass.firstList + part] = {first: slots, capacity: pass.recordSlots}
                slots += pass.recordSlots
            }
        }

        if not slots
        {
            return
        }

        for ref owned, index in .buffers
        {
            var idle = true
            for ticket in owned.tickets where not device.isComplete(ticket)
            {
                idle = false
                break
            }

            if not idle
            {
                continue
            }

            if owned.entries.count < slots
            {
                owned.release(device)
                try owned.create(device, slots)
            }

            .current = index + 1
            return
        }

        .buffers.add({})
        try .buffers.backPtr().create(device, slots)
        .current = .buffers.count
    }

    // Writes the next slot for `list`, returning zero if it exceeded the declared range.
    // The graph rejects that execution before submitting any of its commands.
    mtd const write!{T}(list: u64, value: T)->u32
    {
        #assert(#sizeof(T) <= RecordBytes)
        let range = (unwrap .ranges.buffer) + list
        if range.written >= range.capacity
        {
            range.overflowed = true
            return 0
        }

        let slot  = range.first + range.written
        let owned = ref .buffers[.current - 1]
        Memory.copy(owned.bytes.buffer + slot * RecordBytes, ref value, #sizeof(T))
        range.written += 1
        return owned.entries[slot].index
    }

    // Checks every recorder's reservation and flushes the envelope of the slots it wrote.
    mtd flush(device: IDevice, passes: [..] const GraphPassEntry) fail
    {
        var first = Swag.U64.Max
        var end   = 0_u64
        for range, list in .ranges
        {
            if range.overflowed
            {
                for pass in passes where pass.live and list >= pass.firstList and list - pass.firstList < pass.listCount
                {
                    let part    = list - pass.firstList + 1
                    let message = Format.toString("render graph pass '%' exceeded its reservation of % records for list %", pass.name, range.capacity, part)
                    fail Errors.BadParameterError{Errors.mkString(message)}
                }

                fail Errors.BadParameterError{"a graph pass wrote more records than it reserved"}
            }

            if range.written
            {
                first = Math.min(first, range.first)
                end   = Math.max(end, range.first + range.written)
            }
        }

        if end > first
        {
            let owned = ref .buffers[.current - 1]
            try device.flushBuffer(owned.buffer, first * RecordBytes, (end - first) * RecordBytes)
        }
    }

    // Remembers that the submissions `tickets` read the records of the execution.
    mtd finish(tickets: [..] const SubmitTicket)
    {
        if .current
        {
            let owned = ref .buffers[.current - 1]
            owned.tickets.clear()
            owned.tickets.add(tickets)
            .current = 0
        }
    }

    // Releases every buffer.
    mtd release(device: IDevice)
        where ends .buffers
    {
        for ref owned in .buffers
        {
            owned.release(device)
        }

        .buffers.clear()
        .ranges.clear()
        .current = 0
    }
}

impl GraphRecordBuffer
{
    mtd create(device: IDevice, slots: u64) fail
        where ends .entries
    {
        try Gpu.requireFreeDescriptors(device, .Buffer, slots)
        let size = slots * GraphRecords.RecordBytes
        .buffer = try device.createBuffer(BufferDesc{size: size, usage: .Storage, memory: .Upload}, [])
        defer #fail .release(device)
        .bytes = try device.mapBuffer(.buffer)
        for slot in slots
        {
            .entries.add(try device.createBufferDescriptor(.buffer, slot * GraphRecords.RecordBytes, GraphRecords.RecordBytes))
        }
    }

    mtd release(device: IDevice)
    {
        for entry in .entries
        {
            device.destroyDescriptor(entry)
        }

        device.destroyBuffer(.buffer)
        .entries.clear()
        .tickets.clear()
        .buffer = {}
        .bytes  = []
    }
}
