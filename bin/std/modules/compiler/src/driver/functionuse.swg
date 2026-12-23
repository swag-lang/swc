#global internal
#global namespace Driver

using Core

// Remembers the functions of the modules that scripts import, and those that ran before the rest was compiled.
//
// The scripts that import the same modules share one file. The functions are numbers of [[Semantic.functionKey]].
struct FunctionUse
{
    isKnown: bool     // The file was there
    unused:  HashSet!{u64}     // Functions without error that no script needed at its start

    private
    {
        path: String     // The file, or nothing
        key:  String     // What the functions depend on
        used: HashSet!{u64}
    }
}

impl FunctionUse
{
    // Reads what the cache of a script knows of its modules.
    mtd open(cache: *const ScriptCache)
    {
        .key  = cache.modulesKey()
        .path = cache.modulesPath()
        .read()
    }

    private mtd read()
    {
        if .path.isEmpty() or not isOwned(.path)
        {
            return
        }

        let bytes = catch File.readAllBytes(.path)
        {
            return
        }

        const SumSize = 8_u64
        if bytes.count < SumSize
        {
            return
        }

        let content = bytes.toSlice()[0 until bytes.count - SumSize]
        if Hash.xxHash64(content) != deref cast(*const u64, bytes.storage() + content.count)
        {
            return
        }

        var reader = CacheReader{bytes: content}
        if reader.text() != .key
        {
            return
        }

        var unused, used: Array!{u64}
        reader.items(ref unused)
        reader.items(ref used)
        if reader.isWrong
        {
            return
        }

        .isKnown = true
        .unused.reserve(unused.count * 2)
        for key in unused
        {
            .unused.add(key)
        }

        for key in used
        {
            .used.add(key)
        }
    }

    // Adds a function without error, or what a program tells about it. One that a script needed once stays among those that are compiled first.
    mtd add(key: u64, isUsed: bool)
    {
        if not .isNew(key)
        {
            return
        }

        if isUsed
        {
            .used.add(key)
            discard .unused.remove(key)
        }
        else
        {
            .unused.add(key)
        }
    }

    // Returns whether nothing tells yet if scripts need a function.
    mtd const isNew(key: u64)->bool => key != 0 and not .used.contains(key)

    // Writes the file. The next script does without it when this is not possible.
    mtd save()
    {
        if .path.isEmpty()
        {
            return
        }

        // Another script can have written it since then.
        var last = FunctionUse{key: .key, path: .path}
        last.read()
        for key in last.used
        {
            .add(key, true)
        }

        var writer: CacheWriter
        writer.text(.key)
        for set in [ref .unused, ref .used]
        {
            var keys: Array!{u64}
            for key in deref set
            {
                keys.add(key)
            }

            writer.items(ref keys)
        }

        writer.value(Hash.xxHash64(writer.bytes.toSlice()))
        writeCached(.path, writer.bytes.toSlice())
    }

    // Forgets the file, which leads to a program that does not work.
    mtd const forget()
    {
        discard catch File.delete(.path)
    }
}
