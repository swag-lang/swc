#global private
#global #[Swag.StrictSafety]

// The coordinates of a canvas put zero at the center and keep circles round.
#test
{
    let frame = Canvas.Frame{width: 200, height: 100, pointer: [200, 50, 0, 0]}
    let right = frame.place([1, 0.5])
    Swag.require(right.x == 2 and right.y == 0)
    let pointer = frame.pointerPlace()
    Swag.require(pointer.x == 2 and pointer.y == 0)
}

// Only the canvas makes the values that give an image or a buffer to a shader. A field that a program can write would turn one of
// them into another, since a structure with the same fields converts.
#test
{
    for type in [#type Canvas.Sampler, #type Canvas.Sampled, #type Canvas.Texels!{.Rgba16F}, #type Canvas.ConstTexels!{.Rgba16F},
                 #type Canvas.Elements!{f32}, #type Canvas.ConstElements!{f32}]
    {
        let info   = assume cast(*const Swag.TypeInfoStruct, type)
        let fields = unwrap info.fields
        Swag.require(info.sizeof == 4 and fields.count == 1)
        Swag.require(cast(bool, fields[0].flags & Swag.TypeValueFlags.Internal), info.name)
    }
}
