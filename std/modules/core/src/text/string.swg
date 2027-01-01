#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// The largest capacity, in bytes, that a [[Core.String]] stores inline without allocating.
const StringSmallSize = 16_u64
#assert(#sizeof(String) == 56)

// Selects which letters a case conversion maps.
enum CharacterSet
{
    Latin1      // ASCII and Latin-1 letters only, keeping the byte count.
    Unicode     // Every letter with a Unicode simple case mapping.
}

// Iterates Unicode scalar values decoded lazily from borrowed UTF-8 bytes.
#[Swag.Opaque]
struct StringRunes
{
    bytes: [..] const u8
}

impl StringRunes
{
    // Visits each decoded rune with its zero-based character index and UTF-8 byte offset.
    #[Macro, Swag.CalleeReturn]
    mtd const opVisit!{ptr: bool}(stmt: #code(value: rune, charIndex: Utf8.RuneIndex, byteIndex: Utf8.ByteOffset))
        when not ptr
    {
        Utf8.visitRunes(.bytes, stmt)
    }
}

// Owns a growable UTF-8 buffer, with small strings stored inline.
//
// Like [[Core.Array]], a string is a header over a memory block and that header is part of its
// contract: code that hands `buffer` to a C API then states how much was written sets `length`
// itself. So these fields stay writable, unlike the state of a type that maintains an invariant
// across its fields.
struct String
{
    public
    {
        #[Swag.Owns]
        buffer:    maybe [*] u8             // Storage of the string, inline for a small one.
        length:    u64                      // Number of valid bytes in 'buffer'.
        capacity:  u64                      // Number of bytes 'buffer' can hold, including the zero terminator.
        allocator: maybe IAllocator         // Allocator used to grow the storage.
        padding:   [StringSmallSize] u8     // Inline storage of a small string.
    }
}

impl String
{
    // Returns the length in bytes.
    #[Inline]
    mtd const opCount()->u64 => .length

    // Returns the address of the bytes, null when the string owns no storage.
    #[Inline]
    mtd const opData()->maybe [*] const u8 => .buffer

    // Converts the string implicitly to a `cstring`, a `string` or a `[..] const u8` that borrows its bytes.
    #[Implicit, Inline]
    mtd const opCast()->maybe cstring => .buffer

    #[Implicit, Inline]
    mtd const opCast()->string => .toString()

    #[Implicit, Inline]
    mtd const opCast()->[..] const u8 => .toSlice()

    // Returns the byte storage as a pointer the caller walks itself.
    //
    // A String with no buffer returns a non-null sentinel aligned for bytes. That address must
    // not be dereferenced. An empty String may still own storage; check 'isNullOrEmpty' before
    // reading bytes.
    #[Swag.NeedsTrust("nothing says how many bytes this address has, nor when it ends"), Inline]
    mtd const storage()->[*] u8 => .buffer orelse cast([*] u8, cast(u64, 1))

    // Selects the allocator of the storage, for a string that has no storage yet.
    //
    // With null, the first allocation takes the allocator of the current context.
    #[Swag.Inline]
    mtd setAllocator(allocator: maybe IAllocator)
        where .allocator keeps allocator
    {
        Swag.assert(.buffer == null, "the string already has a storage")
        me.allocator = allocator
    }

    // Makes a string that takes over a block of `capacity` bytes of `allocator`, whose `length` first ones are the text.
    #[Swag.NeedsTrust("the block has 'capacity' bytes, and 'allocator' gave it")]
    internal func fromStorage(allocator: maybe IAllocator, buffer: [*] u8, length, capacity: u64)->String
        where result from allocator
        where ends buffer
    {
        var result: #returntype
        result.allocator = allocator
        result.length    = length
        result.capacity  = capacity
        #[Swag.Trusted("The caller gives the whole block, and keeps nothing of it")]
        {
            result.buffer = buffer
        }

        // The capacity tells an inline storage from a block, and the text needs a byte for its terminator.
        result.grow(Math.max(length + 1, StringSmallSize + 1))
        result.slots()[length] = 0
        return result
    }

    // Returns the address of the storage inside the string.
    #[Inline]
    private mtd inlineStorage()->[*] u8
        where result from .padding
        where never writes => ref .padding[0]

    // Points the header at the storage inside the string.
    #[Inline]
    private mtd showInlineStorage()
    {
        #[Swag.Trusted("The string never keeps the address of another one: 'opPostMove' and 'opPostCopy' take the one of its own bytes")]
        {
            .buffer = .inlineStorage()
        }
    }

