#global namespace File
#global public

using Swag, Core.Errors

// Associates a registered struct instance with the type that describes its fields.
struct Folder
{
    public
    {
        type: typeinfo     // Type of the registered struct
        data: [*] void     // Borrowed address of the registered struct instance
    }
}

// Fills registered struct instances from a line-oriented tweak text.
//
// A line `/Name` selects the folder whose struct is named `Name`, with or without its namespace.
// Every other line assigns one field, `name value`, where `name` reaches into a nested struct,
// but not into a [[Core.String]] or a [[Core.Array]], through `.` and `value` can be `$other` to copy another field of the same folder once the
// whole text is read. Empty lines and lines starting with `#` are ignored, and a `#` after a
// value starts a comment. Lines that precede any folder line fill the last registered folder.
//
// A `string` or [[Core.String]] field takes a text: the rest of the line as written, leading
// blanks excluded, so `#` is part of it and starts no comment. A text that starts with `"` is a
// quoted literal instead, which keeps leading blanks, decodes `\t`, `\n` and `\"`, and may be
// followed by a comment; quote a text that starts with `"` or `$`. A `string` field views text
// the tweak file keeps, so it stays valid only as long as the tweak file.
//
// The registered instances are borrowed and must outlive the parsing calls.
struct TweakFile
{
    public
    {
        folders:  Array!{Folder}      // Registered struct instances, in registration order
        assigned: HashSet!{*void}     // Address of every value a parsed line assigned, `$` copies included
    }

    private
    {
        texts:    ConcatBuffer     // Storage of the text that `string` fields view.
        expected: u64     // Index of the field after the last one found: most texts keep the order of the struct.
    }
}

// One value of a folder, located by name.
//
// A name reaches a nested struct through '.', so `signature.ground` names one value even though
// the folder keeps `signature` as a single field.
private struct FieldPath
{
    offset: u64     // Byte offset of the value inside the folder.
    type:   maybe typeinfo     // Type the path ends on, or null when the name resolves to nothing.
}

// A `$` reference, copied once every line is read.
private struct PendingReference
{
    #[Swag.View]
    folder:      *Folder       // Folder that both values belong to.
    source:      FieldPath     // Value to copy.
    destination: FieldPath     // Value to replace.
}

impl TweakFile
{
    // Reads a value name, which walks into a nested struct at each '.'.
    private func parseName(str: string)->string fail
    {
        var count = (try StrConv.parseIdentifier(str)).count
        while count + 1 < str.count and str[count] == '.'_u8
        {
            let part = try StrConv.parseIdentifier(str[count + 1 to])
            count += 1 + part.count
        }

        return str[until count]
    }

    // Finds a field of a folder, from the one after the last found.
    private mtd findField(type: typeinfo, name: string)->maybe *const TypeField
    {
        let fields = (assume cast(*const TypeInfoStruct, type)).fields
        if fields == null
        {
            return null
        }

        if .expected >= fields.count or not fields[.expected].hasName(name)
        {
            let field = Reflection.findField(type, name)
            if field == null
            {
                return null
            }

            .expected = (cast(u64, field) - cast(u64, ref fields[0])) / #sizeof(TypeField)
        }

        .expected += 1
        return ref fields[.expected - 1]
    }

    // Resolves `name` against `type`, one segment per '.'.
    private mtd resolveName(type: typeinfo, name: string)->FieldPath
    {
        var result: #returntype
        var current = type
        var rest    = name

        for
        {
            // The fields of a text or of an array describe its storage, which only its methods can change.
            if current == String or Reflection.isDynamicArray(current)
            {
                return {}
            }

            let dot     = Slice.findLinear(rest, '.'_u8)
            let segment = dot == Swag.U64.Max ? rest.count : dot
            let field   = current == type ? .findField(type, rest[until segment]) : Reflection.findField(current, rest[until segment])
            if not field
            {
                return {}
            }

            result.offset += field.offset
            current       = unwrap field.pointedType()
            if dot == Swag.U64.Max
            {
                break
            }

            rest = rest[segment + 1 to]
        }

        result.type = current
        return result
    }

