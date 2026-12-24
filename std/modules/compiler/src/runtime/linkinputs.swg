#global internal

using Core

// Holds the archives that a program takes functions from, and the libraries that they can need.
struct LinkInputs
{
    archives:  Array!{NativeArchive}
    libraries: Array!{NativeArchive}
    names:     Array!{String}
    contents:  Array!{Array!{u8}}
    places:    Array!{String}     // Paths of these, and of those that were looked for and are not there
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
        let bytes = catch result.read(Path.isRooted(name.toString()) ? name : Path.combine(directory, name.toString()))
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the archive '%' cannot be read", name.toString()).toString())}
        }

        result.contents.add(bytes)
    }

    // What the libraries of C and C++ define does not have to be named.
    if isWindows
    {
        try result.addWindowsLibraries(program, directory, archiveCount)
    }
    else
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
    // Reads a file, and notes that it was looked for.
    mtd read(path: String)->Array!{u8} fail
    {
        .places.add(path)
        return try File.readAllBytes(path.toString())
    }

    // Adds the libraries that the program and the archives name, and those of the system, which offer what is left.
    //
    // The variable `LIB` lists their directories, as for the other tools of Windows. One that is not there is left out.
    mtd addWindowsLibraries(program: *const LoweredProgram, directory: string, archiveCount: u64) fail
    {
        var directories: Array!{String}
        directories.add(String.from(directory))
        let list = Env.variable("LIB")
        for path in Tokenize.split(list.toString(), ';'_u8)
        {
            directories.add(String.from(path))
        }

        let root = Env.variable("SystemRoot")
        if not root.isEmpty()
        {
            directories.add(Path.combine(root.toString(), "System32"))
        }

        var wanted: Array!{String}
        for i in archiveCount
        {
            wanted.add(try Pe.defaultLibrariesOf(.names[i].toString(), .contents[i].toSlice()).toSlice())
        }

        for ref name in program.linked where not Semantic.isLinkedFile(name.toString())
        {
            wanted.add(name)
        }

        // A library can ask for others.
        var at = 0_u64
        while at < wanted.count
        {
            let name    = wanted[at]
            let isAdded = .addWindowsLibrary(name.toString(), directories.toSlice())
            at += 1
            if isAdded
            {
                let last = .names.count - 1
                wanted.add(try Pe.defaultLibrariesOf(.names[last].toString(), .contents[last].toSlice()).toSlice())
            }
        }

        for name in ["kernel32", "ucrtbase", "vcruntime140", "vcruntime140_1", "msvcp140"]
        {
            discard .addWindowsLibrary(name, directories.toSlice())
        }
    }

    // Adds the archive of a library, or the library itself, unless it is there already.
    mtd addWindowsLibrary(name: string, directories: [..] const String)->bool
    {
        var stem = name
        for extension in [".lib", ".dll"] where Utf8.endsWith(cast([..] const u8, name), extension, .Latin1NoCase)
        {
            stem = name[until name.count - extension.count]
            break
        }

        for extension in [".lib", ".dll"]
        {
            let file = String.join(stem, extension)
            if .names.contains(file)
            {
                return false
            }

            for ref directory in directories
            {
                let bytes = catch .read(Path.combine(directory.toString(), file.toString()))
                {
                    continue
                }

                .names.add(file)
                .contents.add(bytes)
                return true
            }
        }

        return false
    }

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
                let bytes = catch .read(Path.combine(directory, file.toString()))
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