    // Returns all the bytes of the storage: the text, its terminator, and the ones that are free.
    #[Inline]
    private mtd slots()->[..] u8
        where result from .buffer
        where never writes
    {
        #[Swag.Trusted("The storage always has 'capacity' bytes: a function that sets one of the two sets both")]
        {
            return Swag.makeSlice(.buffer, .capacity)
        }
    }

    // Tests the source start against used bytes, excluding the terminator and spare capacity.
    #[Inline]
    private mtd const aliasesContent(value: maybe string)->bool
    {
        let buffer = .buffer
        return buffer and value.buffer >= buffer and value.buffer < buffer + .length
    }

    // Replaces the contents with a copy of `value`, which may view this string's own storage.
    //
    // A null `value` empties the string.
    #[Implicit]
    mtd opSet(value: maybe string)
        where ends .buffer
    {
        if value.buffer == null
        {
            .clear()
            return
        }

        // Implicit initialization publishes this body without file-private helpers.
        if .buffer
        {
            let source = value.buffer
            if source >= .buffer and source < .buffer + .length
            {
                let copy = String.from(value)
                .opSet(copy)
                return
            }
        }

        let text = unwrap value
        .grow(text.count + 1)
        .length = text.count
        let bytes = .slots()
        Slice.copy(bytes[until text.count], text)
        bytes[text.count] = 0
    }

    // Borrows the bytes from `first` up to `end`, excluding `end`.
    mtd const opSlice(first, end: u64)->string
    {
        #static if #defined(Swag.SliceEndIsExclusive)
        {
            return .toString()[first until end]
        }
        else
        {
            return .toString()[first to end]
        }
    }

    // Compares two owned strings by their text, including inside composite values.
    mtd const opEquals(other: String)->bool => .opEquals(cast(maybe string, other.toString()))

    // Compares a non-null string view with the owned text.
    mtd const opEquals(other: string)->bool => .opEquals(cast(maybe string, other))

    // Returns whether the string holds the same bytes as `other`.
    mtd const opEquals(other: maybe string)->bool
    {
        if .length != other.count
        {
            return false
        }

        return Swag.stringCmp(.toString(), other)
    }

    // Compares the bytes of the string with `other`, returning -1, 0 or 1.
    mtd const opCompare(other: string)->s32 => Utf8.compare(.toString(), other, .Latin1)

    // Adds `value` to, or subtracts it from, the byte at `index`, wrapping around.
    mtd opIndexAssign!{op: Swag.Operator}(index: u64, value: u8)
        when op == .AddAssign or op == .SubAssign
    {
        Debug.safetyBoundCheck(index < .length, "index out of range")
        let bytes = .toSlice()
        #static switch op
        {
        case .AddAssign: bytes[index] += #wrap value
        case .SubAssign: bytes[index] -= #wrap value
        }
    }

    // Sets the byte at `index`.
    mtd opIndexSet(index: u64, value: u8)
    {
        Debug.safetyBoundCheck(index < .length, "index out of range")
        .toSlice()[index] = value
    }

    // Appends `value` with `+=`: a string, a rune or a byte, or a slice of them appended in order.
    mtd opAssign!{op: Swag.Operator}(value: [..] const string)
        when op == .AddAssign
        where ends .buffer
    {
        // Each string can be a view of this one, whose storage ends when it grows: they are all read before.
        var added: String
        for v in value
        {
            added.append(v)
        }

        .append(added.toString())
    }

    mtd opAssign!{op: Swag.Operator}(value: [..] const rune)
        when op == .AddAssign
        where ends .buffer
    {
        for v in value
        {
            .append(v)
        }
    }

    mtd opAssign!{op: Swag.Operator}(value: [..] const u8)
        when op == .AddAssign
        where ends .buffer
    {
        .append(cast(string, value))
    }

    mtd opAssign!{op: Swag.Operator}(value: maybe string)
        when op == .AddAssign
        where ends .buffer
    {
        .append(value)
    }

    mtd opAssign!{op: Swag.Operator}(value: rune)
        when op == .AddAssign
        where ends .buffer
    {
        .append(value)
    }

    mtd opAssign!{op: Swag.Operator}(value: u8)
        when op == .AddAssign
        where ends .buffer
    {
        .append(value)
    }

