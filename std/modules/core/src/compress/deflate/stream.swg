#global #[Swag.StrictSafety]
#global public
#global namespace Compress

using Core.Errors

// Supplies compressed bytes in order, or returns zero at end of input.
alias InflateRead = func||(output: [..] u8)->u64 fail

// Receives one borrowed chunk of decoded data. The chunk is valid only during the call.
alias InflateWrite = func||(bytes: [..] const u8) fail

private const InputChunk     = 64 * 1024_u64
private const OutputCapacity = 2 * cast(u64, Inflate.MaxDistance) + 32

internal struct InflatePump
{
    #[Swag.View]
    read: InflateRead
    #[Swag.View]
    write:     InflateWrite
    input:     Array!{u8}
    inputBase: u64
    inputSize: u64
    eof:       bool
    emitted:   u64
    history:   u64
}

internal impl InflatePump
{
    mtd const outputEnd(limit: u64)->u64 => .history + Math.min(limit - .emitted, Swag.U64.Max - .history)

    mtd emit(bytes: *Array!{u8}, retain = true) fail
        where ends bytes
    {
        let chunk = bytes.toSlice()[.history to]
        if chunk.count
        {
            try .write(chunk)
            .emitted += chunk.count
        }

        if retain
        {
            .history = Math.min(bytes.count, Inflate.MaxDistance)
            let all = bytes.toSlice()
            Slice.copyOverlapping(all[until .history], all[all.count - .history until])
            bytes.truncate(.history)
        }
    }
}

impl Inflate
{
    // Decompresses one raw Deflate stream between two callbacks using bounded scratch space.
    //
    // `read` fills the requested slice and may return fewer bytes. It must return zero at EOF.
    // `write` receives decoded bytes in order. Either callback may fail to stop processing.
    // The result is the number of compressed bytes consumed, rounded up to a byte boundary.
    // Prefetch may ask `read` for bytes beyond that boundary. Some output can already have
    // reached `write` if either callback fails or the stream is malformed. Invalid Deflate
    // fails with [[Core.Errors.InvalidFormatError]] and exceeding `maxOutputSize` fails with
    // [[Core.Errors.UnsupportedFormatError]].
    public func decompressStream(read: InflateRead, write: InflateWrite, maxOutputSize: u64 = Swag.U64.Max)->u64 fail
    {
        var pump = InflatePump{read: read, write: write}
        pump.input.resize(InputChunk)
        var output: Array!{u8}
        output.reserve(OutputCapacity)
        var decoder: Inflate
        decoder.stream.reset(cast([..] const u8, ""))
        decoder.windowSize  = MaxDistance
        decoder.outputLimit = maxOutputSize
        try decoder.readBlocks!{true}(ref output, InputChunk, ref pump)
        try pump.emit(ref output, retain: false)
        decoder.stream.discardToNextByte()
        decoder.stream.revert()
        return pump.inputBase + decoder.stream.curByte
    }

    // Buffers at least `count` bits, or fails at the end of the input.
    private mtd requireBits!{Streamed: bool}(pump: maybe *InflatePump, count: u8) fail
        where .stream.stream keeps pump
    {
        #static if Streamed
        {
            try .refillStreamed(unwrap pump, count - 1)
        }
        else
        {
            .stream.refill(count - 1)
        }

        if .stream.numBits == 255 or .stream.numBits < count
        {
            fail InvalidFormatError{"truncated input"}
        }
    }

    private mtd refillStreamed(pump: *InflatePump, width: u8) fail
        where .stream.stream keeps pump
    {
        if .stream.size() - .stream.curByte < 8 and not pump.eof
        {
            try .loadInput(pump)
        }

        .stream.refill(width)
    }

    private mtd loadInput(pump: *InflatePump) fail
        where .stream.stream keeps pump
    {
        // A byte-aligned stored block may give back up to eight already buffered bytes.
        let retained = Math.min(.stream.curByte, 8)
        let start    = .stream.curByte - retained
        let reused   = pump.inputSize - start
        if reused
        {
            let input = pump.input.toSlice()
            Slice.copyOverlapping(input[until reused], input[start until start + reused])
        }

        pump.inputBase += start
        pump.inputSize = reused
        while pump.inputSize < InputChunk
        {
            let dest  = pump.input.toSlice()[pump.inputSize to]
            let count = try pump.read(dest)
            if count > dest.count
            {
                fail BadParameterError{"Deflate input callback returned more bytes than offered"}
            }

            if not count
            {
                pump.eof = true
                break
            }

            pump.inputSize += count
        }

        .stream.stream  = pump.input.toSlice()[until pump.inputSize]
        .stream.curByte = retained
        .stream.eof     = false
    }

    private mtd readStoredStreamed(pump: *InflatePump, output: *Array!{u8}, size: u64) fail
        where .stream.stream keeps pump
        where ends output
        where output apart from me, pump
    {
        if size > pump.outputEnd(.outputLimit) - output.count
        {
            fail UnsupportedFormatError{"inflate output exceeds the configured limit"}
        }

        var remaining = size
        while remaining
        {
            if .stream.curByte == .stream.size() and not pump.eof
            {
                try .loadInput(pump)
            }

            let available = .stream.size() - .stream.curByte
            if not available
            {
                fail InvalidFormatError{"stored block is longer than the remaining input"}
            }

            if output.count == output.capacity
            {
                try pump.emit(output)
            }

            let count = Math.min(remaining, Math.min(available, output.capacity - output.count))
            output.add(.stream.remaining()[until count])
            .stream.advanceBytes(count)
            remaining -= count
        }
    }
}
