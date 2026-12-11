#global public

using Core

// Finds the SPIR-V of a shader source in a precompiled set and an on-disk cache, compiling it
// on a miss.
//
// Both directories hold one `<key>.spv` file per shader, named by [[Shader.Source.key]]. The
// precompiled set, written offline by `tools/shaders.py`, is keyed without a compiler identity
// and ships with a program, which then needs no compiler. The cache is keyed with the identity of
// the [[Shader.Compiler]] that filled it, so a compiler update never reuses stale code.
struct Cache
{
    public readonly
    {
        directory:   String     // Directory of compiled shaders, or empty for no on-disk cache.
        precompiled: String     // Directory of shipped shaders, or empty when none ship.
    }
}

impl Cache
{
    // Opens a cache in `directory`, created when missing, and a precompiled set in `precompiled`.
    //
    // Either directory may be empty. Fails when `directory` cannot be created.
    func open(directory: string, precompiled: string = "")->Cache fail
    {
        if directory.count and not Directory.exists(directory)
        {
            try Directory.create(directory, recurse: true)
        }

        return {directory: directory, precompiled: precompiled}
    }

    // Returns the SPIR-V words of `source`.
    //
    // Looks the source up in the precompiled set, then in the cache, then compiles it with
    // `compiler` and stores the result in the cache. A cache entry is written to a temporary file
    // and renamed, so concurrent writers and readers never see a partial entry. Fails when every
    // place misses and `compiler` is null, or when compilation fails.
    mtd const load(source: Source, compiler: maybe *Compiler)->Array!{u32} fail
    {
        if .precompiled.count
        {
            let path = Path.combine(.precompiled, Format.toString("%.spv", source.key("")))
            if File.exists(path)
            {
                return try wordsFromBytes(try File.readAllBytes(path).toSlice())
            }
        }

        if not compiler
        {
            fail Errors.FileNotFoundError{"the shader is not precompiled and no compiler is available"}
        }

        let key = source.key(compiler.identity)
        let path = .directory.count ? Path.combine(.directory, Format.toString("%.spv", key)) : String.from("")
        // An unreadable or damaged entry is compiled again and replaced.
        if path.count and File.exists(path)
        {
            let cached = catch readEntry(path) orelse {}
            if cached.count
            {
                return cached
            }
        }

        let words = try compiler.compile(source)
        if path.count
        {
            let temporary = Format.toString("%.%-%.tmp", path, Env.Process.currentProcessId(), Env.Process.currentThreadId())
            let bytes     = Swag.makeSlice(cast([*] const u8, cast([*] const void, words.storage())), words.count * #sizeof(u32))
            discard try File.writeAllBytes(temporary, bytes)
            try File.move(path, temporary)
        }

        return words
    }

    private func readEntry(path: string)->Array!{u32} fail => try wordsFromBytes(try File.readAllBytes(path).toSlice())
}
