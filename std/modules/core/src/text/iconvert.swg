#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

namespace StrConv
{
    // Lets a type write its own text when [[Core.StrConv.convertAny]] formats it.
    interface IConvert
    {
        // Appends the text of the value to `buf`, honoring `convFmt` and the user format `strFormat`.
        //
        // It takes no lock, since a value can be formatted under any lock.
        mtd const convert(buf: *ConcatBuffer, convFmt: ConvertFormat, strFormat: maybe string)
            where ends buf.firstBucket
            where buf.firstBucket apart from me, strFormat
            where never locks
    }
}
