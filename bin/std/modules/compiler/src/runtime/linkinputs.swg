#global internal

using Core

// Holds the archives that a program takes functions from, and the libraries that they can need.
struct LinkInputs
{
    archives:  Array!{NativeArchive}
    libraries: Array!{NativeArchive}
    names:     Array!{String}
    contents:  Array!{Array!{u8}}
}

// Reads the archives that the foreign functions and `#foreignlib` name, or nothing when no function comes from one.
//
// A path starts at `directory`.
func readLinkInputs(program: *const LoweredProgram, directory: string, isWindows: bool)->LinkInputs fail
{
    var result: LinkInputs
    for ref host in program.module.hosts where not host.archive.isEmpty() and not result.names.contains(host.archive)
    {
        result.names.add(host.archive)
    }

    if result.names.isEmpty()
    {
        return result
    }

    for ref name in program.linked where Semantic.isLinkedFile(name.toString()) and not result.names.contains(name)
    {
        result.names.add(name)
    }

    let archiveCount = result.names.count
    for ref name in result.names
    {
        let bytes = catch File.readAllBytes(Path.isRooted(name.toString()) ? name : Path.combine(directory, name.toString()))
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the archive '%' cannot be read", name.toString()).toString())}
        }

        result.contents.add(bytes)
    }

    // What the libraries of C and C++ define does not have to be named.
    if not isWindows
    {
        var libraries: Array!{String}
        for ref name in program.linked where not Semantic.isLinkedFile(name.toString())
        {
            libraries.add(name)
        }

        for name in ["libc.so.6", "libm.so.6", "libstdc++.so.6", "libgcc_s.so.1"]
        {
            libraries.add(String.from(name))
        }

        for ref name in libraries
        {
            result.addLibrary(name.toString())
        }
    }

    // Nothing moves from here on.
    for ref name, i in result.names
    {
        let file = NativeArchive{name.toString(), result.contents[i].toSlice()}
        if i < archiveCount
        {
            result.archives.add(file)
        }
        else
        {
            result.libraries.add(file)
        }
    }

    return result
}

private impl LinkInputs
{
    // Adds a shared library of the system, by the name that the loader looks for. One that is not there is left out: the
    // program then misses what it defines, which is reported.
    mtd addLibrary(name: string)
    {
        const Directories = ["/lib64", "/usr/lib64", "/lib/x86_64-linux-gnu", "/usr/lib/x86_64-linux-gnu", "/lib", "/usr/lib"]

        for isShort in [false, true]
        {
            for directory in Directories
            {
                let file  = isShort ? String.join("lib", name, ".so") : String.from(name)
                let bytes = catch File.readAllBytes(Path.combine(directory, file.toString()).toString())
                {
                    continue
                }

                let loaded = Elf.nameOfLibrary(bytes.toSlice(), file.toString())
                if loaded.isEmpty() or .names.contains(loaded)
                {
                    continue
                }

                .names.add(loaded)
                .contents.add(bytes)
                return
            }
        }
    }
}
