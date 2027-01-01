#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Errors

const PackageSignature          = 0x9E2A83C1_u32

private const PackageLocalizationVersion = 516_u32
private const PackageOwnerVersion         = 518_u32
private const NonOuterImportVersion      = 520_u32
private const LatestUE4ObjectVersion     = 522_u32

struct ObjectExport
{
    classIndex: s32
    outer:      s32
    nameIndex:  u32
    number:     u32
    flags:      u32
    size:       u64
    offset:     u64
}

struct ObjectImport
{
    outer:     s32
    nameIndex: u32
    number:    u32
}

struct Property
{
    nameIndex: u32
    typeIndex: u32
    arrayIndex: u32
    data:      [..] const u8 = []
    truth:     bool
}

struct Package
{
    data:                 Array!{u8}
    mapped:               File.MappedRegion
    path:                 String
    version:              u32
    bulkStart:            u64
    softPathCount:        u32
    softPathOffset:       u32
    renderingVersion:     s32 = -1
    reflectionVersion:    s32 = -1
    mobileVersion:        s32 = -1
    editorVersion:        s32 = -1
    skeletalVersion:      s32 = -1
    mainStreamVersion:    s32 = -1
    releaseStreamVersion: s32 = -1
    fortniteVersion:      s32 = -1
    frostyVersion:        s32 = -1
    fortniteRelease:     s32 = -1
    names:                Array!{String}
    imports:              Array!{ObjectImport}
    exports:              Array!{ObjectExport}
}

