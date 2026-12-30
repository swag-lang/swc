#global private

using Core.Compress

// Optional local differential corpus. Each record holds the compressed and
// decoded sizes (little-endian u32), a 32-byte reference SHA-256 and one block.
#[Swag.TestTag("integration.compression")]
#test
{
    let path = Env.variable("SWAG_KRAKEN_CORPUS")
    if not path.isEmpty()
    {
        var file   = expect File.MappedFile.open(path)
        let mapped = expect file.mapAll()
        let bytes  = mapped.bytes()
        var at, count: u64
        var output:    Array!{u8}
        while at < bytes.count
        {
            Swag.require(bytes.count - at >= 40)
            let size   = Math.readLittleEndian!{u32}(bytes, at)
            let length = Math.readLittleEndian!{u32}(bytes, at + 4)
            Swag.require(size <= bytes.count - at - 40 and length <= 262144)
            let block = bytes[at + 40 until at + 40 + size]
            output.resize(length)
            catch Kraken.decompressInto(output.toSlice(), block) as error
            {
                Console.println("Block ", count, " offset ", at, " ", Errors.message(error))
                Swag.require(false)
            }

            let hash = Hash.Sha256.compute(output.toSlice())
            for word, i in hash
            {
                if word != Math.readBigEndian!{u32}(bytes, at + 8 + 4 * i)
                {
                    Console.println("Digest mismatch at block ", count, " offset ", at)
                    Swag.require(false)
                }
            }

            at    += 40 + size
            count += 1
        }

        Console.println("Verified ", count, " Kraken blocks")
    }
}
