#global private

func readAutoNamedTupleThroughDecltype(seed: s32)->s32
{
    let capture = seed + 1
    let masks   = seed + 2
    var params  = {capture, boundRects: seed + 3, masks}
    let raw     = cast(*void, ref params)
    let p       = cast(*#decltype(params), raw)
    return p.capture + p.boundRects + p.masks
}

#test
{
    Swag.require(readAutoNamedTupleThroughDecltype(10) == 36)
}