impl Package
{
    func load(path: string)->Package fail
    {
        // Keep large editor packages file-backed. Only the tables and the exports
        // actually requested by the scene need to become resident.
        var file = try File.MappedFile.open(path, share: .Read | .Delete)
        var result = Package{path: String.from(path), mapped: try file.mapAll()}
        return try parse(#move result)
    }

    // Reads a small package entirely, for a caller that needs most of it: a mapping costs the
    // process more than the read, and its pages would come from the disk one fault at a time.
    func loadWhole(path: string)->Package fail
    {
        const MappedAbove = 1024 * 1024_u64
        if (try File.info(path)).size > MappedAbove
        {
            return try load(path)
        }

        var result = Package{path: String.from(path), data: try File.readAllBytes(path)}
        return try parse(#move result)
    }

    mtd const bytes()->[..] const u8
    {
        if .mapped.isOpen()
        {
            return .mapped.bytes()
        }

        return .data.toSlice()
    }

    // Returns where `part`, a slice of `bytes`, starts.
    mtd const offsetOf(part: [..] const u8)->u64 => cast(u64, part.buffer - .bytes().buffer)

    func decode(data: #move Array!{u8})->Package fail
    {
        return try parse(Package{data: #move data})
    }

    private func parse(result: #move Package)->Package fail
    {
        var reader = Archive{bytes: result.bytes()}
        if (try reader.number!{u32}()) != PackageSignature
        {
            fail InvalidFormatError{"This file is not an Unreal package."}
        }

        let legacy = try reader.number!{s32}()
        if legacy < -9 or legacy > -7
        {
            fail UnsupportedFormatError{"Unsupported Unreal package header version."}
        }

        try reader.skip(4)     // Legacy UE3 version.
        let ue4Version = try reader.number!{u32}()
        if ue4Version == 0
        {
            fail UnsupportedFormatError{"This Unreal package omits its object version. Open the versioned editor package."}
        }

        if ue4Version < PackageLocalizationVersion or ue4Version > LatestUE4ObjectVersion
        {
            fail UnsupportedFormatError{"This Unreal object version is outside the preview's supported range."}
        }

        result.version = legacy <= -8 ? try reader.number!{u32}() : 0
        let version = result.version
        if version and (version < 1000 or version > 1018)
        {
            fail UnsupportedFormatError{"This UE5 object version is outside the preview's supported range."}
        }

        try reader.skip(4)     // Licensee file version.
        if version >= 1016
        {
            try reader.skip(24)     // Saved hash and total header size moved ahead of custom versions.
        }

        let customVersions = try reader.elements()
        for _ in customVersions
        {
            let first    = try reader.number!{u64}()
            let second   = try reader.number!{u64}()
            let revision = try reader.number!{s32}()
            if first == 0x88754AFC12F88B9F_u64 and second == 0x383ABD29A67CD90C_u64
            {
                result.renderingVersion = revision
            }
            else if first == 0x1EC74B8F6B266CEC_u64 and second == 0x0942FC07A30BE4D9_u64
            {
                result.reflectionVersion = revision
            }
            else if first == 0xBB2044E9B02B49B5_u64 and second == 0x52E40360A30432B7_u64
            {
                result.mobileVersion = revision
            }
            else if first == 0xF49442E9E4B068ED_u64 and second == 0x2E46BB41A231DA0B_u64
            {
                result.editorVersion = revision
            }
            else if first == 0xE8584697D78A4A00_u64 and second == 0x487D46B4BAA819B5_u64
            {
                result.skeletalVersion = revision
            }
            else if first == 0xE64F41AB697DD581_u64 and second == 0xBEB7B628AA4A51EC_u64
            {
                result.mainStreamVersion = revision
            }
            else if first == 0x24BD4D46D89B5E42_u64 and second == 0xDF6417798412ACA8_u64
            {
                result.releaseStreamVersion = revision
            }
            else if first == 0xAC644F84601D1886_u64 and second == 0x0DEAC7D6AA16D3DE_u64
            {
                result.fortniteVersion = revision
            }
            else if first == 0x1232494859DA5D52_u64 and second == 0x70B8E98BB8785978_u64
            {
                result.frostyVersion = revision
            }
            else if first == 0x6B234C58E7086368_u64 and second == 0x16265E9184391B70_u64
            {
                result.fortniteRelease = revision
            }
        }

        if version < 1016
        {
            try reader.skip(4)
        }

        discard try reader.text()
        let flags = try reader.number!{u32}()
        if flags & 0x80002200
        {
            fail UnsupportedFormatError{"Unreal preview requires a versioned editor package."}
        }

        let nameCount = try reader.elements()
        let nameAt    = try reader.number!{u32}()
        if version >= 1008
        {
            result.softPathCount  = try reader.elements()
            result.softPathOffset = try reader.number!{u32}()
        }

        discard try reader.text()     // Localization id.
        try reader.skip(8)            // Gatherable text.
        let exportCount = try reader.elements()
        let exportAt    = try reader.number!{u32}()
        let importCount = try reader.elements()
        let importAt    = try reader.number!{u32}()
        if version >= 1015
        {
            try reader.skip(16)     // Verse cell tables.
        }

        if version >= 1014
        {
            try reader.skip(4)     // Metadata offset.
        }

        try reader.skip(20)     // Dependencies, soft references, searchable names and thumbnails.
        if version >= 1018
        {
            try reader.skip(8)     // Import type hierarchies.
        }

        if version < 1016
        {
            try reader.skip(16)     // Package GUID.
        }

        if ue4Version >= PackageOwnerVersion
        {
            try reader.skip(16)     // Persistent GUID.
            if ue4Version < NonOuterImportVersion
            {
                try reader.skip(16)     // Owner's persistent GUID.
            }
        }

        let generations = try reader.elements()
        try reader.skip(cast(u64, generations) * 8)
        for _ in 2
        {
            try reader.skip(10)     // Major, minor, patch and changelist.
            discard try reader.text()
        }

        try reader.skip(4)     // Package compression flags.
        if (try reader.number!{u32}()) != 0
        {
            fail UnsupportedFormatError{"Compressed Unreal package tables are unsupported."}
        }

        try reader.skip(4)     // Package source.
        let extraPackages = try reader.elements()
        for _ in extraPackages
        {
            discard try reader.text()
        }

        try reader.skip(4)     // Asset registry offset.
        result.bulkStart = try reader.number!{u64}()

        reader.offset = nameAt
        for index in nameCount
        {
            if index % 4096 == 0
            {
                try checkCancellation()
            }

            var name = try reader.text()
            try reader.skip(4)     // Legacy name hashes.
            result.names.add(#move name)
        }

        reader.offset = importAt
        for index in importCount
        {
            if index % 4096 == 0
            {
                try checkCancellation()
            }

            try reader.skip(16)     // Class package and class name.
            let outer  = try reader.number!{s32}()
            let name   = try result.readNameIndex(ref reader)
            let number = try reader.number!{u32}()
            if ue4Version >= NonOuterImportVersion
            {
                try reader.skip(8)     // Package name.
            }

            if version >= 1003
            {
                try reader.skip(4)     // Optional import flag.
            }

            result.imports.add({outer: outer, nameIndex: name, number: number})
        }

        reader.offset = exportAt
        for index in exportCount
        {
            if index % 4096 == 0
            {
                try checkCancellation()
            }

            let classIndex = try reader.number!{s32}()
            try reader.skip(8)     // Super and template indices.
            let outer = try reader.number!{s32}()
            let name  = try result.readNameIndex(ref reader)
            let number = try reader.number!{u32}()
            let flags = try reader.number!{u32}()
            let size  = try reader.number!{u64}()
            let start = try reader.number!{u64}()
            try reader.skip(12)     // Forced export and client/server flags.
            if version < 1005
            {
                try reader.skip(16)
            }

            if version >= 1006
            {
                try reader.skip(4)
            }

            try reader.skip(12)     // Package flags, editor and asset flags.
            if version >= 1003
            {
                try reader.skip(4)     // Public hash flag.
            }

            try reader.skip(20)     // Preload dependencies.
            if version >= 1010
            {
                try reader.skip(16)     // Script serialization start and end.
            }

            result.exports.add({classIndex: classIndex, outer: outer, nameIndex: name, number: number,
                                flags: flags, size: size, offset: start})
        }

        return #move result
    }

    mtd const readName(reader: *Archive)->u32 fail
    {
        let index = try .readNameIndex(reader)
        try reader.skip(4)     // Instance number.
        return index
    }

    private mtd const readNameIndex(reader: *Archive)->u32 fail
    {
        let index = try reader.number!{u32}()
        if index >= .names.count
        {
            fail InvalidFormatError{"Invalid Unreal name reference."}
        }

        return index
    }

    mtd const name(index: u32)->string => .names[index].toString()

    mtd const className(object: ObjectExport)->string
    {
        let index = cast(s64, object.classIndex)
        if index < 0 and cast(u64, -index) <= .imports.count
        {
            return .name(.imports[cast(u64, -index - 1)].nameIndex)
        }

        return ""
    }

    mtd const objectData(object: ObjectExport)->Archive fail
    {
        var reader = Archive{bytes: .bytes(), offset: object.offset}
        return {bytes: try reader.read(object.size)}
    }

    mtd const objectReference(object: ObjectExport, propertyName: string)->s32 fail
    {
        var reader = try .objectData(object)
        try .beginObjectProperties(ref reader)
        var property: Property
        while try .readProperty(ref reader, ref property)
        {
            if .name(property.nameIndex) == propertyName and .name(property.typeIndex) == "ObjectProperty"
            {
                var field = Archive{bytes: property.data}
                return try field.number!{s32}()
            }
        }

        return 0
    }

    mtd const readNumberedName(reader: *Archive)->String fail
    {
        let index  = try .readNameIndex(reader)
        let number = try reader.number!{u32}()
        let name   = .name(index)
        return number ? Format.toString("%_%", name, number - 1) : String.from(name)
    }

    mtd const importPath(reference: s32)->String
    {
        var index = -cast(s64, reference) - 1
        for _ in 64
        {
            if index < 0 or cast(u64, index) >= .imports.count
            {
                break
            }

            let imported = .imports[cast(u64, index)]
            let name     = .name(imported.nameIndex)
            if Utf8.startsWith(name, "/")
            {
                return imported.number ? Format.toString("%_%", name, imported.number - 1) : String.from(name)
            }

            index = -cast(s64, imported.outer) - 1
        }

        return ""
    }

    // A standalone editor redirector stores its destination after the UObject payload.
    mtd const assetRedirect()->String fail
    {
        let assetName = Path.fileNameWithoutExtension(.path) orelse ""
        for object in .exports where object.outer == 0 and
                                     .className(object) == "ObjectRedirector" and
                                     .name(object.nameIndex) == assetName
        {
            var reader = try .objectData(object)
            try .beginObjectProperties(ref reader)
            var property: Property
            while try .readProperty(ref reader, ref property)
            {
            }

            if try reader.number!{u32}()
            {
                try reader.skip(16)     // UObject GUID.
            }

            let reference = try reader.number!{s32}()
            let target    = .importPath(reference)
            if not isContentReference(target)
            {
                fail InvalidFormatError{"The Unreal asset redirector has no mounted package destination."}
            }

            let imported = .imports[cast(u64, -cast(s64, reference) - 1)]
            let name = .name(imported.nameIndex)
            if not isContentReference(name) and name != (Path.fileName(target) orelse "")
            {
                fail UnsupportedFormatError{"The Unreal asset redirector targets a subobject."}
            }

            return target
        }

        return ""
    }

    mtd const readSoftPackagePaths()->Array!{String} fail
    {
        var result: Array!{String}
        var reader = Archive{bytes: .bytes(), offset: .softPathOffset}
        for _ in .softPathCount
        {
            var path = try .readNumberedName(ref reader)
            discard try .readName(ref reader)     // Asset name.

            // The subobject string is unused here. Recent packages can omit its terminator.
            let length = cast(s64, try reader.number!{s32}())
            try reader.skip(length < 0 ? cast(u64, -length) * 2 : cast(u64, length))
            result.add(#move path)
        }

        return #move result
    }

    mtd const beginStructArray(reader: *Archive)->u32 fail
    {
        let count = try reader.elements()
        if count and .version < 1012
        {
            var inner = Property{}
            let tag   = try .readPropertyHeader(reader, ref inner)
            if not tag.present or .name(inner.typeIndex) != "StructProperty"
            {
                fail InvalidFormatError{"Invalid Unreal struct array tag."}
            }
        }

        return count
    }

    mtd const readProperty(reader: *Archive, result: *Property)->bool fail
    {
        let header = try .readPropertyHeader(reader, result)
        if not header.present
        {
            return false
        }

        result.data = try reader.read(header.size)
        return true
    }

    private mtd const readPropertyHeader(reader: *Archive, result: *Property)->struct {present: bool, size: u32} fail
    {
        let name = try .readName(reader)
        if .name(name) == "None"
        {
            return {false, 0}
        }

        var kind: u32
        var size, arrayIndex: u32
        var truth = false
        if .version >= 1012
        {
            // Names and arities form a preorder tree with one node per type parameter.
            kind = try .readName(reader)
            var pending = try reader.count(64)
            var visited = 0
            while pending
            {
                discard try .readName(reader)
                pending += (try reader.count(64))
                pending -= 1
                visited += 1
                if visited > 64
                {
                    fail InvalidFormatError{"Unreal property type tree is too large."}
                }
            }

            size = try reader.number!{u32}()
            let flags = try reader.number!{u8}()
            truth = (flags & 0x10) != 0
            if flags & 1
            {
                arrayIndex = try reader.number!{u32}()
            }

            if flags & 2
            {
                try reader.skip(16)
            }

            if flags & 4
            {
                try readPropertyExtensions(reader)
            }
        }
        else
        {
            kind = try .readName(reader)
            size = try reader.number!{u32}()
            arrayIndex = try reader.number!{u32}()
            switch .name(kind)
            {
            case "StructProperty": try reader.skip(24)
            case "BoolProperty":   truth = (try reader.number!{u8}()) != 0
            case "ByteProperty", "EnumProperty", "ArrayProperty", "SetProperty": try reader.skip(8)
            case "MapProperty":    try reader.skip(16)
            default: break
            }

            if try reader.number!{u8}()
            {
                try reader.skip(16)
            }

            if .version >= 1011
            {
                try readPropertyExtensions(reader)
            }
        }

        deref result = {nameIndex: name, typeIndex: kind, arrayIndex: arrayIndex, truth: truth}
        return {true, size}
    }

    mtd const beginObjectProperties(reader: *Archive) fail
    {
        if .version >= 1011 and ((try reader.number!{u8}()) & 2)
        {
            try reader.skip(1)     // Object override operation.
        }
    }

    mtd const skipObjectProperties(reader: *Archive) fail
    {
        try .beginObjectProperties(reader)
        var property = Property{}
        while try .readProperty(reader, ref property) {}
        try skipObjectGuid(reader)
    }

    mtd const readSceneComponentHeader(reader: *Archive, savesBounds = false) fail
    {
        try skipObjectGuid(reader)
        // Fortnite release object version 4 lists here the properties that the construction script changed,
        // each by its owner, its name and its GUID. Their values are among the tagged properties.
        if .fortniteRelease >= 4
        {
            const ReferenceBytes = 28_u64
            try reader.skip(ReferenceBytes * try reader.elements(ReferenceBytes))
        }

        // The editor writes an empty static-bounds flag only for components requesting cached bounds.
        if savesBounds and .frostyVersion >= 2 and (try reader.number!{u32}()) != 0
        {
            fail UnsupportedFormatError{"Cooked Unreal scene component bounds are unsupported."}
        }
    }
}

private func skipObjectGuid(reader: *Archive) fail
{
    if try reader.number!{u32}()
    {
        try reader.skip(16)
    }
}

private func readPropertyExtensions(reader: *Archive) fail
{
    let extension = try reader.number!{u8}()
    if extension & 2
    {
        try reader.skip(5)     // Override mode and experimental override flag.
    }
}
