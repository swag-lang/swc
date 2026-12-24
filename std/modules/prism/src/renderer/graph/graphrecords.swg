#global internal

using Core

// Constants that passes write as they record, for their shaders to read through the buffer table.
//
// A record holds what every draw of a pass reads and push constants cannot carry, such as the
// frame constants of the forward shaders: at most [[GraphRecords.RecordBytes]] bytes. Each part of
// a pass that the execution records has [[GraphRecords.RecordsPerPart]] record slots of its own in
// a buffer of upload memory, so that the jobs recording parts in parallel never share one, and
// each slot has its own buffer table entry, so that a shader reads its record at index zero
// whatever its type.
// The graph flushes the slots between the recording and the submission. A buffer is written again
// only once the submissions of the execution that last wrote it are complete; until then, the
// next execution takes another.
#[Swag.NoCopy]
struct GraphRecords
{
    buffers: Array!{GraphRecordBuffer}
    current: u64             // One more than the buffer of the execution in progress, zero for none.
    slots:   u64             // Slots of the execution.
    bases:   Array!{u32}     // First slot of the part each list of the execution is recording.
    counts:  Array!{u32}     // Records written by that part.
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

    // Records one part of a pass writes at most.
    const RecordsPerPart = 4_u32

    mtd opDrop()
    {
        Swag.assert(.buffers.isEmpty(), "release the graph records before dropping them")
    }

    // Takes a buffer with slots for `parts` parts of passes, recorded into `lists` command lists,
    // that no submitted work still reads.
    mtd begin(device: IDevice, parts, lists: u64) fail
    {
        .current = 0
        .bases.clear()
        .counts.clear()
        .bases.resize(lists)
        .counts.resize(lists)
        let slots = parts * RecordsPerPart
        .slots = slots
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
        .current = .buffers.count
        try .buffers.backPtr().create(device, slots)
    }

    // Starts part `part` of the execution's parts in the list at `list`.
    mtd startPart(list: u64, part: u32)
    {
        if list < .bases.count
        {
            .bases[list]  = part * RecordsPerPart
            .counts[list] = 0
        }
    }

    // Writes `value` into the next slot of the part the list at `list` records, and returns the
    // buffer table entry that names it.
    mtd const write!{T}(list: u64, value: T)->u32
    {
        #assert(#sizeof(T) <= RecordBytes)
        Swag.assert(.current != 0, "records are written once the declarations reserved them")
        let count = (unwrap .counts.buffer) + list
        let slot  = cast(u64, .bases[list]) + deref count
        if .current == 0 or deref count >= RecordsPerPart or slot >= .slots
        {
            Swag.panic("a part of a pass writes more records than the graph keeps for it", #curlocation)
        }

        let owned = ref .buffers[.current - 1]
        Memory.copy(owned.bytes.buffer + slot * RecordBytes, ref value, #sizeof(T))
        deref count += 1
        return owned.entries[slot].index
    }

    // Makes the records of the execution visible to the submissions that follow.
    mtd flush(device: IDevice) fail
    {
        if .current
        {
            let owned = ref .buffers[.current - 1]
            try device.flushBuffer(owned.buffer, 0, .slots * RecordBytes)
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
        .bases.clear()
        .counts.clear()
        .current = 0
    }
}

impl GraphRecordBuffer
{
    mtd create(device: IDevice, slots: u64) fail
        where ends .entries
    {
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