    // Points a moved small string back at its own inline storage.
    mtd opPostMove()
    {
        if .buffer and .capacity <= StringSmallSize
        {
            .showInlineStorage()
        }
    }

    // Gives a copied string storage of its own.
    mtd opPostCopy()
        where ends .buffer
    {
        if not .buffer
        {
            return
        }

        if .capacity <= StringSmallSize
        {
            .showInlineStorage()
        }
        else
        {
            .copyStorage()
        }
    }

    // Replaces the storage, which belongs to the string that was copied, by a new one with the same bytes.
    #[Swag.NoInline]
    private mtd copyStorage()
        where ends .buffer
    {
        let copied = .toString()
        .buffer = null
        .capacity, .length = 0
        #[Swag.Trusted("The bytes belong to the string that was copied, and this one has no storage yet that 'reserve' could end")]
        {
            .reserve(copied.count + 1)
            Slice.copy(.slots()[until copied.count], copied)
            .length = copied.count
        }

        .slots()[.length] = 0
    }

    // Releases the allocated storage, if any.
    mtd opDrop()
        where ends .buffer
        where never writes
    {
        if .buffer and .buffer != .inlineStorage()
        {
            .releaseStorage()
        }
    }

    // Kept out of the many places that drop a string: a call costs little beside the release.
    #[Swag.NoInline]
    private mtd releaseStorage()
        where ends .buffer
        where never writes
    {
        Memory.free(.buffer, .capacity, .allocator)
    }

    // Returns the byte at `index`.
    #[Inline]
    mtd const opIndex(index: u64)->u8
    {
        Debug.safetyBoundCheck(index < .length, "index out of range")
        return .toSlice()[index]
    }

    // Returns a mutable borrowed view of the UTF-8 bytes.
    #[Inline]
    mtd bytes()->[..] u8 => .toSlice()

    // Returns an immutable borrowed view of the UTF-8 bytes.
    #[Inline]
    mtd const bytes()->[..] const u8 => .toSlice()

    // Returns a zero-allocation view that decodes Unicode scalar values lazily.
    #[Inline]
    mtd const runes()->StringRunes => {bytes: .toSlice()}

    // Returns a zero-allocation view that traverses the UTF-8 bytes from last to first.
    mtd reversed()->ReversedSlice!{u8} => reverseSlice(.toSlice())

    // Returns an immutable zero-allocation view that traverses the UTF-8 bytes from last to first.
    mtd const reversed()->ConstReversedSlice!{u8} => reverseSlice(.toSlice())

    // Visits each byte with its index, in storage order.
    #[Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(var item, var index: u64))
    {
        let bytes = .toSlice()
        for index in bytes.count
        {
            #static if ptr
            {
                #inject(stmt, item = ref bytes[index], index = index)
            }
            else
            {
                #inject(stmt, item = bytes[index], index = index)
            }
        }
    }

    // Visits each byte with its index through const borrows.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(var item, var index: u64))
    {
        let bytes = .toSlice()
        for index in bytes.count
        {
            #static if ptr
            {
                #inject(stmt, item = ref bytes[index], index = index)
            }
            else
            {
                #inject(stmt, item = bytes[index], index = index)
            }
        }
    }

    // Empties the string, keeping its storage.
    #[Inline]
    mtd clear()
    {
        .length = 0
        let bytes = .slots()
        if bytes.count
        {
            bytes[0] = 0
        }
    }

    // Returns whether the length is zero.
    #[Inline]
    mtd const isEmpty()->bool => .length == 0

    // Returns whether the string owns no storage.
    #[Inline]
    mtd const isNull()->bool => .buffer == null

    // Returns whether the string owns no storage or has zero length.
    #[Inline]
    mtd const isNullOrEmpty()->bool => .buffer == null or .length == 0

    // Makes a null string empty, pointing it at its inline storage.
    mtd ensureNotNull()
    {
        if .buffer
        {
            return
        }

        .useInlineStorage()
    }

    // Replaces every occurrence of the rune `what` with `by`.
    mtd replace(what: rune, by: string)
        where ends .buffer
    {
        // A rune UTF-8 cannot encode never occurs, and would be encoded as the replacement character.
        if not Utf8.isValidRune(what)
        {
            return
        }

        var encoded: [4] u8
        let count = Utf8.encodeRune(encoded, what)
        .replace(cast(string, encoded[until count]), by)
    }