    // Registers the struct instance `folder` so tweak lines can fill its fields.
    //
    // `folder` is borrowed and must outlive every later parsing call.
    mtd registerFolder!{T}(folder: *T)
    {
        #static if not Reflection.isStruct(T)
        {
            #error("type should be a struct")
        }

        .registerFolder(#typeof(T), folder)
    }

    // Registers the struct instance at `folder`, described by `type`; prefer the typed overload.
    //
    // `type` must be a struct type. `folder` is borrowed and must outlive every later parsing call.
    mtd registerFolder(type: typeinfo, folder: *void)
        where .folders keeps folder
        where ends .folders
    {
        Swag.assert(Reflection.isStruct(type), "a tweak folder must be a struct")
        .folders.add(Folder{type, folder})
    }

    // Gives the text `value` to the [[Core.String]] at `destination`.
    private func assignOwnedText(destination: [*] u8, value: *const String)
    {
        #[Swag.Trusted("The type of the field says that a String is there")]
        {
            deref cast(*String, destination) = deref value
        }
    }

    // Keeps the bytes of `value` in `texts`, and gives them to the `string` at `destination`.
    private func assignKeptText(destination: [*] u8, texts: *ConcatBuffer, value: *const String)
        where ends texts.firstBucket
    {
        let bytes = texts.reserveInPlace(value.length)
        Slice.copy(bytes, value.toSlice())
        #[Swag.Trusted("The buffer keeps these bytes for the field, whose type says that a 'string' is there")]
        {
            deref cast(*string, destination) = cast(string, bytes)
        }
    }

    // Decodes the text value `text` onto the `string` or [[Core.String]] at `destination`.
    //
    // `text` is the rest of the line. A quoted literal may only be followed by a comment, and
    // nothing is assigned when it is malformed.
    private mtd parseText(destination: [*] u8, type: typeinfo, text: string) fail
    {
        var value: String
        if text[0] == '"'
        {
            let eat  = try StrConv.parseString(ref value, text)
            let rest = Tokenize.eatSpaces(Tokenize.eatCount(text, cast(u64, eat)))
            if rest.count and rest[0] != '#'
            {
                fail SyntaxError{"invalid characters after value"}
            }
        }
        else
        {
            value = text
        }

        if type == String
        {
            assignOwnedText(destination, ref value)
            return
        }

        assignKeptText(destination, ref .texts, ref value)
    }

    // Reads the tweak file `fileName` and fills the registered folders from it.
    mtd parseFile(fileName: string) fail
        where ends .assigned
        where ends .texts.firstBucket
        where ends .folders
    {
        let bytes = try File.readAllBytes(fileName)
        try .parse(Tokenize.splitLines(cast(string, bytes.toSlice())))
    }

    // Fills the registered folders from the tweak text `content`.
    mtd parse(content: string) fail
        where ends .assigned
        where ends .texts.firstBucket
        where ends .folders
    {
        try .parse(Tokenize.splitLines(content))
    }

    // Fills the registered folders from tweak `lines`.
    //
    // At least one folder must be registered. A malformed line fails with a
    // [[Core.Errors.SyntaxError]] whose `line` is one-based; the fields assigned before it keep
    // their new values.
    mtd parse(lines: Array!{string}) fail
        where ends .assigned
        where ends .texts.firstBucket
        where ends .folders
        where .assigned apart from lines
        where .folders apart from lines
        where .texts.firstBucket apart from lines
    {
        Swag.assert(not .folders.isEmpty())

        var pendingReferences: Array!{PendingReference}
        var currentFolder = .folders.backPtr()
        for rawLine, lineIndex in lines
        {
            let line = lineIndex + 1
            if not Utf8.isValid(cast([..] const u8, rawLine))
            {
                fail SyntaxError{"tweak file is not valid UTF-8", line: line}
            }

            let content = Tokenize.eatSpaces(rawLine)
            if content.count == 0 or content[0] == '#'
            {
                continue
            }

            if content[0] == '/'
            {
                currentFolder = try .parseFolder(content[1 to], line)
            }
            else
            {
                try .parseField(currentFolder, content, line, ref pendingReferences)
            }
        }

        try copyReferences(ref pendingReferences)
    }

    // Returns the folder that the name after a '/' selects.
    private mtd parseFolder(text: string, line: u64)->*Folder fail
        where result from .folders
    {
        let name = catch parseName(text) { fail SyntaxError{"invalid folder name", line: line} }
        let rest = Tokenize.eatSpaces(text[name.count to])
        if rest.count and rest[0] != '#'
        {
            fail SyntaxError{"invalid characters after folder name", line: line}
        }

        // A tweak written for 'Gui.ThemeColors' simply says '/ThemeColors'. The name can also
        // spell out the namespace, in full or from any of its parts.
        for ref folder in .folders
        {
            let structType = assume cast(*const Swag.TypeInfoStruct, folder.type)
            let fullName   = folder.type.fullname orelse ""
            if folder.type.name == name or
               structType.structName == name or
               fullName == name or
               (fullName.count > name.count and
                fullName[fullName.count - name.count - 1] == '.' and
                Utf8.endsWith(fullName, name))
            {
                return folder
            }
        }

        let message = Format.toString("unknown folder [[%]]", name)
        fail SyntaxError{Errors.mkString(message), line: line}
    }

    // Assigns the field that `text` declares, or records the reference it makes.
    private mtd parseField(folder: *Folder, text: string, line: u64, references: *Array!{PendingReference}) fail
        where ends .assigned
        where ends .texts.firstBucket
        where ends references
        where references keeps folder
    {
        let name = catch parseName(text) { fail SyntaxError{"invalid value name", line: line} }
        let path = .resolveName(folder.type, name)
        if not path.type
        {
            let message = Format.toString("value [[%]] not found in folder [[%]]", name, folder.type.name)
            fail SyntaxError{Errors.mkString(message), line: line}
        }

        let value = Tokenize.eatSpaces(text[name.count to])
        if not value.count
        {
            fail SyntaxError{"missing value", line: line}
        }

        let destination = cast([*] u8, folder.data) + path.offset
        var remaining: string
        if value[0] == '$'
        {
            let sourceName = catch parseName(value[1 to]) { fail SyntaxError{"invalid reference name", line: line} }
            let source     = .resolveName(folder.type, sourceName)
            if not source.type
            {
                let message = Format.toString("reference [[%]] not found in folder [[%]]", sourceName, folder.type.name)
                fail SyntaxError{Errors.mkString(message), line: line}
            }

            if path.type != source.type
            {
                let message = Format.toString("reference [[%]] type mismatch", sourceName)
                fail SyntaxError{Errors.mkString(message), line: line}
            }

            references.add({folder, source, path})
            .assigned.add(destination)
            remaining = value[1 + sourceName.count to]
        }
        else
        {
            .assigned.add(destination)

            // A text owns the rest of its line, so it is read apart from the value grammar,
            // where '#' starts a comment.
            if Reflection.isString(path.type) or path.type == String
            {
                catch .parseText(destination, path.type, value) { fail SyntaxError{"invalid text value", line: line} }
                return
            }

            remaining = catch StrConv.parseValue(destination, path.type, value) { fail SyntaxError{"invalid value", line: line} }
            if remaining.count and not Latin1.isSpace(remaining[0]) and remaining[0] != '#'
            {
                fail SyntaxError{"syntax error in value", line: line}
            }
        }

        remaining = Tokenize.eatSpaces(remaining)
        if remaining.count and remaining[0] != '#'
        {
            fail SyntaxError{"invalid characters after value", line: line}
        }
    }

    // Returns the index of the reference that still has to fill what `reference` reads, or [[Swag.U64.Max]].
    private func findDependency(references: *const Array!{PendingReference}, reference: PendingReference)->u64
    {
        for candidate, index in references where reference.folder == candidate.folder and
                                                 reference.source.offset == candidate.destination.offset and
                                                 reference.source.type == candidate.destination.type
        {
            return index
        }

        return Swag.U64.Max
    }

    // Copies every referenced value, after the values it reads itself are settled.
    private func copyReferences(references: *Array!{PendingReference}) fail
    {
        while not references.isEmpty()
        {
            // Follow what each reference reads until one reads a settled value. A chain without
            // a cycle visits every reference at most once, so a longer one has closed a loop.
            var ready = 0_u64
            var hops  = 0_u64
            for
            {
                let dependency = findDependency(references, references[ready])
                if dependency == Swag.U64.Max
                {
                    break
                }

                hops += 1
                if hops >= references.count
                {
                    fail SyntaxError{"tweak references form a cycle through '$'"}
                }

                ready = dependency
            }

            let reference = references[ready]
            let data      = cast([*] u8, reference.folder.data)
            Reflection.assign(data + reference.destination.offset,
                              data + reference.source.offset,
                              unwrap reference.destination.type)
            references.removeAt(ready)
        }
    }
}
