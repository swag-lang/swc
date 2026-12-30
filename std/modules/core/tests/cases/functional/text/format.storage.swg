#global private

using Swag

#test
{
    var dest: String
    Format.replaceString(ref dest, "fresh %", "value")
    Swag.require(isExactString(dest, "fresh value"))
    Swag.require(dest.storage()[dest.count] == 0)
}

#test
{
    var dest: String = "small"
    Format.replaceString(ref dest, "a replacement larger than inline storage: %", 42)
    Swag.require(isExactString(dest, "a replacement larger than inline storage: 42"))
    Swag.require(dest.storage()[dest.count] == 0)
}

#test
{
    var dest: String = "abcdefghijklmnopqrstuvwxyz"
    let storage      = dest.buffer
    Format.replaceString(ref dest, "%", "short")
    Swag.require(isExactString(dest, "short"))
    Swag.require(dest.buffer == storage)
    Swag.require(dest.storage()[dest.count] == 0)
    Format.replaceString(ref dest, "")
    Swag.require(dest.isEmpty())
    Swag.require(dest.buffer == storage)
    Swag.require(dest.storage()[0] == 0)
}

// An empty text is terminated, in the storage that the string has and in a new one.
#test
{
    var text: String
    Format.replaceString(ref text, "")
    Swag.require(text.toString() == "" and text.storage()[0] == 0)

    text = "some text that needs a block of its own, longer than what is inline"
    Format.replaceString(ref text, "")
    Swag.require(text.toString() == "" and text.storage()[0] == 0)

    Format.replaceString(ref text, "-%", 12)
    Swag.require(text.toString() == "-12" and text.storage()[3] == 0)
}