    // Replaces every occurrence of `what` with `by` under the case policy `comparisonType`.
    //
    // An empty `what` changes nothing, and a null `by` removes each occurrence.
    mtd replace(what: string, by: maybe string, comparisonType = Utf8.ComparisonType.Latin1)
        where ends .buffer
    {
        let whatLength = what.count
        if not whatLength or (comparisonType != .UnicodeNoCase and whatLength > .length)
        {
            return
        }

        if .aliasesContent(what)
        {
            let copy = String.from(what)
            .replace(copy, by, comparisonType)
            return
        }

        if .aliasesContent(by)
        {
            let copy = String.from(by)
            .replace(what, copy, comparisonType)
            return
        }

        let byLength = by.count

        // A fixed-width match that never grows can be compacted in place. Move
        // each unchanged span once, even for thousands of CRLF pairs in a shader.
        if comparisonType != .UnicodeNoCase and byLength <= whatLength
        {
            let bytes = .slots()
            var read, write: u64
            while read < .length
            {
                let index = Utf8.indexOf(.toSlice(), what, read, comparisonType)
                if index == Swag.U64.Max
                {
                    break
                }

                if write != read and index > read
                {
                    moveBytes(bytes, write, read, index - read)
                }

                write += index - read
                if byLength
                {
                    Slice.copy(bytes[write until write + byLength], unwrap by)
                    write += byLength
                }

                read = index + whatLength
            }

            if write != read
            {
                moveBytes(bytes, write, read, .length - read + 1)
                .length -= read - write
            }

            return
        }

        var match = Utf8.indexOfMatch(.toSlice(), what, 0, comparisonType)
        if not match.found
        {
            return
        }

        // Every match can change the length: copy each unchanged span once, into a new storage.
        let source = .toString()
        var replaced: String
        replaced.setAllocator(.allocator)
        replaced.grow(.length + byLength + 1)

        var read = 0_u64
        while match.found
        {
            replaced.append(source[read until match.index])
            replaced.append(by)
            read  = match.index + match.length
            match = Utf8.indexOfMatch(source, what, read, comparisonType)
        }

        replaced.append(source[read until])
        Core.swap(me, ref replaced)
    }

    // Moves `num` bytes of `bytes` from the index `source` to the index `target`.
    private func moveBytes(bytes: [..] u8, target, source, num: u64)
    {
        Slice.copyOverlapping(bytes[target until target + num], bytes[source until source + num])
    }

    // Returns the last byte, or 0 when the string is empty.
    mtd back()->u8
    {
        if not .length
        {
            return 0
        }

        return .toSlice()[.length - 1]
    }

    // Removes `byteCount` bytes starting at `byteIndex`.
    mtd remove(byteIndex: u64, byteCount: u64 = 1)
    {
        if not byteCount
        {
            return
        }

        Debug.safetyBoundCheck(isRangeInBounds(.length, byteIndex, byteCount), "index out of range")
        moveBytes(.slots(), byteIndex, byteIndex + byteCount, .length - (byteIndex + byteCount))
        .length -= byteCount
        .slots()[.length] = 0
    }

    // Sets the length to `newLength` bytes, without giving a value to the new ones, and writes the terminator.
    //
    // The first bytes stay as they are, and a growth follows [[Core.String.grow]]: reserve before to choose the capacity.
    // A byte that was written through [[Core.String.storage]] below the capacity stays as it was written.
    #[Swag.NeedsTrust("nothing wrote the new bytes"), Swag.Inline]
    mtd resizeUninitialized(newLength: u64)
        where ends .buffer
    {
        .grow(newLength + 1)
        .length = newLength
        .slots()[newLength] = 0
    }

    // Appends `num` bytes for the caller to write, and returns them.
    //
    // They hold anything until then. A later change of the string can move them. Use [[Core.String.truncate]] to give back
    // those that were not used.
    #[Swag.NeedsTrust("nothing wrote the new bytes")]
    mtd emplaceSlice(num: u64)->[..] u8
        where result from .buffer
        where ends .buffer
    {
        let first = .length
        #[Swag.Trusted("This function needs trust for the same bytes, and says so to its caller")]
        {
            .resizeUninitialized(first + num)
        }

        return .toSlice()[first until]
    }

