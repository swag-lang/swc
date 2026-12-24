#global public
#global namespace Ogl

using Swag

// BEGIN GENERATED ogl.1.2.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyTexSubImage3D = func(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glCopyTexSubImage3D: maybe extType_glCopyTexSubImage3D
public func glCopyTexSubImage3D(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glCopyTexSubImage3D
    exfn_(target, level, xoffset, yoffset, zoffset, x, y, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawRangeElements = func(mode: GLenum, start: GLuint, end: GLuint, count: GLsizei, type: GLenum, indices: maybe *const void)
internal var ext_glDrawRangeElements: maybe extType_glDrawRangeElements
public func glDrawRangeElements(mode: GLenum, start: GLuint, end: GLuint, count: GLsizei, type: GLenum, indices: maybe *const void)
{
    let exfn_ = unwrap ext_glDrawRangeElements
    exfn_(mode, start, end, count, type, indices)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexImage3D = func(target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glTexImage3D: maybe extType_glTexImage3D
public func glTexImage3D(target: GLenum, level: GLint, internalformat: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, border: GLint, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glTexImage3D
    exfn_(target, level, internalformat, width, height, depth, border, format, type, pixels)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexSubImage3D = func(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
internal var ext_glTexSubImage3D: maybe extType_glTexSubImage3D
public func glTexSubImage3D(target: GLenum, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei, format: GLenum, type: GLenum, pixels: maybe *const void)
{
    let exfn_ = unwrap ext_glTexSubImage3D
    exfn_(target, level, xoffset, yoffset, zoffset, width, height, depth, format, type, pixels)
}
// swc-format on
// END GENERATED

const GL_SMOOTH_POINT_SIZE_RANGE       = 0x0B12
const GL_SMOOTH_POINT_SIZE_GRANULARITY = 0x0B13
const GL_SMOOTH_LINE_WIDTH_RANGE       = 0x0B22
const GL_SMOOTH_LINE_WIDTH_GRANULARITY = 0x0B23
const GL_UNSIGNED_BYTE_3_3_2           = 0x8032
const GL_UNSIGNED_SHORT_4_4_4_4        = 0x8033
const GL_UNSIGNED_SHORT_5_5_5_1        = 0x8034
const GL_UNSIGNED_INT_8_8_8_8          = 0x8035
const GL_UNSIGNED_INT_10_10_10_2       = 0x8036
const GL_RESCALE_NORMAL                = 0x803A
const GL_TEXTURE_BINDING_3D            = 0x806A
const GL_PACK_SKIP_IMAGES              = 0x806B
const GL_PACK_IMAGE_HEIGHT             = 0x806C
const GL_UNPACK_SKIP_IMAGES            = 0x806D
const GL_UNPACK_IMAGE_HEIGHT           = 0x806E
const GL_TEXTURE_3D                    = 0x806F
const GL_PROXY_TEXTURE_3D              = 0x8070
const GL_TEXTURE_DEPTH                 = 0x8071
const GL_TEXTURE_WRAP_R                = 0x8072
const GL_MAX_3D_TEXTURE_SIZE           = 0x8073
const GL_BGR                           = 0x80E0
const GL_BGRA                          = 0x80E1
const GL_MAX_ELEMENTS_VERTICES         = 0x80E8
const GL_MAX_ELEMENTS_INDICES          = 0x80E9
const GL_CLAMP_TO_EDGE                 = 0x812F
const GL_TEXTURE_MIN_LOD               = 0x813A
const GL_TEXTURE_MAX_LOD               = 0x813B
const GL_TEXTURE_BASE_LEVEL            = 0x813C
const GL_TEXTURE_MAX_LEVEL             = 0x813D
const GL_LIGHT_MODEL_COLOR_CONTROL     = 0x81F8
const GL_SINGLE_COLOR                  = 0x81F9
const GL_SEPARATE_SPECULAR_COLOR       = 0x81FA
const GL_UNSIGNED_BYTE_2_3_3_REV       = 0x8362
const GL_UNSIGNED_SHORT_5_6_5          = 0x8363
const GL_UNSIGNED_SHORT_5_6_5_REV      = 0x8364
const GL_UNSIGNED_SHORT_4_4_4_4_REV    = 0x8365
const GL_UNSIGNED_SHORT_1_5_5_5_REV    = 0x8366
const GL_UNSIGNED_INT_8_8_8_8_REV      = 0x8367
const GL_ALIASED_POINT_SIZE_RANGE      = 0x846D
const GL_ALIASED_LINE_WIDTH_RANGE      = 0x846E
const GL_UNSIGNED_INT_2_10_10_10_REV   = 0x8368
