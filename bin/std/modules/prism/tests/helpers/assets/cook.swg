#global internal

using Swag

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
    timeout:  AtomicFlag
}

impl CookWriteGate
{
    mtd hold(name: string)
    {
        if not Utf8.endsWith(name, Cook.Cache.PackExtension)
        {
            return
        }

        var clock: Time.Stopwatch
        clock.start()
        while not .released.isRaised()
        {
            if clock.elapsedMilliseconds() >= 5000
            {
                discard .timeout.raise()
                return
            }

            Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
        }
    }

    mtd release() { discard .released.raise() }
}
