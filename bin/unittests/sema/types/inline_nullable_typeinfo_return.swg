#global private

#[Swag.Inline]
func inlineNullableTypeInfo(value: typeinfo)->maybe typeinfo => value

func semaTest001()
{
    let info:        typeinfo       = s32
    let widenedInfo: maybe typeinfo = inlineNullableTypeInfo(info)

    #assert(#typeof(widenedInfo) == maybe typeinfo)
    Swag.assert(widenedInfo == s32)
}
