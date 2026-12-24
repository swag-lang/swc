#global internal
#global namespace Driver

using Core

// Changes when the records have another form, or when a build reads something else.
private const RecordVersion = 1_u32

// Describes what the programs of a command are made from: the compiler, the options, the modules and their sources.
//
// It reads the names and the dates of the sources, never what they hold.
struct BuildInputs
{
    options: *const Options
    set:     *const ModuleSet

    private
    {
        common: Array!{u8}      // What every program depends on
        states: Array!{u64}     // Hash of what each module of the set gives, or zero when it is not known yet
    }
}

impl BuildInputs
{
    // Returns the state of all that a build of a module reads, as far as it is known before the build. The module is the
    // only one of a set without any, for sources that belong to none.
    //
    // It has to be called before the sources are read: one that changes later then gives another state to the next build.
    mtd keyOf(index: u32)->Array!{u8}
    {
        .readCommon()
        var writer = CacheWriter{bytes: .common}
        if index < .set.modules.count
        {
            for other in .set.closureOf(index)
            {
                writer.value(.stateOf(other))
            }

            writer.value(.stateOf(index))
        }

        // The setup of a module can be anywhere, but its sources start from its directory.
        let isModule  = index < .set.modules.count and not .set.modules[index].isScript
        let directory = isModule ? .set.modules[index].directory : .options.directory
        for ref path in .options.directories
        {
            .addDirectory(ref writer, absolutePath(directory, path.toString()))
        }

        for ref path in .options.files
        {
            .addFile(ref writer, absolutePath(directory, path.toString()))
        }

        if isModule
        {
            let icon = .set.modules[index].config.resAppIcoFileName orelse ""
            if icon.count
            {
                .addFile(ref writer, absolutePath(directory, icon))
            }
        }

        return writer.bytes
    }

    // Returns the state of all that the modules imported by another one are checked from: neither its own sources nor what
    // it only gives to the linker.
    mtd stateOfImports(index: u32)->u64
    {
        .readCommon()
        var writer: CacheWriter
        writer.items(ref .common)
        for other in .set.closureOf(index)
        {
            writer.value(.stateOf(other))
        }

        .addSetup(ref writer, index)
        return Hash.xxHash64(writer.bytes.toSlice())
    }

    private mtd readCommon()
    {
        if not .common.isEmpty()
        {
            return
        }

        .states.resize(.set.modules.count)
        let options = .options
        var writer: CacheWriter
        writer.value(RecordVersion)
        writer.text(options.compiler)
        writer.value(stampOfFile(options.compiler))
        writer.text(choicesOf(options))
        writer.value(options.os)
        writer.value(options.artifact)
        for ref text in [options.directory, options.root, options.artifactName, options.moduleNamespace, options.exportDirectory]
        {
            writer.text(text.toString())
        }

        for list in [options.fileFilters, options.importModules, options.importDirs, options.importFiles]
        {
            writer.value(list.count)
            for ref text in list
            {
                writer.text(text.toString())
            }
        }

        // They lead the linker to the libraries of Windows.
        if options.os == .Windows
        {
            writer.text(Env.variable("LIB"))
            writer.text(Env.variable("SystemRoot"))
        }

        .common = #move writer.bytes
    }

    // Returns the state of the setup of a module, of what it chose, and of the sources of the module.
    private mtd stateOf(index: u32)->u64
    {
        if .states[index] != 0
        {
            return .states[index]
        }

        let setup = ref .set.modules[index]
        var writer: CacheWriter
        .addSetup(ref writer, index)
        if not setup.isScript
        {
            .addDirectory(ref writer, Path.combine(setup.directory, "src"))
        }

        if setup.isInterface and setup.artifact != .Export
        {
            .addFile(ref writer, Path.combine(setup.directory, libraryFile(setup.config.name orelse "", setup.artifact == .StaticLibrary, .options.os)))
        }

        .states[index] = Hash.xxHash64(writer.bytes.toSlice())
        return .states[index]
    }

    // Adds the setup of a module, and what it chose.
    private mtd const addSetup(writer: *CacheWriter, index: u32)
    {
        let setup = ref .set.modules[index]
        writer.text(setup.directory)
        writer.text(setup.file.path)
        writer.text(setup.file.text())
        writer.text(setup.space)
        writer.value(setup.artifact)
        writer.value(setup.isInterface)
        setup.writeConfig(writer)
        for ref path in setup.loaded
        {
            .addFile(writer, path)
        }

        for ref path in setup.kept
        {
            .addFile(writer, path)
        }
    }

