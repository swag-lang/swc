#global #[Swag.StrictSafety]
#global private
using Core

// The bytes that a call gives of a view of numbers are those of what its clause names. The function that returns them names this view, as it does for
// a cast of its own (`memory.result_bytes.swg`).

#[Swag.Inline]
func bytesInline!{T}(values: [..] const T)->[..] const u8
    where result from values
{
    #[Swag.Trusted("Each number has this size, and any byte of it can be read")]
    {
        return Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T))
    }
}

func bytesPlain(values: [..] const u64)->[..] const u8
    where result from values
{
    #[Swag.Trusted("Each number has this size, and any byte of it can be read")]
    {
        return Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(u64))
    }
}

func byInline(numbers: [..] const u64)->[..] const u8
    where result from numbers => bytesInline(numbers)

func byVariable(numbers: [..] const u64)->[..] const u8
    where result from numbers
{
    let bytes = bytesInline(numbers)
    return bytes
}

func byPlain(numbers: [..] const u64)->[..] const u8
    where result from numbers => bytesPlain(numbers)

struct Box
{
    items: Array!{u64}
}

// The clause names the list, and not the view of its numbers.
func ofField(box: *const Box)->[..] const u8
    where result from box.items => bytesPlain(box.items.toSlice())     // swc-expected-error {{strict_err_untrusted_operation}}

// Nor the box.
func ofBox(box: *const Box)->[..] const u8
    where result from box => bytesPlain(box.items.toSlice())     // swc-expected-error {{strict_err_untrusted_operation}}

func ofOther(numbers, others: [..] const u64)->[..] const u8
    where result from others => bytesPlain(others.count != 0 ? numbers : numbers)     // swc-expected-error {{strict_err_untrusted_operation}}

func ofOtherInline(numbers, others: [..] const u64)->[..] const u8
    where result from others => bytesInline(others.count != 0 ? numbers : numbers)     // swc-expected-error {{strict_err_untrusted_operation}}

func ofChoice(numbers, others: [..] const u64, isFirst: bool)->[..] const u8
    where result from numbers
    where result from others
{
    return bytesPlain(isFirst ? numbers : others)
}

func ofChoiceUnsaid(numbers, others: [..] const u64, isFirst: bool)->[..] const u8
    where result from others
{
    return bytesPlain(isFirst ? numbers : others)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func twice(numbers: [..] const u64)->[..] const u8
    where result from numbers => bytesPlain(numbers)[8 until 16]

func ofLocal(numbers: [..] const u64)->[..] const u8
    where result from numbers
{
    var list: Array!{u64}
    list.add(numbers.count)
    return bytesPlain(list.toSlice())     // swc-expected-error {{strict_err_escaping_view}}
}

struct Reader
{
    bytes: [..] const u8
}

func stores(reader: *Reader, numbers: [..] const u64)
    where reader.bytes keeps numbers
{
    reader.bytes = bytesPlain(numbers)
}

func storesUnsaid(reader: *Reader, numbers, others: [..] const u64)
    where reader.bytes keeps others
{
    reader.bytes = bytesPlain(others.count != 0 ? numbers : numbers)     // swc-expected-error {{strict_err_untrusted_operation}}
}
