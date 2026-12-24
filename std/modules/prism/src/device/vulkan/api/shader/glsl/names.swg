#global internal
#global namespace Vulkan.Shader.Glsl

using Core
using Math

// The names the preprocessor gives a meaning, after the [[Word]] spellings and the extensions.
//
// Any [[NameId]] is a value.
#[Swag.Incomplete]
enum DirectiveName: u32
{
    define = FirstDirectiveName
    undef
    ifdef
    ifndef
    elif
    endif
    error
    pragma
    extension
    version
    line
    include
    defined
    core
    compatibility
    es
    require
    enable
    disable
    warn
    LineMacro        // `__LINE__`
    FileMacro        // `__FILE__`
    VersionMacro     // `__VERSION__`
    VULKAN
    GL_core_profile
    GL_FRAGMENT_PRECISION_HIGH
    GL_NV_geometry_shader_passthrough
    GL_VERTEX_SHADER
    GL_TESSELLATION_CONTROL_SHADER
    GL_TESSELLATION_EVALUATION_SHADER
    GL_GEOMETRY_SHADER
    GL_FRAGMENT_SHADER
    GL_COMPUTE_SHADER
    GL_TASK_SHADER_NV
    GL_MESH_SHADER_NV
    Count

    // Words a directive reads.
    all   = cast(u32, Word.F_all)
    if_   = cast(u32, Word.K_if)
    else_ = cast(u32, Word.K_else)
}

const FirstExtensionName = cast(u32, Word.Count)
const FirstDirectiveName = FirstExtensionName + cast(u32, ExtensionTable.count)
const FirstShaderName    = cast(u32, DirectiveName.Count)

// Characters a name can have.
const MaxNameLength = 1024

// One spelling.
struct NameEntry
{
    key:    Simd.U8x16     // The first 16 bytes, followed by zeros.
    text:   [*] const u8
    length: u32
    macro:  u32     // Place of its definition in the macros of the preprocessor, or zero.
}

// The spellings of a compilation and their [[NameId]]. The [[Word]] spellings are always there.
//
// Reading a table is safe from several threads as long as none interns.
struct NameTable
{
    entries: Array!{NameEntry}     // By id. The text is borrowed from the source or from `texts`.
    slots:   Array!{u32}           // Open addressing hash table of ids, zero when free.
    texts:   TextPool
}

// Text that does not move and goes away all at once.
struct TextPool
{
    blocks:  Array!{Array!{u8}}
    current: u64     // Place of the block that is being filled.
}

impl TextPool
{
    mtd reset()
    {
        .current = 0
        for ref block in .blocks
        {
            block.count = 0
        }
    }

    // Returns a copy of `text`.
    mtd copy(text: string)->string
    {
        const BlockSize = 4096_u64
        while .current < .blocks.count and .blocks[.current].count + text.count > .blocks[.current].capacity
        {
            .current += 1
        }

        if .current == .blocks.count
        {
            var block: Array!{u8}
            block.reserve(Math.max(BlockSize, text.count))
            .blocks.add(#move block)
        }

        let block = ref .blocks[.current]
        let place = block.storage() + block.count
        Memory.copy(place, text.buffer, text.count)
        block.count += text.count
        return Swag.makeString(place, text.count)
    }
}

private const FirstSlotCount = 4096
private const PredefinedSize = 32768

// The predefined spellings, end to end, and the hash table that holds them.
private struct PredefinedNames
{
    text:    [PredefinedSize] u8
    offsets: [FirstShaderName + 1] u16
    slots:   [FirstSlotCount] u32
    count:   u32
}

private impl PredefinedNames
{
    mtd add(text: string)
    {
        let start = .offsets[.count]
        for value, index in text
        {
            .text[start + index] = value
        }

        // The hash is the one a table looks for, so a clash here is a clash there.
        var slot = hashName(nameKey(text), text) & (FirstSlotCount - 1)
        while .slots[slot]
        {
            slot = (slot + 1) & (FirstSlotCount - 1)
        }

        if .count
        {
            .slots[slot] = .count
        }

        .count += 1
        .offsets[.count] = start + cast(u16, text.count)
    }