    private mtd const addFile(writer: *CacheWriter, path: String)
    {
        writer.text(path)
        writer.value(stampOfFile(path))
    }

    private mtd const addDirectory(writer: *CacheWriter, path: String)
    {
        writer.text(path)
        writer.value(stampOfDirectory(path))
    }
}

// Remembers the files that a build wrote and what they come from, so that the next one keeps them when nothing changed.
//
// It is beside the code of the scripts, because the directory of the files belongs to the program: everything in it can
// be given to its users.
#[Swag.NoCopy]
struct BuildRecord
{
    private
    {
        path:  String            // File of the record, or nothing when the build cannot have one
        key:   Array!{u8}        // What [[BuildInputs]] states
        start: Time.DateTime     // Time before the first source was read
        texts: u32               // Number of texts that the writer of the program had written then
    }
}

impl BuildRecord
{
    // Prepares the record of the build that writes `output`, which stays unused when the options give it no place.
    mtd open(options: *const Options, key: Array!{u8}, output: string, writer: *const RecordWriter)
    {
        if options.cacheDirectory.isEmpty() or options.compiler.isEmpty()
        {
            return
        }

        .key   = key
        .start = Time.DateTime.utcNow()
        .texts = writer.textCount
        .path  = Path.combine(options.cacheDirectory, "builds", Format.toString("%.build", Hash.xxHash64(cast([..] const u8, output))))
    }

    // Returns whether the files are as the last build wrote them, and what they come from is as this build read it.
    mtd const isCurrent()->bool
    {
        if .path.isEmpty() or not isOwned(.path)
        {
            return false
        }

        let bytes = catch File.readAllBytes(.path)
        {
            return false
        }

        const SumSize = 8_u64
        if bytes.count < SumSize
        {
            return false
        }

        let content = bytes.toSlice()[0 until bytes.count - SumSize]
        if deref cast(*const u64, bytes.storage() + content.count) != Hash.xxHash64(content)
        {
            return false
        }

        var reader = CacheReader{bytes: content}
        if not Slice.equals(reader.take(reader.count()), .key.toSlice())
        {
            return false
        }

        for reader.count()
        {
            let path  = reader.text()
            let kind  = reader.value!{WatchedKind}()
            let stamp = reader.value!{u64}()
            if reader.isWrong or not isSame(path, kind, stamp)
            {
                return false
            }
        }

        return not reader.isWrong
    }

    // Writes the record of a build without an error, unless the next one has to compile again: it would hide a message
    // of this one, or miss a change of what a function that ran at compile time read.
    //
    // `linked` are the files that the linker looked for, `written` those that the build wrote, and `copied` the
    // libraries that it put beside them, which the build of another program can write again.
    mtd const save(program: *const LoweredProgram, linked, written, copied: [..] const String, writer: *const RecordWriter)
    {
        if .path.isEmpty() or program.asksSystem or writer.textCount != .texts
        {
            return
        }

        var places: Array!{WatchedPlace}
        for list in [program.included.toSlice(), linked]
        {
            for ref path in list
            {
                // The build can have read what this file held before.
                let info = catch File.info(path.toString()) orelse File.FileInfo{}
                if info.lastWriteTime >= .start
                {
                    return
                }

                places.add(WatchedPlace{path, .File, stampOfFile(path.toString())})
            }
        }

        for ref path in written
        {
            let stamp = stampOfFile(path.toString())
            if stamp == 0
            {
                return
            }

            places.add(WatchedPlace{path, .File, stamp})
        }

        for ref path in copied
        {
            let bytes = catch File.readAllBytes(path.toString())
            {
                return
            }

            places.add(WatchedPlace{path, .Text, Hash.xxHash64(bytes.toSlice())})
        }

        var result: CacheWriter
        result.items(ref .key)
        result.value(places.count)
        for ref place in places
        {
            result.text(place.path)
            result.value(place.kind)
            result.value(place.stamp)
        }

        result.value(Hash.xxHash64(result.bytes.toSlice()))
        writeCached(.path, result.bytes.toSlice())
    }
}
