#global internal

using Swag, Core

// Milliseconds a test waits for a shared tier it expects an answer from. The tier reads on a
// background thread, which a loaded machine can keep waiting for seconds.
const PatientTimeout = 60_000_u32

// A temporary directory of a test, deleted with its content when dropped.
struct CookDirectory
{
    path: String
}

impl CookDirectory
{
    func create(name: string)->CookDirectory
    {
        var result: #returntype
        result.path = makeTestPath(name)
        expect Directory.create(result.path, true)
        return result
    }

    mtd opDrop()
    {
        catch Directory.delete(.path, true)
    }

    // Returns the path of `name` in the directory.
    mtd const file(name: string)->String => Path.combine(.path, name)
}

// Writes `text` to the file `path`.
func writeCookText(path: string, text: string)
{
    discard expect File.writeAllText(path, text)
}

// Returns a pack of `cooker` under `key` holding `payload` as resource "data".
func cookPack(cooker: Cook.Cooker, key: Cook.Key, payload: [..] const u8)->Array!{u8}
{
    var writer = Streaming.Pack.Writer.create(cooker.producer(), key.value64())
    let parts: [1] [..] const u8 = [payload]
    writer.add(1, "data", parts)
    return writer.finish()
}

// Returns the number of files of `directory` whose name ends with `extension`.
func countCookFiles(directory: string, extension: string)->u64
{
    var result = 0_u64
    let files  = catch Directory.enumerateFiles(directory) orelse Array!{File.FileInfo}{}
    for file in files where Utf8.endsWith(file.fullName, extension)
    {
        result += 1
    }

    return result
}

// Blocks pack writes while leaving source manifests and discovery usable.
struct CookWriteGate
{
    released: AtomicFlag
}

impl CookWriteGate
{
    mtd hold(name: string)
    {
        if not Utf8.endsWith(name, Cook.Cache.PackExtension)
        {
            return
        }

        let released = ref .released
        Threading.waitUntil("the test releases the pack writes", func|released|()->bool => released.isRaised())
    }

    mtd release() { discard .released.raise() }
}

// Drives the writer past capacity from a producer independent of the frame thread.
struct CookWriteBurst
{
    const Cooker = Cook.Cooker{name: "queue", version: 1}
    keys:     Array!{Cook.Key}
    receipts: Array!{Cook.Publication}
    work:     Work
    worker:   Executor
}

impl CookWriteBurst
{
    mtd saturate(cache: *Cook.Cache)
    {
        for number in 32
        {
            var builder = Cook.KeyBuilder.create(Cooker)
            builder.addNumber("pack", number)
            .keys.add(builder.finish())
        }

        // Leave room for eight packs beside those that the owner of the cache already queued.
        var queued: u64
        scope
        {
            Sync.scopedLock(ref cache.writes.mutex)
            queued = cache.writes.pending
            cache.packQueueLimit = cache.writes.bytes + 8 * cookPack(Cooker, .keys[0], "payload").count
        }

        .worker.start()
        let burst = me
        .work.submit(func|burst, cache|()
        {
            for key in burst.keys
            {
                var writer = Streaming.Pack.Writer.create(Cooker.producer(), key.value64())
                let parts: [1] [..] const u8 = ["payload"]
                writer.add(1, "data", parts)
                burst.receipts.add(cache.enqueuePublication(Cooker, key, ref writer))
            }
        },
                     executor: ref .worker)

        let writes = ref cache.writes
        for
        {
            writes.mutex.lock()
            let waiting = writes.turn != writes.next
            let pending = writes.pending
            writes.mutex.unlock()
            if waiting
            {
                // The worker waits for its turn, which leaves the receipts alone. Count them rather than
                // the packs of the cache: its owner may have published another before the gate held any.
                Swag.require(pending == queued + 8)
                for receipt in .receipts
                {
                    Swag.require(receipt.state() == .Pending)
                }

                return
            }

            Swag.require(.work.isPending())
            Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
        }
    }

    mtd finish()
    {
        .work.wait()
        .worker.close()
    }
}
