#global namespace Maya

using Core, Core.Math, Core.Errors

// The depth, number and size of the referenced scene files an import follows. A file referenced
// several times is read, and counted, every time.
private const MaxReferenceDepth = 16_u64
private const MaxReferences     = 256_u64
private const MinReferenceBytes = 1024_u64 * 1024 * 1024
private func maxReferenceBytes()->u64 => hostLimit(MinReferenceBytes, 1)

// Every name of a referenced file repeats its namespace, and each edit can leave a note.
private const MaxNamespaceBytes = 256_u64
private const MaxReferenceNotes = 256_u64

private struct PendingReference
{
    path:  string = ""
    space: string = ""
    node:  string = ""     // Its reference node.
}

// What reading the local scene files of a document needs, and what their edits leave behind.
// The rules of the `file` command and of the reference edits are those of Maya ASCII files.
struct References
{
    directory: String           // Base of every file of the import, when `local`.
    local:     bool             // Whether files can be read.
    folder:    String           // Folder of the file being read, relative to the base.
    prefix:    String           // Prefix of the names of the file being read, such as `rig:`.
    bytes:     u64              // Bytes of the referenced files read so far.
    budget:    u64 = MinReferenceBytes
    selected:  string = ""      // Selected reference node, which holds the edits.
    notes:     Array!{String}

    private
    {
        pending:      Array!{PendingReference}
        stack:        Array!{String}               // Files being read, from the root.
        prefixes:     HashSet!{String}
        unread:       Array!{String}               // Prefixes whose file was not read.
        nodes:        HashSet!{string}             // Reference node names.
        deferred:     HashSet!{string}             // Reference nodes whose file is unloaded.
        placeholders: HashTable!{String, Plug}     // Referenced plug by `node#index`.
        buffers:      Array!{Array!{u8}}           // Text that the document borrows.
        count:        u64
    }
}

impl References
{
    mtd start(baseDirectory: maybe string, documentPath: string, maxInputBytes, rootBytes: u64)
    {
        if baseDirectory
        {
            .directory = String.from(baseDirectory)
            .local     = true
        }

        if documentPath.count != 0
        {
            .stack.add(String.from(Path.fileName(documentPath) orelse ""))
        }

        .budget = Math.min(maxInputBytes - Math.min(rootBytes, maxInputBytes), maxReferenceBytes())
    }

    // Stores a text that lives as long as the document.
    mtd keep(text: string)->string
    {
        var buffer: Array!{u8}
        buffer.add(text)
        .buffers.add(#move buffer)
        return cast(string, .buffers[.buffers.count - 1].toSlice())
    }

    // Puts `name`, a node name, a path or a plug of the file being read, in its namespace.
    mtd qualify(name: string)->string
    {
        if .prefix.isEmpty() or name.count == 0
        {
            return name
        }

        var result: String
        var start = 0_u64
        for index in name.count + 1 where index == name.count or name[index] == '|'
        {
            let segment = name[start until index]
            if segment.count != 0 and segment[0] != ':'
            {
                result += .prefix
            }

            result += segment
            if index != name.count
            {
                result += '|'
            }

            start = index + 1
        }

        return .keep(result)
    }

    mtd note(text: String)
    {
        if .notes.count < MaxReferenceNotes
        {
            .notes.add(text)
        }
    }

    // Whether `name` belongs to a namespace whose file was not read.
    mtd const isUnread(name: string)->bool
    {
        let split = Utf8.lastIndexOf(name, '|')
        let leaf  = split == Swag.U64.Max ? name : name[split + 1 until]
        for ref prefix in .unread
        {
            if Utf8.startsWith(leaf, prefix.toString())
            {
                return true
            }
        }

        return false
    }

    mtd deferNode(name: string)
    {
        discard .deferred.add(name)
    }

    mtd addNode(name: string)
    {
        discard .nodes.add(name)
    }

    // Replaces a placeholder of a reference node, as a connection of the parent file names it, by
    // the referenced plug that its edits give.
    mtd resolve(plug: string)->string
    {
        let key = placeholderKey(plug)
        if key.isEmpty()
        {
            return plug
        }

        let found = .placeholders.tryFind(key)
        if not found
        {
            return plug
        }

        let resolved = Format.toString("%.%", found.value.node, found.value.attribute)
        return .keep(resolved.toString())
    }
}

private func placeholderKey(plug: string)->String
{
    let dot = Utf8.indexOf(plug, '.')
    if dot == Swag.U64.Max
    {
        return {}
    }

    var attribute = plug[dot + 1 until]
    if Utf8.startsWith(attribute, "phl[")
    {
        attribute = attribute[4 until]
    }
    else if Utf8.startsWith(attribute, "placeHolderList[")
    {
        attribute = attribute[16 until]
    }
    else
    {
        return {}
    }

    var key = String.from(plug[until dot])
    key += '#'
    key += attribute
    return key
}

impl Document
{
    // Records one `file` command. Only `-r` loads a reference: `-rdi` lines declare the nested
    // ones, which their own parent file loads. `-dr` defers the loading of a reference, on either
    // line, and a parent file can so unload a nested one.
    mtd readFileCommand() fail
    {
        var isReference, isDeferred = false
        var path, space, node: string = ""
        while .reader.token.isArgument()
        {
            let flag  = .reader.token.isFlag()
            let value = try .reader.take()
            if not flag
            {
                path = value
                continue
            }

            switch value
            {
            case "-r", "-reference":
                isReference = true

            case "-ns", "-namespace":
                space = try .reader.take()

            case "-rfn", "-referenceNode":
                node = .references.qualify(try .reader.take())

            case "-dr", "-deferReference":
                isDeferred = try .reader.boolean() or isDeferred

            case "-typ", "-type", "-op", "-options",
                 "-rdi", "-referenceDepthInfo", "-shd", "-sharedNodes", "-rpr", "-renamingPrefix":
                discard try .reader.take()

            default:
                break
            }
        }

        if isDeferred and node.count != 0
        {
            .references.deferNode(node)
        }

        if isReference
        {
            // A `-r` line without a node name still defers itself.
            if isDeferred and node.count == 0
            {
                node = path
                .references.deferNode(node)
            }

            .references.pending.add({path, space, node})
        }
    }

