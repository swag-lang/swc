#global private

using Swag

#test
{
    var dest: String = "original"
    let borrowed     = dest.toString()
    Format.replaceString(ref dest, "[%] %", borrowed, borrowed)
    Swag.require(isExactString(dest, "[original] original"))
}
