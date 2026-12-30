//! Role: Checks the search of start codes against a byte-by-byte one, wherever the codes fall.
#global #[Swag.StrictSafety]
#global private

using Core

// Bytes full of codes, near codes and runs of zeros.
func denseBytes(count: u64, seed: u32)->Array!{u8}
{
    var random: Random.Generator
    random.seedU32(seed)
    var result: Array!{u8}
    while result.count < count
    {
        let value = random.nextU32(0, 16)
        result.add(value < 9 ? 0_u8 : value < 12 ? 1_u8 : cast(u8, value))
    }

    return result
}

#test
{
    for size in 80_u64
    {
        let bytes = denseBytes(size, cast(u32, size) + 1)
        for at in size + 2
        {
            var prefix = size
            var code   = size
            for index in at until size where size - index >= 3
            {
                if bytes[index] == 0 and bytes[index + 1] == 0 and bytes[index + 2] == 1
                {
                    prefix = Math.min(prefix, index)
                    code   = size - index > 3 ? Math.min(code, index) : code
                }
            }

            Swag.require(findStartCodePrefix(bytes.toSlice(), at) == prefix)
            Swag.require(nextStartCode(bytes.toSlice(), at) == code)
        }
    }
}

// The units of a stream are the same whether it is in memory or read through windows that cut its codes.
#test
{
    const WindowSize = 64 * 1024_u64
    for shift in 8_u64
    {
        // Units so short that windows end everywhere in their codes.
        var bytes: Array!{u8}
        bytes.add([0_u8, 0, 1, 9])
        var random: Random.Generator
        random.seedU32(cast(u32, shift) + 7)
        while bytes.count < 5 * WindowSize
        {
            for _ in random.nextU32(2, 5)
            {
                bytes.add(0_u8)
            }

            bytes.add([1_u8, 9, 1])
        }

        let path = videoTempPath("start-codes", "bin")
        defer discard catch File.delete(path)
        expect File.writeAllBytes(path, bytes.toSlice())
        var file   = expect ByteSource.openFile(path)
        var memory = ByteSource.openMemory(bytes.toSlice())
        var fromFile, fromMemory: AnnexBScanner
        expect fromFile.open(ref file)
        expect fromMemory.open(ref memory)

        var end = 0_u64
        for
        {
            var unit, same: AnnexBNal
            let hasUnit = expect fromFile.next(ref file, ref unit)
            Swag.require(hasUnit == expect fromMemory.next(ref memory, ref same))
            if not hasUnit
            {
                break
            }

            Swag.require(unit.start == same.start and unit.payload == same.payload and unit.size == same.size)
            Swag.require(unit.start == end and nextStartCode(bytes.toSlice(), unit.payload - 3) == unit.payload - 3)
            end = unit.payload + unit.size
        }

        Swag.require(end == bytes.count)
    }
}
