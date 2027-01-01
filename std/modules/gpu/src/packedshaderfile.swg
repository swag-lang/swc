#global #[Swag.StrictSafety]
#global internal

using Core, Core.Errors

// Text of a file of shaders, compressed in the program that holds it.
//
// Make it at compile time with [[Gpu.PackedShaderFile.pack]]: a text takes less than half of its size, and a file that many
// stages share is once in the executable.
public struct PackedShaderFile
{
    public
    {
        bytes: [..] const u8     // An LZ4 block.
        size:  u64     // Length of the text, in bytes.
    }
}

// The texts that were read, each one by the address of its stream. They stay until the end of the program, for the next
// stage that has the file.
private struct ReadTexts
{
    #[Swag.Level("ReadTexts")]
    lock: Swag.Mutex

    #[Swag.GuardedBy("lock")]
    texts: HashTable!{u64, string}
}

private var g_ReadTexts: ReadTexts

impl PackedShaderFile
{
    // Compresses a text, in a storage that nothing releases.
    //
    // Call it through `#run`, as [[Gpu.shaderText]]: the storage then belongs to the compiler.
    public func pack(text: string)->PackedShaderFile
    {
        let packed = expect Compress.Lz4.compress(cast([..] const u8, text))
        #[Swag.Trusted("The storage just allocated holds that many bytes, and is never freed")]
        {
            let bytes = cast([*] u8, Memory.alloc(packed.count))
            Memory.copy(bytes, unwrap packed.buffer, packed.count)
            return {bytes: Swag.makeSlice(bytes, packed.count), size: text.count}
        }
    }

    // Adds the text of the file at the end of `result`.
    //
    // The first call decompresses it. Any thread can call it.
    public mtd const appendTo(result: *String)
        where result apart from me
        where ends g_ReadTexts
        where ends result
    {
        if not .size or .appendRead(result)
        {
            return
        }

        // Two threads that read the same file together both decompress it, and one text stays.
        Memory.useProcessAllocator()
        let bytes = expect Compress.Lz4.decompress(.bytes, .size)
        #[Swag.Trusted("The storage holds the decompressed bytes, and only the cache keeps it after insertion")]
        {
            let storage = cast([*] u8, Memory.alloc(bytes.count))
            Memory.copy(storage, unwrap bytes.buffer, bytes.count)
            var kept = false
            scope
            {
                Sync.scopedLock(ref g_ReadTexts.lock)
                let key = cast(u64, .bytes.buffer)
                if not g_ReadTexts.texts.tryFind(key)
                {
                    g_ReadTexts.texts.add(key, Swag.makeString(storage, bytes.count))
                    kept = true
                }
            }

            if not kept
            {
                Memory.free(storage, bytes.count)
            }
        }

        discard .appendRead(result)
    }

    // Adds the text if it was read before.
    private mtd const appendRead(result: *String)->bool
        where result apart from me
        where ends result
    {
        Sync.scopedLock(ref g_ReadTexts.lock)
        if let found = g_ReadTexts.texts.tryFind(cast(u64, .bytes.buffer))
        {
            #[Swag.Trusted("No text of the table is ever freed, and none of them is in the result")]
            {
                result.append(found.value)
            }

            return true
        }

        return false
    }
}
