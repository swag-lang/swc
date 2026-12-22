#global private

using Core

// A stalled write is charged to the queue. Overflow does not wait for disk.
#test
{
    if Swag.jit()
    {
        return
    }

    let directory = CookDirectory.create("publication-queue")
    let tiers: [1] Cook.Tier = [{path: directory.path.toString()}]
    var gate: CookWriteGate
    var cache: Cook.Cache
    cache.open({tiers: tiers})
    defer gate.release()
    cache.beforeLocalWrite = func|ref gate|(name: string) { gate.hold(name) }
    let cooker = Cook.Cooker{name: "queue", version: 1}
    var keys: Array!{Cook.Key}
    var receipts: Array!{Cook.Publication}
    for number in 8
    {
        var builder = Cook.KeyBuilder.create(cooker)
        builder.addNumber("pack", number)
        let key = builder.finish()
        var pack = cookPack(cooker, key, "payload")
        receipts.add(cache.enqueuePublication(cooker, key, #move pack))
        keys.add(key)
    }

    for receipt in receipts
    {
        Swag.require(receipt.state() == .Pending)
    }

    var overflow = cookPack(cooker, keys[0], "payload")
    let rejected = cache.enqueuePublication(cooker, keys[0], #move overflow)
    Swag.require(rejected.state() == .Unqueued and cache.stats().published == 0)

    gate.release()
    cache.waitPublications()
    for receipt, index in receipts
    {
        Swag.require(receipt.state() == .Committed)
        let bytes = expect File.readAllBytes(cache.localPath(cooker, keys[index]).toString())
        let expected = cookPack(cooker, keys[index], "payload")
        Swag.require(bytes.toSlice() == expected.toSlice())
    }
}
