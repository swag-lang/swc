#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

struct Archive
{
    bytes:  [..] const u8
    offset: u64
}

impl Archive
{
    mtd read(count: u64)->[..] const u8 fail
    {
        if .offset > .bytes.count or count > .bytes.count - .offset
        {
            fail InvalidFormatError{"Truncated Unreal package data."}
        }

        let result = .bytes[.offset until .offset + count]
        .offset += count
        return result
    }

    mtd skip(count: u64) fail
    {
        discard try .read(count)
    }

    mtd number!{T}()->T fail => Math.readLittleEndian!{T}(try .read(#sizeof(T)), 0)

    mtd count(maximum: u32)->u32 fail
    {
        let value = try .number!{u32}()
        if value > maximum
        {
            fail InvalidFormatError{"Unreal package count exceeds the supported range."}
        }

        return value
    }

    // Reads the number of the elements that follow, each at least `size` bytes. The bytes left
    // bound it: any other limit would refuse files the editor opens.
    mtd elements(size: u64 = 1)->u32 fail
    {
        let value = try .number!{u32}()
        if value > (.bytes.count - .offset) / size
        {
            fail InvalidFormatError{"An Unreal package count exceeds its data."}
        }

        return value
    }

    mtd text(terminated = true)->String fail
    {
        let length = try .number!{s32}()
        if length == 0
        {
            return {}
        }

        if length > 0
        {
            let raw = try .read(cast(u64, length))
            if terminated and raw[raw.count - 1] != 0
            {
                fail InvalidFormatError{"Unterminated Unreal string."}
            }

            return String.from(cast(string, raw[until raw.count - (terminated ? 1 : 0)]))
        }

        var units: Array!{u16}
        for _ in cast(u64, -cast(s64, length))
        {
            units.add(try .number!{u16}())
        }

        if terminated and units.back() != 0
        {
            fail InvalidFormatError{"Unterminated Unreal wide string."}
        }

        if terminated
        {
            units.removeBack()
        }
        return Utf8.fromUtf16(units.toSlice())
    }

    mtd float32()->f32 fail => cast #bit(f32, try .number!{u32}())
    mtd float64()->f64 fail => cast #bit(f64, try .number!{u64}())
}
