#global private

using Core, Core.Compress

func encode(input: [..] const u8, preset: string)->Array!{u8}
{
    switch preset
    {
    case "snappy":
        return expect Snappy.compress(input)

    case "snappy-fast":
        return expect Snappy.compressFast(input)

    case "snappy-fastest":
        return expect Snappy.compressFastest(input)

    case "lz4":
        return expect Lz4.compress(input)

    case "lz4-fast":
        return expect Lz4.compressFast(input)

    case "lz4-fastest":
        return expect Lz4.compressFastest(input)

    case "lz4-compact":
        return expect Lz4.compressCompact(input)

    case "lz4-frame":
        return expect Lz4Frame.compress(input)

    case "zstd-fast":
        return Zstd.compress(input, .Fast)

    case "zstd-balanced":
        return Zstd.compress(input, .Balanced)

    case "zstd-compact":
        return Zstd.compress(input, .Compact)

    case "zstd-best":
        return Zstd.compress(input, .BestCompression)

    case "zlib":
        var codec: ZLib
        return expect codec.compress(input)

    case "zlib-fixed":
        var codec: ZLib
        return expect codec.compress(input, .Default, .Fixed)

    case "zlib-store":
        var codec: ZLib
        return expect codec.compress(input, .NoCompression)

    default:
        Swag.require(false)
    }

    return {}
}

func decode(input: [..] const u8, output: [..] u8, preset: string)
{
    switch preset
    {
    case "snappy", "snappy-fast", "snappy-fastest":
        Swag.require(expect Snappy.decompressInto(output, input) == output.count)

    case "lz4", "lz4-fast", "lz4-fastest", "lz4-compact":
        expect Lz4.decompressInto(output, input)

    case "lz4-frame":
        Swag.require(expect Lz4Frame.decompressInto(output, input) == output.count)

    case "zstd-fast", "zstd-balanced", "zstd-compact", "zstd-best":
        Swag.require(expect Zstd.decompressInto(output, input) == output.count)

    case "zlib", "zlib-fixed", "zlib-store":
        var codec: ZLib
        Swag.require(expect codec.decompressInto(output, input) == output.count)

    default:
        Swag.require(false)
    }
}

func decodeOwned(input: [..] const u8, preset: string, size: u64)->Array!{u8}
{
    switch preset
    {
    case "snappy", "snappy-fast", "snappy-fastest":
        return expect Snappy.decompress(input)

    case "lz4", "lz4-fast", "lz4-fastest", "lz4-compact":
        return expect Lz4.decompress(input, size)

    case "lz4-frame":
        return expect Lz4Frame.decompress(input, maxOutputSize: size)

    case "zstd-fast", "zstd-balanced", "zstd-compact", "zstd-best":
        return expect Zstd.decompress(input, Swag.U64.Max)

    case "zlib", "zlib-fixed", "zlib-store":
        var codec: ZLib
        return expect codec.decompress(input, maxOutputSize: Swag.U64.Max)

    default:
        Swag.require(false)
    }

    return {}
}

#main
{
    let args = Env.arguments()
    Swag.require(args.count == 7 and Time.monotonicFrequency() == 1_000_000_000)
    let input  = expect File.readAllBytes(args[3])
    let size   = expect StrConv.toU64(args[5])
    let rounds = expect StrConv.toU64(args[6])
    Swag.require(rounds > 0)

    var result:  Array!{u8}
    var elapsed: u64
    if args[1] == "encode"
    {
        discard encode(input.toSlice(), args[2])
        let start = Time.monotonicTicks()
        for _ in rounds
        {
            result = encode(input.toSlice(), args[2])
        }

        elapsed = Time.monotonicTicks() - start
    }
    else
    {
        if args[1] == "decode-owned"
        {
            result = decodeOwned(input.toSlice(), args[2], size)
            Swag.require(result.count == size)
            let start = Time.monotonicTicks()
            for _ in rounds
            {
                result = decodeOwned(input.toSlice(), args[2], size)
                Swag.require(result.count == size)
            }

            elapsed = Time.monotonicTicks() - start
        }
        else
        {
            Swag.require(args[1] == "decode")
            result.resize(size)
            decode(input.toSlice(), result.toSlice(), args[2])
            let start = Time.monotonicTicks()
            for _ in rounds
            {
                decode(input.toSlice(), result.toSlice(), args[2])
            }

            elapsed = Time.monotonicTicks() - start
        }
    }

    expect File.writeAllBytes(args[4], result.toSlice())
    Console.println(elapsed)
}