    // Removes the bytes past `newLength`, which cannot be more than the length, and keeps the storage.
    #[Swag.Inline]
    mtd truncate(newLength: u64)
    {
        Debug.safetyBoundCheck(newLength <= .length, "index out of range")
        .length = newLength
        let bytes = .slots()
        if bytes.count
        {
            bytes[newLength] = 0
        }
    }

    // Removes the last `byteCount` bytes.
    mtd removeBack(byteCount: u64 = 1)
    {
        if not byteCount
        {
            return
        }

        Debug.safetyBoundCheck(byteCount <= .length, "index out of range")
        .length -= byteCount
        .slots()[.length] = 0
    }

    // Inserts the byte `value` at `byteIndex`, which may be the length to append it.
    mtd insert(byteIndex: u64, value: u8)
        where ends .buffer
    {
        if byteIndex == .length
        {
            .append(value)
            return
        }

        Debug.safetyBoundCheck(byteIndex < .length, "index out of range")

        .grow(.length + 2)
        let bytes = .slots()
        moveBytes(bytes, byteIndex + 1, byteIndex, .length - byteIndex + 1)
        bytes[byteIndex] = value
        .length += 1
    }

    // Inserts `value` at `byteIndex`, which may be the length to append it.
    //
    // `value` may view this string's own storage.
    mtd insert(byteIndex: u64, value: string)
        where ends .buffer
    {
        if byteIndex == .length
        {
            .append(value)
            return
        }

        Debug.safetyBoundCheck(byteIndex < .length, "index out of range")
        let insertedBytes = value.count
        if not insertedBytes
        {
            return
        }

        if .aliasesContent(value)
        {
            let copy = String.from(value)
            .insert(byteIndex, copy)
            return
        }

        .grow(.length + insertedBytes + 1)
        let bytes = .slots()
        moveBytes(bytes, byteIndex + insertedBytes, byteIndex, .length - byteIndex + 1)
        Slice.copy(bytes[byteIndex until byteIndex + insertedBytes], value)
        .length += insertedBytes
    }

    // Appends `format` formatted with `values`, following the rules of [[Core.Format.toString]].
    #[Format.CheckedArguments]
    mtd appendFormat(format: string, values: ...)
        where ends .buffer
    {
        .append(Format.toString(format, values))
    }

    // Appends the byte `value`.
    #[Inline]
    mtd append(value: u8)
        where ends .buffer
    {
        .grow(.length + 2)

        let bytes = .slots()
        bytes[.length] = value
        .length        += 1
        bytes[.length] = 0
    }

    // Appends the UTF-8 encoding of `value`, which must be a valid rune.
    mtd append(value: rune)
        where ends .buffer
    {
        Swag.assert(Utf8.isValidRune(value), "invalid rune")
        var encoded: [4] u8
        let encodedBytes = Utf8.encodeRune(encoded, value)
        .grow(.length + encodedBytes + 1)
        let bytes = .slots()
        for i in encodedBytes
        {
            bytes[.length + i] = encoded[i]
        }

        .length        += encodedBytes
        bytes[.length] = 0
    }

    // Appends `value`, which may view this string's own storage.
    mtd append(value: maybe string)
        where ends .buffer
    {
        let concatLength = value.count
        if concatLength == 0
        {
            return
        }

        if .aliasesContent(value)
        {
            let copy = String.from(value)
            .append(copy)
            return
        }

        // `value` is read before the growth can write anything: it does not alias this string's content.
        let source    = unwrap value
        let oldLength = .length
        let newLength = oldLength + concatLength
        .grow(newLength + 1)
        let bytes = .slots()
        Slice.copy(bytes[oldLength until newLength], source)
        .length = newLength
        bytes[newLength] = 0
    }

    // Returns the concatenation of `values`.
    func join(values: string...)->String
    {
        var result: #returntype
        for v in values
        {
            result += v
        }

        return result
    }

    // Returns the concatenation of `values`, with `separator` between each pair.
    func joinWith(separator: string, values: string...)->String
    {
        var result: #returntype
        for v, index in values
        {
            if index
            {
                result += separator
            }

            result += v
        }

        return result
    }

    // Ensures room for `wantedCapacity` bytes, at least doubling the capacity when it grows.
    #[Inline]
    mtd grow(wantedCapacity: u64)
        where ends .buffer
    {
        if wantedCapacity <= .capacity
        {
            return
        }

        .reserve(Math.max(.capacity * 2, wantedCapacity))
    }

