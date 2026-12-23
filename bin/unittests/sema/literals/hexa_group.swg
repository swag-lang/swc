#global private

// A hexadecimal group that starts like `F32` or `F64` is made of digits. The suffix is a whole word.
#assert(0x1234_F320 == 0x1234F320)
#assert(0x1_F64_0 == 0x1F640)
#assert(0x1_f32_0 == 0x1f320)
