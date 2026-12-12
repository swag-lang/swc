#global if #command == Swag.CompilerCommand.Test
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
        result.path = CoreTests.makeFilesystemTestPath(name)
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
    var writer = Streaming.PackWriter.create(cooker.producer(), key.value64())
    let parts: [1] [..] const u8 = [payload]
    writer.add(1, "data", parts)
    return writer.finish()
}

// Returns `count` bytes of noise of `seed`, which Zstandard does not compress.
func cookNoise(count: u64, seed: u32)->Array!{u8}
{
    var result: #returntype
    result.resize(count)
    var state = seed * 2654435761 + 1
    for i in count
    {
        state = state * 1664525 + 1013904223
        result[i] = cast(u8, state >> 24)
    }

    return result
}

// Returns the number of files of `directory` whose name ends with `extension`.
func countCookFiles(directory: string, extension: string)->u64
{
    var result = 0_u64
    let files = catch Directory.enumerateFiles(directory) orelse Array!{File.FileInfo}{}
    for file in files where Utf8.endsWith(file.fullName, extension)
    {
        result += 1
    }

    return result
}
