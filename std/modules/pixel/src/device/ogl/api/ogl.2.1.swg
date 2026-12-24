#global public
#global namespace Ogl

// BEGIN GENERATED ogl.2.1.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix2x3fv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glUniformMatrix2x3fv: maybe extType_glUniformMatrix2x3fv
public func glUniformMatrix2x3fv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniformMatrix2x3fv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix2x4fv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glUniformMatrix2x4fv: maybe extType_glUniformMatrix2x4fv
public func glUniformMatrix2x4fv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniformMatrix2x4fv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix3x2fv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glUniformMatrix3x2fv: maybe extType_glUniformMatrix3x2fv
public func glUniformMatrix3x2fv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniformMatrix3x2fv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix3x4fv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glUniformMatrix3x4fv: maybe extType_glUniformMatrix3x4fv
public func glUniformMatrix3x4fv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniformMatrix3x4fv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix4x2fv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glUniformMatrix4x2fv: maybe extType_glUniformMatrix4x2fv
public func glUniformMatrix4x2fv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniformMatrix4x2fv
    exfn_(location, count, transpose, value)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformMatrix4x3fv = func(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
internal var ext_glUniformMatrix4x3fv: maybe extType_glUniformMatrix4x3fv
public func glUniformMatrix4x3fv(location: GLint, count: GLsizei, transpose: GLboolean, value: maybe *const GLfloat)
{
    let exfn_ = unwrap ext_glUniformMatrix4x3fv
    exfn_(location, count, transpose, value)
}
// swc-format on
// END GENERATED

const GL_CURRENT_RASTER_SECONDARY_COLOR = 0x845F
const GL_PIXEL_PACK_BUFFER              = 0x88EB
const GL_PIXEL_UNPACK_BUFFER            = 0x88EC
const GL_PIXEL_PACK_BUFFER_BINDING      = 0x88ED
const GL_PIXEL_UNPACK_BUFFER_BINDING    = 0x88EF
const GL_FLOAT_MAT2x3                   = 0x8B65
const GL_FLOAT_MAT2x4                   = 0x8B66
const GL_FLOAT_MAT3x2                   = 0x8B67
const GL_FLOAT_MAT3x4                   = 0x8B68
const GL_FLOAT_MAT4x2                   = 0x8B69
const GL_FLOAT_MAT4x3                   = 0x8B6A
const GL_SRGB                           = 0x8C40
const GL_SRGB8                          = 0x8C41
const GL_SRGB_ALPHA                     = 0x8C42
const GL_SRGB8_ALPHA8                   = 0x8C43
const GL_SLUMINANCE_ALPHA               = 0x8C44
const GL_SLUMINANCE8_ALPHA8             = 0x8C45
const GL_SLUMINANCE                     = 0x8C46
const GL_SLUMINANCE8                    = 0x8C47
const GL_COMPRESSED_SRGB                = 0x8C48
const GL_COMPRESSED_SRGB_ALPHA          = 0x8C49
const GL_COMPRESSED_SLUMINANCE          = 0x8C4A
const GL_COMPRESSED_SLUMINANCE_ALPHA    = 0x8C4B
