#global if #command == Swag.CompilerCommand.Test
#global internal

using Swag

// A source that holds the reads it is given until the test completes them, for deterministic
// tests of the loader: latency is the number of `advance` calls a read waits, and a resource can
// be made to fail.
#[Swag.NoCopy]
struct FakeSource
{
    resources:   HashTable!{String, String}     // Content of each resource.
    failing:     HashTable!{String, bool}       // Resources whose reads fail.
    delays:      HashTable!{String, u32}        // Advances the reads of a resource wait, beyond `latency`.
    held:        Array!{FakeRead}
    latency:     u32                            // Advances a new read waits before it completes.
    submitted:   Array!{String}                 // Resource and offset of each read, in submission order.
    batches:     u32                            // Batches received.
    completions: maybe *Streaming.CompletionQueue
}

struct FakeRead
{
    read:      *Streaming.Read
    remaining: u32
}

impl FakeSource
{
    // Serves `content` under `name`.
    mtd add(name, content: string)
    {
        .resources.add(String.from(name), String.from(content))
    }

    // Makes every read of `name` fail.
    mtd failOn(name: string)
    {
        .failing.add(String.from(name), true)
    }

    // Makes every read of `name` wait `advances` more calls to `advance`.
    mtd delay(name: string, advances: u32)
    {
        .delays.add(String.from(name), advances)
    }

    // Returns the number of reads waiting.
    mtd const heldCount()->u64 => .held.count

    // Completes the reads whose latency ran out, in one batch.
    mtd advance()
    {
        var done: Array!{*Streaming.Read}
        var index = 0_u64
        while index < .held.count
        {
            if .held[index].remaining
            {
                .held[index].remaining -= 1
                index += 1
                continue
            }

            done.add(.held[index].read)
            .held.removeAtOrdered(index)
        }

        for read in done
        {
            .fill(read)
        }

        if let queue = .completions
        {
            queue.push(done.toSlice())
        }
    }

    // Completes every held read.
    mtd flush()
    {
        while .held.count
        {
            .advance()
        }
    }

    mtd fill(read: *Streaming.Read)
    {
        if .failing.contains(read.resource)
        {
            read.setFailed("injected failure")
            return
        }

        let entry = .resources.tryFind(read.resource)
        if not entry or read.offset + read.size > entry.value.length
        {
            read.setFailed("missing range")
            return
        }

        Memory.copy(read.destination.buffer, unwrap entry.value.buffer + read.offset, read.size)
    }
}

impl Streaming.ISource for FakeSource
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] *Streaming.Read, completions: *Streaming.CompletionQueue)
    {
        .completions = completions
        .batches += 1
        for read in reads
        {
            .submitted.add(Format.toString("%@%", read.resource, read.offset))
            .held.add(FakeRead{read, .latency + .delays.getOrDefault(read.resource, 0)})
        }
    }
}

// Returns the backends a file source can use on this host: threads always, the ring where the
// system has one.
func fileSourceBackends()->Array!{Streaming.FileSourceBackend}
{
    var result: #returntype
    result.add(.Threads)
    let probe = Streaming.FileSource.create()
    if probe.backend() == .Ring
    {
        result.add(.Ring)
    }

    return result
}

// Returns byte `index` of the content `patternFile` writes under `seed`.
func patternByte(seed, index: u64)->u8 => cast(u8, (index * 7 + (index >> 8) + seed * 31) & 0xFF)

// Writes a temporary file of `size` bytes of the pattern of `seed` and returns its path.
func patternFile(seed, size: u64)->String
{
    var bytes: Array!{u8}
    bytes.resize(size)
    for i in size
    {
        bytes[i] = patternByte(seed, i)
    }

    let result = CoreTests.makeFilesystemTestPath("filesource")
    expect File.writeAllBytes(result, bytes.toSlice())
    return result
}

// Waits until `queue` has received `count` reads and returns them.
func harvest(queue: *Streaming.CompletionQueue, count: u64)->Array!{*Streaming.Read}
{
    var result: #returntype
    while result.count < count
    {
        let before = result.count
        queue.take(ref result)
        if result.count == before
        {
            Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
        }
    }

    return result
}