    func build()->PredefinedNames
    {
        var result: #returntype

        let words = assume cast(*const Swag.TypeInfoEnum, #typeof(Word))
        for ref value in unwrap words.values where value.name != "Count"
        {
            result.add(value.name == "None" ? "" : (unwrap value.name)[2 to])
        }

        for ref extension in ExtensionTable
        {
            result.add(extension.name)
        }

        let directives = assume cast(*const Swag.TypeInfoEnum, #typeof(DirectiveName))
        for ref value in unwrap directives.values
        {
            switch value.name
            {
            case "Count":        return result
            case "LineMacro":    result.add("__LINE__")
            case "FileMacro":    result.add("__FILE__")
            case "VersionMacro": result.add("__VERSION__")
            default:             result.add(unwrap value.name)
            }
        }

        return result
    }
}

private const Predefined = #run PredefinedNames.build()

// Returns the first 16 bytes of `text`, followed by zeros.
private func nameKey(text: string)->Simd.U8x16
{
    var bytes: [16] u8
    Memory.copy(bytes.buffer, text.buffer, Math.min(text.count, #sizeof(Simd.U8x16)))
    return Simd.load(bytes.buffer)
}

// Mixes 16 bytes into 32 bits.
#[Swag.Inline]
private func mixKey(key: Simd.U8x16)->u32
{
    let halves = cast #bit (Simd.U64x2, key)
    let mixed  = (halves[0] ^ (halves[1] * #wrap 0x9E3779B97F4A7C15)) * #wrap 0xD6E8FEB86659FD93
    return cast(u32, mixed >> 32)
}

// Returns the hash of `text`, whose first 16 bytes are `key`.
#[Swag.Inline]
private func hashName(key: Simd.U8x16, text: string)->u32
{
    var hash = mixKey(key)
    if text.count > 16
    {
        // The last 16 bytes overlap the ones before instead of a partial read.
        var offset = 16_u64
        while offset < text.count
        {
            let start = Math.min(offset, text.count - 16)
            hash   = Math.rol(hash, 5) ^ mixKey(Simd.load(text.buffer + start))
            offset += 16
        }
    }

    return hash
}

impl NameTable
{
    // Leaves only the predefined names.
    mtd reset()
        where ends .entries
        where ends .slots
    {
        if .entries.count < FirstShaderName
        {
            .entries.reserve(2 * FirstShaderName)
            for id in FirstShaderName
            {
                let start = Predefined.offsets[id]
                let text  = Swag.makeString(Predefined.text.buffer + start, Predefined.offsets[id + 1] - start)
                .entries.add({nameKey(text), text.buffer, cast(u32, text.count), 0})
            }

            .slots.reserve(FirstSlotCount)
        }

        .entries.count = FirstShaderName
        .slots.count   = FirstSlotCount
        Memory.copy(.slots.storage(), Predefined.slots.buffer, #sizeof(#typeof(Predefined.slots)))
        .texts.reset()
    }

    // Returns the id of `text`, new if no name has this spelling yet. Copies what it keeps.
    mtd intern(text: string)->NameId
        where ends .entries
        where ends .slots
    {
        let known = .entries.count
        let id    = .findText(text)
        if .entries.count > known
        {
            .entries[id].text = .texts.copy(text).buffer
        }

        return id
    }

    #[Swag.Inline]
    {
        mtd const text(id: NameId)->string => Swag.makeString(.entries[id].text, .entries[id].length)

        // Returns the id of `text`. A new name borrows `text`.
        mtd findText(text: string)->NameId
            where ends .entries
            where ends .slots => .find(nameKey(text), text)

        // Returns the id of `text`, whose first 16 bytes are `key`. A new name borrows `text`.
        mtd find(key: Simd.U8x16, text: string)->NameId
            where ends .entries
            where ends .slots
        {
            let hash    = hashName(key, text)
            let mask    = cast(u32, .slots.count) - 1
            let slots   = .slots.storage()
            let entries = .entries.storage()
            var slot    = hash & mask
            var id      = slots[slot]
            while id
            {
                let entry = entries + id
                if entry.length == text.count and
                   Simd.bitmask(entry.key == key) == 0xFFFF and
                   (text.count <= 16 or sameTail(entry.text, text))
                {
                    return id
                }

                slot = (slot + 1) & mask
                id   = slots[slot]
            }

            return .add(key, text, slot)
        }
    }
}

// Returns whether two texts of the same length above 16 bytes agree after their first 16.
private func sameTail(other: [*] const u8, text: string)->bool
{
    var offset = 16_u64
    while offset < text.count
    {
        let start = Math.min(offset, text.count - 16)
        if Simd.bitmask(Simd.load(other + start) == Simd.load(text.buffer + start)) != 0xFFFF
        {
            return false
        }

        offset += 16
    }

    return true
}

private impl NameTable
{
    mtd add(key: Simd.U8x16, text: string, slot: u32)->NameId
    {
        let id = cast(u32, .entries.count)
        .entries.add({key, text.buffer, cast(u32, text.count), 0})
        .slots[slot] = id

        // Half full at most.
        if 2 * .entries.count > .slots.count
        {
            let count = 2 * .slots.count
            .slots.reserve(count)
            .slots.count = count
            Memory.clear(.slots.storage(), count * #sizeof(u32))
            for ref entry, index in .entries where index
            {
                .slots[.freeSlot(entry)] = cast(u32, index)
            }
        }

        return id
    }

    mtd freeSlot(entry: *const NameEntry)->u32
    {
        let mask = cast(u32, .slots.count) - 1
        var slot = hashName(entry.key, Swag.makeString(entry.text, entry.length)) & mask
        while .slots[slot]
        {
            slot = (slot + 1) & mask
        }

        return slot
    }
}
