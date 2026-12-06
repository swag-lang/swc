#global if #command == Swag.CompilerCommand.Test
#global if #os == Swag.TargetOs.Linux
#global private

#test
{
    var window = 0x12345678_u32
    let native = Ogl.Platform.Xcb.nativeWindowHandle(ref window)
    Swag.require(cast(maybe *u32, native) == ref window)
}
