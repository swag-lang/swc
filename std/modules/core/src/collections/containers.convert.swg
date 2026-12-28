#global export

// Writes the containers as text.
//
// The elements can show the buffer that receives the text, and nothing proves here that they do not.

impl StrConv.IConvert for Array
{
    mtd const impl convert(buf: *ConcatBuffer, convFmt: StrConv.ConvertFormat, strFormat: maybe string)
        where ends buf.firstBucket
        where buf.firstBucket apart from me, strFormat
    {
        buf.addBytes("[")
        for ref value, i in .toSlice()
        {
            if i
            {
                buf.addBytes(", ")
            }

            StrConv.convert!{T}(buf, deref value, convFmt, strFormat)
        }

        buf.addBytes("]")
    }
}

impl StrConv.IConvert for HashSet
{
    mtd const impl convert(buf: *ConcatBuffer, convFormat: StrConv.ConvertFormat, strFormat: maybe string)
        where ends buf.firstBucket
        where buf.firstBucket apart from me, strFormat
    {
        buf.addBytes("[")
        var first = true
        for k in me
        {
            if not first
            {
                buf.addBytes(", ")
            }

            first = false
            StrConv.convert!{K}(buf, k, convFormat, strFormat)
        }

        buf.addBytes("]")
    }
}

impl StrConv.IConvert for HashTable
{
    mtd const impl convert(buf: *ConcatBuffer, convFmt: StrConv.ConvertFormat, strFormat: maybe string)
        where ends buf.firstBucket
        where buf.firstBucket apart from me, strFormat
    {
        buf.addBytes("[")
        var first = true
        for k, v in me
        {
            if not first
            {
                buf.addBytes(", ")
            }

            first = false

            buf.addBytes("key = ")
            StrConv.convert!{K}(buf, k, convFmt, strFormat)
            buf.addBytes(" value = ")
            StrConv.convert!{V}(buf, v, convFmt, strFormat)
        }

        buf.addBytes("]")
    }
}
