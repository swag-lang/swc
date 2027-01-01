#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux

using Swag, Core

private const MinParallelFontReads = 4_u32
private const MinParallelFontBytes = 4_u64 * 1024 * 1024

func fontReadWorkers(length: u64)->u32 =>
    length >= MinParallelFontBytes ? Math.min(Swag.workerCount(), Hardware.processorShare(MinParallelFontReads)) : 0

private struct FontReadPart
{
    count: u64
    ok:    bool
}

private func readPositionalPart(fd: s32, offset: u64, destination: [..] u8)->FontReadPart
{
    var position = 0_u64
    while position < destination.count
    {
        let rest = destination[position to]
        var read: s64
        #[Swag.Trusted("The system writes at most the bytes of 'rest'")]
        {
            read = Linux.pread(fd, rest.buffer, rest.count, cast(s64, offset + position))
        }

        if read > 0
        {
            position += cast(u64, read)
            continue
        }

        if not read
        {
            break
        }

        if Linux.errno() != Linux.EINTR
        {
            return {}
        }
    }

    return {count: position, ok: true}
}

// Positional reads share the descriptor and write disjoint ranges of an owned buffer.
// A read error requests the ordinary stream path and its platform diagnostics.
func readParallelFontRange(stream: *File.FileStream, offset: u64, buffer: [..] u8, workers: u32)->struct {count: u64, ok: bool} fail
    where ends tls
    where waits
    where lends buffer
{
    let fd       = try stream.nativeFileDescriptor()
    let partSize = Memory.align(buffer.count / workers, 4096)
    let targets  = Swag.partsOf(buffer, partSize)
    var parts: Array!{FontReadPart}
    parts.resize(targets.count())
    let slots = parts.toSlice()
    parallel for |const fd, const offset, const partSize, const targets, slots| index in targets.count()
    {
        slots[index] = readPositionalPart(fd, offset + index * partSize, targets[index])
    }

    // Return the contiguous prefix in file order, as a single stream read does.
    var result = 0_u64
    for index in targets.count()
    {
        if not parts[index].ok
        {
            return {count: 0, ok: false}
        }

        result += parts[index].count
        if parts[index].count != partSize
        {
            break
        }
    }

    return {count: result, ok: true}
}
