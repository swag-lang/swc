#global internal

func gradientWideCorners()->FillGradient4Context
{
    // At y=2 of four, the red result at x=0 distinguishes fused
    // interpolation from separately rounded multiplication and addition.
    return {Color.fromArgb(50, 0, 12, 190), Color.fromArgb(57, 1, 15, 193),
            Color.fromArgb(210, 3, 115, 90), Color.fromArgb(213, 5, 116, 94)}
}

func gradientContrastCorners()->FillGradient4Context
{
    return {Color.fromArgb(1, 15, 147, 161), Color.fromArgb(203, 179, 23, 18),
            Color.fromArgb(210, 237, 114, 7), Color.fromArgb(19, 13, 69, 244)}
}

func fillNativeCornerGradient(image: *Image, corners: *const FillGradient4Context)
    where lends image
{
    image.fillGradient(corners.topLeft, corners.topRight, corners.bottomLeft, corners.bottomRight)
}