    // Reads the pending references, in the order of their commands, before the commands that can
    // name their nodes. A referenced file reads its own references first.
    mtd loadReferences() fail
    {
        if .references.pending.isEmpty()
        {
            return
        }

        var pending: Array!{PendingReference} = #move .references.pending
        for item in pending
        {
            try .loadReference(item)
        }
    }

    private mtd loadReference(item: PendingReference) fail
    {
        try checkImportCancellation("Maya")
        let refs = ref .references

        // Maya writes `{n}` after the path of a file referenced more than once.
        var path = item.path
        let copy = Utf8.lastIndexOf(path, '{')
        if copy != Swag.U64.Max and path.count and path[path.count - 1] == '}'
        {
            path = path[until copy]
        }

        // Missing files cost a search too, so every reference counts.
        if refs.count >= MaxReferences
        {
            fail limitError("Maya scene exceeds the limit of % referenced files", MaxReferences)
        }

        refs.count += 1
        var prefix = String.from(refs.prefix)
        if item.space.count == 0 or item.space == ":"
        {
            refs.note(Format.toString("Maya reference % without its own namespace", path))
            return
        }

        prefix += item.space
        prefix += ':'
        if prefix.count > MaxNamespaceBytes
        {
            refs.note(Format.toString("Maya reference % beyond the namespace limit of %", path, Format.byteSize(MaxNamespaceBytes)))
            return
        }

        if refs.prefixes.contains(prefix)
        {
            refs.note(Format.toString("Maya reference % reuses namespace %", path, item.space))
            return
        }

        discard refs.prefixes.add(prefix)
        if refs.deferred.contains(item.node)
        {
            .skipReference(prefix, Format.toString("Maya unloaded reference %", path))
            return
        }

        var found: String
        var files: Obj.FileLocator
        if refs.local
        {
            files.baseDirectory = refs.directory
            found = files.locate(refs.folder, path)
        }

        if found.isEmpty()
        {
            .skipReference(prefix, Format.toString("Maya reference % missing or unreadable", path))
            return
        }

        for ref open in refs.stack
        {
            if open == found
            {
                .skipReference(prefix, Format.toString("Maya cyclic reference %", path))
                return
            }
        }

        let depth = refs.stack.count
        if depth > MaxReferenceDepth
        {
            .skipReference(prefix, Format.toString("Maya reference % beyond the depth limit of %", path, MaxReferenceDepth))
            return
        }

        let remaining = refs.budget - refs.bytes
        var stream    = catch File.open(files.fullPath(found), .Open, .Read, .Read)
        {
            .skipReference(prefix, Format.toString("Maya reference % missing or unreadable", path))
            return
        }

        if (try stream.size()) > remaining
        {
            fail limitError("Maya referenced files exceed the remaining input budget of %", Format.byteSize(remaining))
        }

        stream.close()
        var bytes = try File.readAllBytes(files.fullPath(found), remaining)
        refs.bytes += bytes.count
        if isBinary(bytes.toSlice())
        {
            .skipReference(prefix, Format.toString("Maya Binary referenced file %", path))
            return
        }

        let text = cast(string, bytes.toSlice())
        let offset = Utf8.startsWith(text, "\uFEFF") ? 3_u64 : 0_u64
        if not Utf8.startsWith(text[offset until], "//Maya ASCII")
        {
            .skipReference(prefix, Format.toString("Maya reference % is not a Maya ASCII file", path))
            return
        }

        if not try .hasSameSettings(text, offset)
        {
            .skipReference(prefix, Format.toString("Maya reference % with other units, up axis or frame rate", path))
            return
        }

        refs.buffers.add(#move bytes)
        try .readReferenced(text, offset, prefix, found)
    }

    private mtd skipReference(prefix, message: String)
    {
        .references.unread.add(prefix)
        .references.note(message)
    }

    // The values of a referenced file are not converted, so its settings must be those of the
    // scene. The frame rate only matters to a file with animation curves.
    private mtd const hasSameSettings(text: string, offset: u64)->bool fail
    {
        var probe = Document{reader: {text: text, offset: offset}}
        let animated = try probe.readSettings()
        return probe.meters == .meters and
               probe.degrees == .degrees and
               probe.zUp == .zUp and
               (not animated or probe.animationStore.secondsPerUnit == .animationStore.secondsPerUnit)
    }

    private mtd readReferenced(text: string, offset: u64, prefix: String, found: String) fail
    {
        let refs = ref .references
        let outerReader    = .reader
        let outerPrefix    = refs.prefix
        let outerFolder    = refs.folder
        let outerUnit      = .animationStore.secondsPerUnit
        let shaderCount    = .materialGraph.shaders.count
        refs.folder = String.from(Path.directoryName(found.toString()) orelse "")
        refs.prefix = prefix
        refs.stack.add(found)
        .reader = {text: text, offset: offset}
        try .read()
        .relocateTextures(shaderCount)
        refs.stack.removeBack()
        refs.selected = ""
        .deselect()
        refs.folder    = outerFolder
        refs.prefix    = outerPrefix
        .reader        = outerReader
        .animationStore.secondsPerUnit = outerUnit
    }

    // The textures of a referenced file are named from its folder.
    private mtd relocateTextures(first: u64)
    {
        let refs = ref .references
        if not refs.local or refs.folder.isEmpty()
        {
            return
        }

        var files = Obj.FileLocator{baseDirectory: refs.directory}
        for index in first until .materialGraph.shaders.count
        {
            let shader = ref .materialGraph.shaders[index]
            if not shader.file.isEmpty()
            {
                var found = files.locate(refs.folder, shader.file)
                if not found.isEmpty()
                {
                    shader.file = #move found
                }
            }
        }
    }

    // Applies the edits a parent file stores on a reference node: values of transform attributes,
    // and the referenced plugs that its placeholders stand for.
    mtd readReferenceEdits() fail
    {
        var words: [2] string = ["", ""]
        var strings: Array!{string}
        while .reader.token.isArgument()
        {
            if .reader.token.kind == .Word
            {
                if not strings.isEmpty()
                {
                    try .applyReferenceEdit(words, strings.toSlice())
                    strings.clear()
                    words = ["", ""]
                }

                words[0] = words[1]
                words[1] = try .reader.take()
            }
            else
            {
                strings.add(try .reader.take())
            }
        }

        if not strings.isEmpty()
        {
            try .applyReferenceEdit(words, strings.toSlice())
        }
    }

    private mtd applyReferenceEdit(words: [2] string, strings: [..] const string) fail
    {
        var placeholder: String
        var target: string = ""
        for text in strings
        {
            let key = placeholderKey(text)
            if not key.isEmpty()
            {
                placeholder = placeholderKey(.references.qualify(text))
            }
            else if target.count == 0 and Utf8.indexOf(text, '.') != Swag.U64.Max
            {
                target = text
            }
        }

        if (words[0] == "5" or words[1] == "5") and not placeholder.isEmpty() and target.count != 0
        {
            let plug = Plug.parse(.references.qualify(target))
            .references.placeholders.findOrAdd(placeholder).value = plug
            return
        }

        if words[1] == "2" and strings.count >= 3
        {
            try .applyValueEdit(strings[0], strings[1], strings[2])
            return
        }

        // A group header holds one string only.
        if strings.count >= 2
        {
            .references.note(String.from("Maya reference edits other than attribute values and connections"))
        }
    }

    private mtd applyValueEdit(owner, attribute, value: string) fail
    {
        let index = .findNode(.references.qualify(owner))
        if index == Missing
        {
            .references.note(Format.toString("Maya reference edit of a missing node %", owner))
            return
        }

        let node        = ref .nodes[index]
        let isTransform = node.shape == Missing and node.view == Missing
        let supported   = attribute == "visibility" or
                          (isTransform and
                           (attribute == "translate" or attribute == "rotate" or attribute == "scale" or
                            attribute == "translateX" or attribute == "translateY" or attribute == "translateZ" or
                            attribute == "rotateX" or attribute == "rotateY" or attribute == "rotateZ" or
                            attribute == "scaleX" or attribute == "scaleY" or attribute == "scaleZ" or
                            attribute == "rotatePivot" or attribute == "scalePivot" or
                            attribute == "rotateOrder"))
        if not supported
        {
            .references.note(Format.toString("Maya reference edit of attribute % of %", attribute, owner))
            return
        }

        // The value is the end of a `setAttr` command, with its quotes escaped.
        var plain = String.from(value)
        plain.replace("\\\"", "\"")
        var reader = Reader{text: .references.keep(plain)}
        try reader.advance()
        while reader.token.isFlag()
        {
            discard try reader.take()
            discard try reader.take()
        }

        if attribute == "visibility"
        {
            node.visible = try reader.boolean()
        }
        else
        {
            try node.placement.read(attribute, ref reader)
        }
    }
}
