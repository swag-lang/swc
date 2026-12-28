#global private

using Core, Video, Pixel

// Decodes every picture of a stream once per round and prints the elapsed nanoseconds of the
// timed rounds. Format selection comes from the extension of the first argument, so a raw
// stream can be given any name with the extension of its codec.
#main
{
    let args = Env.arguments()
    Swag.require(args.count == 3 and Time.monotonicFrequency() == 1_000_000_000)
    let bytes  = expect File.readAllBytes(args[1])
    let rounds = expect StrConv.toU64(args[2])
    Swag.require(rounds > 0)

    var reader = expect Reader.openMemory(args[1], bytes.toSlice())
    let count  = reader.frameCount()
    var picture: PlanarFrame

    // One untimed pass warms the caches and the decoder's reusable storage.
    for index in count
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
    }

    let start = Time.monotonicTicks()
    for _ in rounds
    {
        for index in count
        {
            expect reader.decodeFramePlanesInto(ref picture, index)
        }
    }

    Console.println(Time.monotonicTicks() - start)
}
