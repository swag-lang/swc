#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// Compares two strings, and returns 'true' if they are equal.
func stringCmp(str1: maybe string, str2: maybe string)->bool
{
    let num1 = str1.count
    let num2 = str2.count
    if num1 != num2
    {
        return false
    }

    let data1 = str1.buffer
    let data2 = str2.buffer
    if num1 == 0 or data1 == data2
    {
        return true
    }

    // Different data cannot be equal when either side is null: an equal pair was answered above.
    if data1 == null or data2 == null
    {
        return false
    }

    // Short contents, the common case for names and keys, are compared in place.
    if num1 <= 32
    {
        return __memoryEqualSmall(data1, data2, num1)
    }

    return __memoryEqualLarge(data1, data2, num1)
}
