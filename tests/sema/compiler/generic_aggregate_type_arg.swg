#global private

func takesType!{T}()->bool
{
    return #sizeof(T) >= 0
}

func semaTest001()
{
    Swag.assert(takesType!{struct { buf: [..] const u8, seek: u64 }}())
    Swag.assert(takesType!{struct { compressed: bool, tmpBuf: *u8 }}())
}
