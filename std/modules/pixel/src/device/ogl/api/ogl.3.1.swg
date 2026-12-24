#global public
#global namespace Ogl

using Swag

// BEGIN GENERATED ogl.3.1.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyBufferSubData = func(readTarget: GLenum, writeTarget: GLenum, readOffset: GLintptr, writeOffset: GLintptr, size: GLsizeiptr)
internal var ext_glCopyBufferSubData: maybe extType_glCopyBufferSubData
public func glCopyBufferSubData(readTarget: GLenum, writeTarget: GLenum, readOffset: GLintptr, writeOffset: GLintptr, size: GLsizeiptr)
{
    let exfn_ = unwrap ext_glCopyBufferSubData
    exfn_(readTarget, writeTarget, readOffset, writeOffset, size)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawArraysInstanced = func(mode: GLenum, first: GLint, count: GLsizei, primcount: GLsizei)
internal var ext_glDrawArraysInstanced: maybe extType_glDrawArraysInstanced
public func glDrawArraysInstanced(mode: GLenum, first: GLint, count: GLsizei, primcount: GLsizei)
{
    let exfn_ = unwrap ext_glDrawArraysInstanced
    exfn_(mode, first, count, primcount)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDrawElementsInstanced = func(mode: GLenum, count: GLsizei, type: GLenum, indices: maybe *const void, primcount: GLsizei)
internal var ext_glDrawElementsInstanced: maybe extType_glDrawElementsInstanced
public func glDrawElementsInstanced(mode: GLenum, count: GLsizei, type: GLenum, indices: maybe *const void, primcount: GLsizei)
{
    let exfn_ = unwrap ext_glDrawElementsInstanced
    exfn_(mode, count, type, indices, primcount)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetActiveUniformBlockName = func(program: GLuint, uniformBlockIndex: GLuint, bufSize: GLsizei, length: maybe *GLsizei, uniformBlockName: maybe *GLchar)
internal var ext_glGetActiveUniformBlockName: maybe extType_glGetActiveUniformBlockName
public func glGetActiveUniformBlockName(program: GLuint, uniformBlockIndex: GLuint, bufSize: GLsizei, length: maybe *GLsizei, uniformBlockName: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetActiveUniformBlockName
    exfn_(program, uniformBlockIndex, bufSize, length, uniformBlockName)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetActiveUniformBlockiv = func(program: GLuint, uniformBlockIndex: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetActiveUniformBlockiv: maybe extType_glGetActiveUniformBlockiv
public func glGetActiveUniformBlockiv(program: GLuint, uniformBlockIndex: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetActiveUniformBlockiv
    exfn_(program, uniformBlockIndex, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetActiveUniformName = func(program: GLuint, uniformIndex: GLuint, bufSize: GLsizei, length: maybe *GLsizei, uniformName: maybe *GLchar)
internal var ext_glGetActiveUniformName: maybe extType_glGetActiveUniformName
public func glGetActiveUniformName(program: GLuint, uniformIndex: GLuint, bufSize: GLsizei, length: maybe *GLsizei, uniformName: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetActiveUniformName
    exfn_(program, uniformIndex, bufSize, length, uniformName)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetActiveUniformsiv = func(program: GLuint, uniformCount: GLsizei, uniformIndices: maybe *const GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetActiveUniformsiv: maybe extType_glGetActiveUniformsiv
public func glGetActiveUniformsiv(program: GLuint, uniformCount: GLsizei, uniformIndices: maybe *const GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetActiveUniformsiv
    exfn_(program, uniformCount, uniformIndices, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUniformBlockIndex = func(program: GLuint, uniformBlockName: maybe *const GLchar)->GLuint
internal var ext_glGetUniformBlockIndex: maybe extType_glGetUniformBlockIndex
public func glGetUniformBlockIndex(program: GLuint, uniformBlockName: maybe *const GLchar)->GLuint
{
    let exfn_ = unwrap ext_glGetUniformBlockIndex
    return exfn_(program, uniformBlockName)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetUniformIndices = func(program: GLuint, uniformCount: GLsizei, uniformNames: maybe *const maybe *const GLchar, uniformIndices: maybe *GLuint)
internal var ext_glGetUniformIndices: maybe extType_glGetUniformIndices
public func glGetUniformIndices(program: GLuint, uniformCount: GLsizei, uniformNames: maybe *const maybe *const GLchar, uniformIndices: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetUniformIndices
    exfn_(program, uniformCount, uniformNames, uniformIndices)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glPrimitiveRestartIndex = func(buffer: GLuint)
internal var ext_glPrimitiveRestartIndex: maybe extType_glPrimitiveRestartIndex
public func glPrimitiveRestartIndex(buffer: GLuint)
{
    let exfn_ = unwrap ext_glPrimitiveRestartIndex
    exfn_(buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexBuffer = func(target: GLenum, internalFormat: GLenum, buffer: GLuint)
internal var ext_glTexBuffer: maybe extType_glTexBuffer
public func glTexBuffer(target: GLenum, internalFormat: GLenum, buffer: GLuint)
{
    let exfn_ = unwrap ext_glTexBuffer
    exfn_(target, internalFormat, buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUniformBlockBinding = func(program: GLuint, uniformBlockIndex: GLuint, uniformBlockBinding: GLuint)
internal var ext_glUniformBlockBinding: maybe extType_glUniformBlockBinding
public func glUniformBlockBinding(program: GLuint, uniformBlockIndex: GLuint, uniformBlockBinding: GLuint)
{
    let exfn_ = unwrap ext_glUniformBlockBinding
    exfn_(program, uniformBlockIndex, uniformBlockBinding)
}
// swc-format on
// END GENERATED

const GL_TEXTURE_RECTANGLE                           = 0x84F5
const GL_TEXTURE_BINDING_RECTANGLE                   = 0x84F6
const GL_PROXY_TEXTURE_RECTANGLE                     = 0x84F7
const GL_MAX_RECTANGLE_TEXTURE_SIZE                  = 0x84F8
const GL_SAMPLER_2D_RECT                             = 0x8B63
const GL_SAMPLER_2D_RECT_SHADOW                      = 0x8B64
const GL_TEXTURE_BUFFER                              = 0x8C2A
const GL_MAX_TEXTURE_BUFFER_SIZE                     = 0x8C2B
const GL_TEXTURE_BINDING_BUFFER                      = 0x8C2C
const GL_TEXTURE_BUFFER_DATA_STORE_BINDING           = 0x8C2D
const GL_TEXTURE_BUFFER_FORMAT                       = 0x8C2E
const GL_SAMPLER_BUFFER                              = 0x8DC2
const GL_INT_SAMPLER_2D_RECT                         = 0x8DCD
const GL_INT_SAMPLER_BUFFER                          = 0x8DD0
const GL_UNSIGNED_INT_SAMPLER_2D_RECT                = 0x8DD5
const GL_UNSIGNED_INT_SAMPLER_BUFFER                 = 0x8DD8
const GL_RED_SNORM                                   = 0x8F90
const GL_RG_SNORM                                    = 0x8F91
const GL_RGB_SNORM                                   = 0x8F92
const GL_RGBA_SNORM                                  = 0x8F93
const GL_R8_SNORM                                    = 0x8F94
const GL_RG8_SNORM                                   = 0x8F95
const GL_RGB8_SNORM                                  = 0x8F96
const GL_RGBA8_SNORM                                 = 0x8F97
const GL_R16_SNORM                                   = 0x8F98
const GL_RG16_SNORM                                  = 0x8F99
const GL_RGB16_SNORM                                 = 0x8F9A
const GL_RGBA16_SNORM                                = 0x8F9B
const GL_SIGNED_NORMALIZED                           = 0x8F9C
const GL_PRIMITIVE_RESTART                           = 0x8F9D
const GL_PRIMITIVE_RESTART_INDEX                     = 0x8F9E
const GL_BUFFER_ACCESS_FLAGS                         = 0x911F
const GL_BUFFER_MAP_LENGTH                           = 0x9120
const GL_BUFFER_MAP_OFFSET                           = 0x9121
const GL_COPY_READ_BUFFER                            = 0x8F36
const GL_COPY_WRITE_BUFFER                           = 0x8F37
const GL_UNIFORM_BUFFER                              = 0x8A11
const GL_UNIFORM_BUFFER_BINDING                      = 0x8A28
const GL_UNIFORM_BUFFER_START                        = 0x8A29
const GL_UNIFORM_BUFFER_SIZE                         = 0x8A2A
const GL_MAX_VERTEX_UNIFORM_BLOCKS                   = 0x8A2B
const GL_MAX_GEOMETRY_UNIFORM_BLOCKS                 = 0x8A2C
const GL_MAX_FRAGMENT_UNIFORM_BLOCKS                 = 0x8A2D
const GL_MAX_COMBINED_UNIFORM_BLOCKS                 = 0x8A2E
const GL_MAX_UNIFORM_BUFFER_BINDINGS                 = 0x8A2F
const GL_MAX_UNIFORM_BLOCK_SIZE                      = 0x8A30
const GL_MAX_COMBINED_VERTEX_UNIFORM_COMPONENTS      = 0x8A31
const GL_MAX_COMBINED_GEOMETRY_UNIFORM_COMPONENTS    = 0x8A32
const GL_MAX_COMBINED_FRAGMENT_UNIFORM_COMPONENTS    = 0x8A33
const GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT             = 0x8A34
const GL_ACTIVE_UNIFORM_BLOCK_MAX_NAME_LENGTH        = 0x8A35
const GL_ACTIVE_UNIFORM_BLOCKS                       = 0x8A36
const GL_UNIFORM_TYPE                                = 0x8A37
const GL_UNIFORM_SIZE                                = 0x8A38
const GL_UNIFORM_NAME_LENGTH                         = 0x8A39
const GL_UNIFORM_BLOCK_INDEX                         = 0x8A3A
const GL_UNIFORM_OFFSET                              = 0x8A3B
const GL_UNIFORM_ARRAY_STRIDE                        = 0x8A3C
const GL_UNIFORM_MATRIX_STRIDE                       = 0x8A3D
const GL_UNIFORM_IS_ROW_MAJOR                        = 0x8A3E
const GL_UNIFORM_BLOCK_BINDING                       = 0x8A3F
const GL_UNIFORM_BLOCK_DATA_SIZE                     = 0x8A40
const GL_UNIFORM_BLOCK_NAME_LENGTH                   = 0x8A41
const GL_UNIFORM_BLOCK_ACTIVE_UNIFORMS               = 0x8A42
const GL_UNIFORM_BLOCK_ACTIVE_UNIFORM_INDICES        = 0x8A43
const GL_UNIFORM_BLOCK_REFERENCED_BY_VERTEX_SHADER   = 0x8A44
const GL_UNIFORM_BLOCK_REFERENCED_BY_GEOMETRY_SHADER = 0x8A45
const GL_UNIFORM_BLOCK_REFERENCED_BY_FRAGMENT_SHADER = 0x8A46
const GL_INVALID_INDEX                               = 0xFFFFFFFF