    // Sets the capacity to `newCapacity` bytes, including the zero terminator, truncating text that no longer fits.
    //
    // A capacity up to [[Core.StringSmallSize]] uses the inline storage and releases any allocation.
    mtd reserve(newCapacity: u64)
        where ends .buffer
    {
        // Capacity includes the trailing zero byte.
        .length = Math.min(.length, newCapacity ? newCapacity - 1 : 0)
        if .allocator == null
        {
            .allocator = Swag.getContext().allocator
        }

        // A small capacity always uses the inline storage.
        if newCapacity <= StringSmallSize
        {
            // Copy the bytes before releasing their previous allocation.
            if .buffer and .buffer != .inlineStorage()
            {
                Slice.copy(.padding[until .length], .toSlice())
                Memory.free(.buffer, .capacity, .allocator)
            }

            .padding[.length] = 0
            .useInlineStorage()
        }
        // Grow from inline storage into an allocation, or allocate directly when no previous storage exists.
        else if not .buffer or .buffer == .inlineStorage()
        {
            .buffer   = cast([*] u8, Memory.alloc(newCapacity, .allocator))
            .capacity = newCapacity
            let bytes = .slots()
            Slice.copy(bytes[until .length], .padding[until .length])
            bytes[.length] = 0
        }
        // Resize the existing allocation.
        else
        {
            .buffer           = cast([*] u8, Memory.realloc(.buffer, newCapacity, .capacity, .allocator))
            .capacity         = newCapacity
            .slots()[.length] = 0
        }
    }

    // Points the header at the storage inside the string.
    private mtd useInlineStorage()
    {
        .capacity = StringSmallSize
        .showInlineStorage()
    }

    // Removes the white space at the start of the string, as judged by [[Core.Unicode.isSpace]].
    mtd trimStart()
    {
        if not .length
        {
            return
        }

        let bytes = .toSlice()
        var first = Latin1.firstNonSpace(bytes, includeLatin1: false)
        for
        {
            let {c, eat} = Utf8.decodeRune(bytes[first to])
            if not Unicode.isSpace(c)
            {
                break
            }

            first += eat
        }

        .remove(0, first)
    }

    // Removes the white space at the end of the string, as judged by [[Core.Unicode.isSpace]].
    mtd trimEnd()
    {
        if not .length
        {
            return
        }

        let bytes = .toSlice()
        var last  = Latin1.lastNonSpace(bytes, includeLatin1: false)
        for
        {
            let {c, eat} = Utf8.decodeLastRune(bytes[until last])
            if not Unicode.isSpace(c)
            {
                break
            }

            last -= eat
        }

        .removeBack(.length - last)
    }

    // Removes the white space at both ends of the string, as judged by [[Core.Unicode.isSpace]].
    mtd trim()
    {
        .trimStart()
        .trimEnd()
    }

    // Returns the runes of the string, decoded from UTF-8.
    mtd const toRuneArray()->Array!{rune} => Unicode.fromUtf8(.toSlice())

    // Returns a new string holding a copy of `value`.
    //
    // The result owns its bytes and borrows nothing from `value`.
    func from(value: maybe string)->String
        where result from nothing
    {
        var result: #returntype = value
        return result
    }

    // Returns a `string` view of the bytes, borrowing the storage.
    #[Inline]
    mtd const toString()->string
        where result from .buffer
        where never writes
    {
        #[Swag.Trusted("The 'length' first bytes of the storage are the text")]
        {
            return Swag.makeString(.buffer, .length)
        }
    }

    // Returns a mutable view of the bytes, borrowing the storage.
    #[Inline]
    mtd toSlice()->[..] u8
        where result from .buffer
        where never writes
    {
        #[Swag.Trusted("The 'length' first bytes of the storage are the text")]
        {
            return Swag.makeSlice(.buffer, .length)
        }
    }

    // Returns an immutable view of the bytes, borrowing the storage.
    #[Inline]
    mtd const toSlice()->[..] const u8
        where result from .buffer
        where never writes
    {
        #[Swag.Trusted("The 'length' first bytes of the storage are the text")]
        {
            return Swag.makeSlice(.buffer, .length)
        }
    }

    // Replaces the content with the UTF-8 encoding of `runes`, keeping the allocator.
    private mtd setRunes(runes: [..] const rune)
    {
        // Four bytes per rune in the worst case, and one more for the terminator.
        .clear()
        #[Swag.Trusted("The conversion writes the bytes that it counts, and the others leave the string before anything reads them")]
        {
            let reserved = runes.count * 4
            let written  = Utf8.fromUnicode(.emplaceSlice(reserved), runes)
            .removeBack(reserved - written)
        }
    }

