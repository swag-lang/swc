#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// How an attribute varies in time: a sampled one has the value of its samples whatever its default.
// USD blends numbers linearly between samples, rotations spherically, and holds everything else.
impl Property
{
    // Returns the number of samples, zero for a constant attribute.
    mtd const sampleCount()->u64 => Math.min(.samples.times.count, .samples.values.count)

    // Reports whether the value changes between two samples: files often repeat a constant.
    mtd const varies()->bool
    {
        for index in 1 until Math.max(.sampleCount(), 1_u64)
        {
            let previous = ref .samples.values[index - 1]
            let value    = ref .samples.values[index]
            if value.type != previous.type or
               value.text() != previous.text() or
               not Slice.equals(value.bytes.toSlice(), previous.bytes.toSlice())
            {
                return true
            }
        }

        return false
    }

    // Reports whether the numbers of sample `index` hold until the next one instead of blending.
    mtd const holds(index: u64)->bool
    {
        let value  = ref .samples.values[index]
        let next   = ref .samples.values[index + 1]
        let kind   = elementLayout(value.type).kind
        let blends = kind == .Half or kind == .Float or kind == .Double
        return not blends or next.type != value.type or next.bytes.count != value.bytes.count
    }

    // Returns the value in force at time code `code`, the earlier sample between two, or null when
    // the attribute has none there or blocks it.
    mtd const valueAt(code: f64)->maybe *const Value
    {
        let value = .sampleCount() ? ref .samples.values[.sampleBefore(code)] : ref .value
        return value.isValid() ? value : null
    }

    // Returns the numbers of the value at time code `code`, blended between two samples of the
    // same shape; empty when there is no numeric value.
    mtd const numbersAt(code: f64)->Array!{f64}
    {
        var result: #returntype
        let value = .valueAt(code)
        if value == null
        {
            return result
        }

        let layout = elementLayout(value.type)
        let count  = layout.count ? value.count() * layout.count : 0
        result.reserve(count)
        for index in count
        {
            result.add(value.number(index))
        }

        if not .sampleCount()
        {
            return result
        }

        let before = .sampleBefore(code)
        let start  = .samples.times[before]
        if before + 1 >= .sampleCount() or code <= start
        {
            return result
        }

        let next    = ref .samples.values[before + 1]
        let span    = .samples.times[before + 1] - start
        let blends  = layout.kind == .Half or layout.kind == .Float or layout.kind == .Double
        let matches = next.type == value.type and next.bytes.count == value.bytes.count
        if not blends or not matches or not (span > 0)
        {
            return result
        }

        let factor = (code - start) / span
        if value.type != .Quath and value.type != .Quatf and value.type != .Quatd
        {
            for index in count
            {
                result[index] = result[index] + (next.number(index) - result[index]) * factor
            }

            return result
        }

        for element in count / 4
        {
            let at      = element * 4
            let from    = Rotation{result[at], result[at + 1], result[at + 2], result[at + 3]}
            let target  = Rotation{next.number(at), next.number(at + 1), next.number(at + 2), next.number(at + 3)}
            let blended = from.slerp(target, factor)
            result[at]     = blended.x
            result[at + 1] = blended.y
            result[at + 2] = blended.z
            result[at + 3] = blended.w
        }

        return result
    }

    // Returns what `numbersAt` does in single precision, without a detour for a value that no other
    // sample blends with.
    mtd const floatsAt(code: f64)->Array!{f32}
    {
        var result: #returntype
        let value = .valueAt(code)
        if value == null
        {
            return result
        }

        let before = .sampleCount() ? .sampleBefore(code) : 0
        if before + 1 >= .sampleCount() or code <= .samples.times[before] or .holds(before)
        {
            return value.floats()
        }

        let numbers = .numbersAt(code)
        result.reserve(numbers.count)
        for number in numbers
        {
            result.add(cast(f32, number))
        }

        return result
    }

    private mtd const sampleBefore(code: f64)->u64 => .samples.before(code)
}

impl TimeSamples
{
    // Returns the last sample at or before `code`, the first one when there is none.
    mtd const before(code: f64)->u64
    {
        var low  = 0_u64
        var high = Math.min(.times.count, .values.count)
        while high - low > 1
        {
            let middle = (low + high) / 2
            if .times[middle] <= code
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return low
    }
}

// Reads single values of a prim, with the fallback its schema gives.
impl Prim
{
    // Returns the finite number `name` holds at `code`, else `fallback`.
    mtd const numberAt(name: string, code, fallback: f64)->f64
    {
        let property = .property(name)
        if property == null
        {
            return fallback
        }

        let numbers = property.numbersAt(code)
        return numbers.isEmpty() or not Math.isFinite(numbers[0]) ? fallback : numbers[0]
    }

    // Returns the token `name` holds at `code`, else `fallback`.
    mtd const tokenAt(name: string, code: f64, fallback: string)->string
        where result from me or fallback
    {
        let value = .property(name)?.valueAt(code)
        return value == null or value.strings.isEmpty() ? fallback : value.text()
    }
}

// Returns the elements of an integer array, empty for any other value.
func integersOf(value: *const Value)->Array!{s64}
{
    var result: #returntype
    if value.strings.isEmpty()
    {
        result.resize(value.count())
        if value.type == .Int
        {
            // What indices are, almost always.
            let numbers = scalarsOf!{s32}(value.bytes.toSlice())
            for ref element, index in result
            {
                deref element = numbers[index]
            }

            return result
        }

        for ref element, index in result
        {
            deref element = cast(s64, value.number(index))
        }
    }

    return result
}
