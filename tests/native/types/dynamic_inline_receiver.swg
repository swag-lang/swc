#global private

struct DynamicInlineImage { pixels: maybe *u8 }

impl DynamicInlineImage
{
    #[Swag.Inline]
    mtd const isValid()->bool => .pixels != null
}

interface IDynamicInlineOwner {}
struct DynamicInlineOwner { image: DynamicInlineImage }
impl IDynamicInlineOwner for DynamicInlineOwner {}

#[Swag.Inline]
func dynamicInlineNull(value: maybe *s32)->bool => value == null

#test
{
    var owner: DynamicInlineOwner
    let view:  IDynamicInlineOwner = ref owner
    Swag.require(not assume cast (*DynamicInlineOwner, view).image.isValid())
}

#test
{
    let absent: maybe *s32 = null
    let boxed:  maybe any  = absent
    Swag.require(dynamicInlineNull(assume cast (maybe *s32, boxed)))
}
