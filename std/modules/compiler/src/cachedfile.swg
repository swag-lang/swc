#global #[Swag.StrictSafety]
#global internal

using Core

// Writes a file of the cache, which another process can read or write at the same time.
func writeCached(path: string, bytes: [..] const u8)
{
    var parts = [bytes]
    writeCachedParts(path, parts)
}

// Does it for bytes that are not together.
func writeCachedParts(path: string, parts: [..] [..] const u8)
{
    func writeParts(path: string, parts: [..] [..] const u8) fail
    {
        var stream = try File.openWrite(path)
        var at     = 0_u64
        for part in parts
        {
            try stream.writeAllAt(at, part)
            at += part.count
        }
    }

    let directory = Path.directoryName(path) orelse ""
    if not Directory.exists(directory)
    {
        catch Directory.create(directory, recurse: true)
        {
            return
        }
    }

    // A lost entry is compiled again: the rename alone keeps a reader from seeing half of one.
    var staged = File.stage(path)
    catch writeParts(staged.path, parts)
    {
        return
    }

    catch staged.commit(durable: false) {}
}