    // Converts the string to upper case in place.
    //
    // `.Latin1` keeps the byte count; `.Unicode` re-encodes the whole text.
    mtd makeUpper(set = CharacterSet.Latin1)
        where ends .buffer
    {
        switch set
        {
        case .Latin1:
            Core.Latin1.makeUpper(.toSlice())

        case .Unicode:
            var runes = Core.Unicode.fromUtf8(.toString())
            Core.Unicode.makeUpper(runes.toSlice())
            .setRunes(runes.toSlice())
        }
    }

    // Converts the string to lower case in place.
    //
    // `.Latin1` keeps the byte count; `.Unicode` re-encodes the whole text.
    mtd makeLower(set = CharacterSet.Latin1)
        where ends .buffer
    {
        switch set
        {
        case .Latin1:
            Core.Latin1.makeLower(.toSlice())

        case .Unicode:
            var runes = Core.Unicode.fromUtf8(.toString())
            Core.Unicode.makeLower(runes.toSlice())
            .setRunes(runes.toSlice())
        }
    }

    // Returns a copy of the string converted to upper case, like [[Core.String.makeUpper]].
    mtd const toUpper(set = CharacterSet.Latin1)->String
    {
        var result: #returntype = me
        result.makeUpper(set)
        return result
    }

    // Returns a new string holding `str` converted to upper case, like [[Core.String.makeUpper]].
    //
    // A null input produces an empty string.
    func toUpper(str: maybe string, set = CharacterSet.Latin1)->String
    {
        var result: #returntype = str
        result.makeUpper(set)
        return result
    }

    // Returns a copy of the string converted to lower case, like [[Core.String.makeLower]].
    mtd const toLower(set = CharacterSet.Latin1)->String
    {
        var result: #returntype = me
        result.makeLower(set)
        return result
    }

    // Returns a new string holding `str` converted to lower case, like [[Core.String.makeLower]].
    //
    // A null input produces an empty string.
    func toLower(str: maybe string, set = CharacterSet.Latin1)->String
    {
        var result: #returntype = str
        result.makeLower(set)
        return result
    }

    {
        // Returns whether the string contains `what`, as [[Core.Utf8.contains]] decides.
        mtd const contains(what: u8)->bool            => Utf8.contains(.toSlice(), what)
        mtd const contains(what: rune)->bool          => Utf8.contains(.toSlice(), what)
        mtd const contains(what: string)->bool        => Utf8.contains(.toSlice(), what)
        mtd const contains(what: [..] const u8)->bool => Utf8.contains(.toSlice(), what)

        // Returns whether the string starts with `str` under the case policy `comparisonType`.
        mtd const startsWith(str: string, comparisonType = Utf8.ComparisonType.Latin1)->bool
        {
            return Utf8.startsWith(.toSlice(), str, comparisonType)
        }

        // Returns whether the string ends with `str` under the case policy `comparisonType`.
        mtd const endsWith(str: string, comparisonType = Utf8.ComparisonType.Latin1)->bool
        {
            return Utf8.endsWith(.toSlice(), str, comparisonType)
        }

        // Returns the byte index of the first `what` at or after `startByteIndex`, or `Swag.U64.Max` when it is absent.
        //
        // `startByteIndex` must be in `0..=count`. The bound-check safety category checks this
        // precondition; starting at `count` returns not found.
        mtd const indexOf(what: string, startByteIndex = 0_u64, comparisonType = Utf8.ComparisonType.Latin1)->u64
        {
            return Utf8.indexOf(.toSlice(), what, startByteIndex, comparisonType)
        }

        // Returns the byte index of the first `what` at or after `startByteIndex`, or `Swag.U64.Max` when it is absent.
        //
        // `startByteIndex` must be in `0..=count`. The bound-check safety category checks this
        // precondition; starting at `count` returns not found.
        mtd const indexOf(what: rune, startByteIndex = 0_u64)->u64 => Utf8.indexOf(.toSlice(), what, startByteIndex)
    }
}

impl Hash.IHash32 for String
{
    mtd const impl compute()->u32
    {
        // Same function as the one used for 'string', so a 'String' and the text it
        // holds always hash alike.
        return Hash.hashBytes32(.toSlice())
    }
}
