#global if #os == Swag.TargetOs.Windows
#global private
#global #[Swag.StrictSafety]

using Swag

// The x64 ABI pads pointer fields after the DWORD members of the layered-window descriptor.
#test
{
    Swag.require(#sizeof(UPDATELAYEREDWINDOWINFO) == 80)
    Swag.require(#offsetof(UPDATELAYEREDWINDOWINFO.hdcDst) == 8)
    Swag.require(#offsetof(UPDATELAYEREDWINDOWINFO.pblend) == 56)
    Swag.require(#offsetof(UPDATELAYEREDWINDOWINFO.prcDirty) == 72)
}

func makeWheelWParam(delta: u32)->u64 => cast(u64, delta) << 16

#test
{
    Swag.require(GET_WHEEL_DELTA_WPARAM(makeWheelWParam(0x0078)) == WHEEL_DELTA)
    Swag.require(GET_WHEEL_DELTA_WPARAM(makeWheelWParam(0xFF88)) == -WHEEL_DELTA)
    Swag.require(GET_WHEEL_DELTA_WPARAM(makeWheelWParam(0xFF10)) == -240)
}

// Win32 may sign-extend the packed 32-bit position in the 64-bit message parameter.
#test
{
    let negativeY = cast(LPARAM, cast #bit (s32, 0x8000_FFFF_u32))
    Swag.require(GET_X_LPARAM(negativeY) == -1)
    Swag.require(GET_Y_LPARAM(negativeY) == -32768)

    let positiveY = 0x7FFF_8000_s64
    Swag.require(GET_X_LPARAM(positiveY) == -32768)
    Swag.require(GET_Y_LPARAM(positiveY) == 32767)
}
