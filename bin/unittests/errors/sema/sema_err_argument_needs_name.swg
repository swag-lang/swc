#global private

func move(src: s32, #[Swag.Named] dst: s32)->s32 => src * 10 + dst
func scale!{T}(value: T, #[Swag.Named] factor: T)->T => value * factor

struct Mover {}
impl Mover
{
    mtd put(x: s32, #[Swag.Named] times: s32)->s32 => x * times
}

#test { var r = move(1, 2) }                       // swc-expected-error {{sema_err_argument_needs_name}}
#test { var r = move(1, 2) }                       // swc-expected-error {{parameter 'dst' of 'move' needs a named argument}}
#test { var r = scale!{s32}(2, 3) }                // swc-expected-error {{sema_err_argument_needs_name}}
#test { var m: Mover; var r = m.put(2, 3) }        // swc-expected-error {{sema_err_argument_needs_name}}
