#global #[Swag.StrictSafety]
#global private

enum ByteValue: u8
{
    Missing = 0
    Present = 1
}

enum WordValue: u16
{
    Present = 42
}

#[Swag.EnumFlags]
enum WideFlags: u64
{
    None  = 0
    Read  = 1
    Write = 0x1_0000_0000_u64
    Both  = Read | Write
}

#test
{
    var present     = ByteValue.Present
    var missing: u8 = 7
    Swag.require(Reflection.enumUnderlyingType(#typeof(ByteValue)) == u8)
    Swag.require(Reflection.enumUnderlyingType(s32) == s32)
    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(Reflection.hasDeclaredValue(#typeof(ByteValue), ref present))
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(not Reflection.hasDeclaredValue(#typeof(ByteValue), ref missing))
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(not Reflection.hasDeclaredValue(null, ref present))
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(not Reflection.hasDeclaredValue(#typeof(ByteValue), null))
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(Reflection.enumName(#typeof(ByteValue), ref present) == "ByteValue.Present")
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(Reflection.enumName(#typeof(ByteValue), null).isEmpty())
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(Reflection.enumName(s32, ref present).isEmpty())
    }

    Swag.require(Reflection.enumValue(#typeof(ByteValue), "Absent") == null)
    Swag.require(Reflection.enumValue(s32, "Present") == null)
    Swag.require(Reflection.enumValue(null, "Present") == null)
}

#test
{
    var present = WordValue.Present
    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(Reflection.hasDeclaredValue(#typeof(WordValue), ref present))
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(Reflection.enumName(#typeof(WordValue), ref present, fullyQualified: false) == "Present")
    }
}

#test
{
    var none             = WideFlags.None
    var both             = WideFlags.Both
    var unknown:     u64 = 0x2_0000_0000_u64
    var partlyKnown: u64 = 0x2_0000_0001_u64

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(Reflection.hasDeclaredValue(#typeof(WideFlags), ref both))
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(not Reflection.hasDeclaredValue(#typeof(WideFlags), ref partlyKnown))
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(Reflection.enumName(#typeof(WideFlags), ref none) == "WideFlags.None")
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(Reflection.enumName(#typeof(WideFlags), ref both) == "WideFlags.Read | WideFlags.Write")
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(Reflection.enumName(#typeof(WideFlags), ref partlyKnown, fullyQualified: false) == "Read")
    }

    #[Swag.Trusted("Each address is null or that of a local of the enum that the description states, or nothing is read through it")]
    {
        Swag.require(Reflection.enumName(#typeof(WideFlags), ref unknown).isEmpty())
    }
}
