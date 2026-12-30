#global private
const SelfBytes = #include(#file)

// #include reads own file as byte array
#test
{
    #assert(#typeof(SelfBytes) == #type [SelfBytes.count] u8)

    Swag.require(SelfBytes.count > 16)
    Swag.require(SelfBytes[0] == '#'_u8)
    Swag.require(SelfBytes[1] == 'g'_u8)
}

// #include result is mutable when assigned to var
#test
{
    var copy = #include(#file)
    copy[0] = 'H'_u8
    Swag.require(copy[0] == 'H'_u8)
    Swag.require(copy[1] == 'g'_u8)
}
