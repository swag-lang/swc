#global public
#global namespace Ogl

using Swag

// BEGIN GENERATED ogl.4.3.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBindVertexBuffer = func(bindingindex: GLuint, buffer: GLuint, offset: GLintptr, stride: GLsizei)
internal var ext_glBindVertexBuffer: maybe extType_glBindVertexBuffer
public func glBindVertexBuffer(bindingindex: GLuint, buffer: GLuint, offset: GLintptr, stride: GLsizei)
{
    let exfn_ = unwrap ext_glBindVertexBuffer
    exfn_(bindingindex, buffer, offset, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearBufferData = func(target: GLenum, internalformat: GLenum, format: GLenum, type: GLenum, data: maybe *const void)
internal var ext_glClearBufferData: maybe extType_glClearBufferData
public func glClearBufferData(target: GLenum, internalformat: GLenum, format: GLenum, type: GLenum, data: maybe *const void)
{
    let exfn_ = unwrap ext_glClearBufferData
    exfn_(target, internalformat, format, type, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glClearBufferSubData = func(target: GLenum, internalformat: GLenum, offset: GLintptr, size: GLsizeiptr, format: GLenum, type: GLenum, data: maybe *const void)
internal var ext_glClearBufferSubData: maybe extType_glClearBufferSubData
public func glClearBufferSubData(target: GLenum, internalformat: GLenum, offset: GLintptr, size: GLsizeiptr, format: GLenum, type: GLenum, data: maybe *const void)
{
    let exfn_ = unwrap ext_glClearBufferSubData
    exfn_(target, internalformat, offset, size, format, type, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glCopyImageSubData = func(srcName: GLuint, srcTarget: GLenum, srcLevel: GLint, srcX: GLint, srcY: GLint, srcZ: GLint, dstName: GLuint, dstTarget: GLenum, dstLevel: GLint, dstX: GLint, dstY: GLint, dstZ: GLint, srcWidth: GLsizei, srcHeight: GLsizei, srcDepth: GLsizei)
internal var ext_glCopyImageSubData: maybe extType_glCopyImageSubData
public func glCopyImageSubData(srcName: GLuint, srcTarget: GLenum, srcLevel: GLint, srcX: GLint, srcY: GLint, srcZ: GLint, dstName: GLuint, dstTarget: GLenum, dstLevel: GLint, dstX: GLint, dstY: GLint, dstZ: GLint, srcWidth: GLsizei, srcHeight: GLsizei, srcDepth: GLsizei)
{
    let exfn_ = unwrap ext_glCopyImageSubData
    exfn_(srcName, srcTarget, srcLevel, srcX, srcY, srcZ, dstName, dstTarget, dstLevel, dstX, dstY, dstZ, srcWidth, srcHeight, srcDepth)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDispatchCompute = func(num_groups_x: GLuint, num_groups_y: GLuint, num_groups_z: GLuint)
internal var ext_glDispatchCompute: maybe extType_glDispatchCompute
public func glDispatchCompute(num_groups_x: GLuint, num_groups_y: GLuint, num_groups_z: GLuint)
{
    let exfn_ = unwrap ext_glDispatchCompute
    exfn_(num_groups_x, num_groups_y, num_groups_z)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDispatchComputeIndirect = func(indirect: GLintptr)
internal var ext_glDispatchComputeIndirect: maybe extType_glDispatchComputeIndirect
public func glDispatchComputeIndirect(indirect: GLintptr)
{
    let exfn_ = unwrap ext_glDispatchComputeIndirect
    exfn_(indirect)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetInternalformati64v = func(target: GLenum, internalformat: GLenum, pname: GLenum, count: GLsizei, params: maybe *GLint64)
internal var ext_glGetInternalformati64v: maybe extType_glGetInternalformati64v
public func glGetInternalformati64v(target: GLenum, internalformat: GLenum, pname: GLenum, count: GLsizei, params: maybe *GLint64)
{
    let exfn_ = unwrap ext_glGetInternalformati64v
    exfn_(target, internalformat, pname, count, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramInterfaceiv = func(program: GLuint, programInterface: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetProgramInterfaceiv: maybe extType_glGetProgramInterfaceiv
public func glGetProgramInterfaceiv(program: GLuint, programInterface: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetProgramInterfaceiv
    exfn_(program, programInterface, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramResourceIndex = func(program: GLuint, programInterface: GLenum, name: maybe *const GLchar)->GLuint
internal var ext_glGetProgramResourceIndex: maybe extType_glGetProgramResourceIndex
public func glGetProgramResourceIndex(program: GLuint, programInterface: GLenum, name: maybe *const GLchar)->GLuint
{
    let exfn_ = unwrap ext_glGetProgramResourceIndex
    return exfn_(program, programInterface, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramResourceLocation = func(program: GLuint, programInterface: GLenum, name: maybe *const GLchar)->GLint
internal var ext_glGetProgramResourceLocation: maybe extType_glGetProgramResourceLocation
public func glGetProgramResourceLocation(program: GLuint, programInterface: GLenum, name: maybe *const GLchar)->GLint
{
    let exfn_ = unwrap ext_glGetProgramResourceLocation
    return exfn_(program, programInterface, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramResourceLocationIndex = func(program: GLuint, programInterface: GLenum, name: maybe *const GLchar)->GLint
internal var ext_glGetProgramResourceLocationIndex: maybe extType_glGetProgramResourceLocationIndex
public func glGetProgramResourceLocationIndex(program: GLuint, programInterface: GLenum, name: maybe *const GLchar)->GLint
{
    let exfn_ = unwrap ext_glGetProgramResourceLocationIndex
    return exfn_(program, programInterface, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramResourceName = func(program: GLuint, programInterface: GLenum, index: GLuint, bufSize: GLsizei, length: maybe *GLsizei, name: maybe *GLchar)
internal var ext_glGetProgramResourceName: maybe extType_glGetProgramResourceName
public func glGetProgramResourceName(program: GLuint, programInterface: GLenum, index: GLuint, bufSize: GLsizei, length: maybe *GLsizei, name: maybe *GLchar)
{
    let exfn_ = unwrap ext_glGetProgramResourceName
    exfn_(program, programInterface, index, bufSize, length, name)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetProgramResourceiv = func(program: GLuint, programInterface: GLenum, index: GLuint, propCount: GLsizei, props: maybe *const GLenum, count: GLsizei, length: maybe *GLsizei, params: maybe *GLint)
internal var ext_glGetProgramResourceiv: maybe extType_glGetProgramResourceiv
public func glGetProgramResourceiv(program: GLuint, programInterface: GLenum, index: GLuint, propCount: GLsizei, props: maybe *const GLenum, count: GLsizei, length: maybe *GLsizei, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetProgramResourceiv
    exfn_(program, programInterface, index, propCount, props, count, length, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glInvalidateBufferData = func(buffer: GLuint)
internal var ext_glInvalidateBufferData: maybe extType_glInvalidateBufferData
public func glInvalidateBufferData(buffer: GLuint)
{
    let exfn_ = unwrap ext_glInvalidateBufferData
    exfn_(buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glInvalidateBufferSubData = func(buffer: GLuint, offset: GLintptr, length: GLsizeiptr)
internal var ext_glInvalidateBufferSubData: maybe extType_glInvalidateBufferSubData
public func glInvalidateBufferSubData(buffer: GLuint, offset: GLintptr, length: GLsizeiptr)
{
    let exfn_ = unwrap ext_glInvalidateBufferSubData
    exfn_(buffer, offset, length)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glInvalidateFramebuffer = func(target: GLenum, numAttachments: GLsizei, attachments: maybe *const GLenum)
internal var ext_glInvalidateFramebuffer: maybe extType_glInvalidateFramebuffer
public func glInvalidateFramebuffer(target: GLenum, numAttachments: GLsizei, attachments: maybe *const GLenum)
{
    let exfn_ = unwrap ext_glInvalidateFramebuffer
    exfn_(target, numAttachments, attachments)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glInvalidateSubFramebuffer = func(target: GLenum, numAttachments: GLsizei, attachments: maybe *const GLenum, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
internal var ext_glInvalidateSubFramebuffer: maybe extType_glInvalidateSubFramebuffer
public func glInvalidateSubFramebuffer(target: GLenum, numAttachments: GLsizei, attachments: maybe *const GLenum, x: GLint, y: GLint, width: GLsizei, height: GLsizei)
{
    let exfn_ = unwrap ext_glInvalidateSubFramebuffer
    exfn_(target, numAttachments, attachments, x, y, width, height)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glInvalidateTexImage = func(texture: GLuint, level: GLint)
internal var ext_glInvalidateTexImage: maybe extType_glInvalidateTexImage
public func glInvalidateTexImage(texture: GLuint, level: GLint)
{
    let exfn_ = unwrap ext_glInvalidateTexImage
    exfn_(texture, level)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glInvalidateTexSubImage = func(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei)
internal var ext_glInvalidateTexSubImage: maybe extType_glInvalidateTexSubImage
public func glInvalidateTexSubImage(texture: GLuint, level: GLint, xoffset: GLint, yoffset: GLint, zoffset: GLint, width: GLsizei, height: GLsizei, depth: GLsizei)
{
    let exfn_ = unwrap ext_glInvalidateTexSubImage
    exfn_(texture, level, xoffset, yoffset, zoffset, width, height, depth)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawArraysIndirect = func(mode: GLenum, indirect: maybe *const void, drawcount: GLsizei, stride: GLsizei)
internal var ext_glMultiDrawArraysIndirect: maybe extType_glMultiDrawArraysIndirect
public func glMultiDrawArraysIndirect(mode: GLenum, indirect: maybe *const void, drawcount: GLsizei, stride: GLsizei)
{
    let exfn_ = unwrap ext_glMultiDrawArraysIndirect
    exfn_(mode, indirect, drawcount, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMultiDrawElementsIndirect = func(mode: GLenum, type: GLenum, indirect: maybe *const void, drawcount: GLsizei, stride: GLsizei)
internal var ext_glMultiDrawElementsIndirect: maybe extType_glMultiDrawElementsIndirect
public func glMultiDrawElementsIndirect(mode: GLenum, type: GLenum, indirect: maybe *const void, drawcount: GLsizei, stride: GLsizei)
{
    let exfn_ = unwrap ext_glMultiDrawElementsIndirect
    exfn_(mode, type, indirect, drawcount, stride)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glShaderStorageBlockBinding = func(program: GLuint, storageBlockIndex: GLuint, storageBlockBinding: GLuint)
internal var ext_glShaderStorageBlockBinding: maybe extType_glShaderStorageBlockBinding
public func glShaderStorageBlockBinding(program: GLuint, storageBlockIndex: GLuint, storageBlockBinding: GLuint)
{
    let exfn_ = unwrap ext_glShaderStorageBlockBinding
    exfn_(program, storageBlockIndex, storageBlockBinding)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexBufferRange = func(target: GLenum, internalformat: GLenum, buffer: GLuint, offset: GLintptr, size: GLsizeiptr)
internal var ext_glTexBufferRange: maybe extType_glTexBufferRange
public func glTexBufferRange(target: GLenum, internalformat: GLenum, buffer: GLuint, offset: GLintptr, size: GLsizeiptr)
{
    let exfn_ = unwrap ext_glTexBufferRange
    exfn_(target, internalformat, buffer, offset, size)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexStorage2DMultisample = func(target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, fixedsamplelocations: GLboolean)
internal var ext_glTexStorage2DMultisample: maybe extType_glTexStorage2DMultisample
public func glTexStorage2DMultisample(target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, fixedsamplelocations: GLboolean)
{
    let exfn_ = unwrap ext_glTexStorage2DMultisample
    exfn_(target, samples, internalformat, width, height, fixedsamplelocations)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTexStorage3DMultisample = func(target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, fixedsamplelocations: GLboolean)
internal var ext_glTexStorage3DMultisample: maybe extType_glTexStorage3DMultisample
public func glTexStorage3DMultisample(target: GLenum, samples: GLsizei, internalformat: GLenum, width: GLsizei, height: GLsizei, depth: GLsizei, fixedsamplelocations: GLboolean)
{
    let exfn_ = unwrap ext_glTexStorage3DMultisample
    exfn_(target, samples, internalformat, width, height, depth, fixedsamplelocations)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glTextureView = func(texture: GLuint, target: GLenum, origtexture: GLuint, internalformat: GLenum, minlevel: GLuint, numlevels: GLuint, minlayer: GLuint, numlayers: GLuint)
internal var ext_glTextureView: maybe extType_glTextureView
public func glTextureView(texture: GLuint, target: GLenum, origtexture: GLuint, internalformat: GLenum, minlevel: GLuint, numlevels: GLuint, minlayer: GLuint, numlayers: GLuint)
{
    let exfn_ = unwrap ext_glTextureView
    exfn_(texture, target, origtexture, internalformat, minlevel, numlevels, minlayer, numlayers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribBinding = func(attribindex: GLuint, bindingindex: GLuint)
internal var ext_glVertexAttribBinding: maybe extType_glVertexAttribBinding
public func glVertexAttribBinding(attribindex: GLuint, bindingindex: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribBinding
    exfn_(attribindex, bindingindex)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribFormat = func(attribindex: GLuint, size: GLint, type: GLenum, normalized: GLboolean, relativeoffset: GLuint)
internal var ext_glVertexAttribFormat: maybe extType_glVertexAttribFormat
public func glVertexAttribFormat(attribindex: GLuint, size: GLint, type: GLenum, normalized: GLboolean, relativeoffset: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribFormat
    exfn_(attribindex, size, type, normalized, relativeoffset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribIFormat = func(attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
internal var ext_glVertexAttribIFormat: maybe extType_glVertexAttribIFormat
public func glVertexAttribIFormat(attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribIFormat
    exfn_(attribindex, size, type, relativeoffset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexAttribLFormat = func(attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
internal var ext_glVertexAttribLFormat: maybe extType_glVertexAttribLFormat
public func glVertexAttribLFormat(attribindex: GLuint, size: GLint, type: GLenum, relativeoffset: GLuint)
{
    let exfn_ = unwrap ext_glVertexAttribLFormat
    exfn_(attribindex, size, type, relativeoffset)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glVertexBindingDivisor = func(bindingindex: GLuint, divisor: GLuint)
internal var ext_glVertexBindingDivisor: maybe extType_glVertexBindingDivisor
public func glVertexBindingDivisor(bindingindex: GLuint, divisor: GLuint)
{
    let exfn_ = unwrap ext_glVertexBindingDivisor
    exfn_(bindingindex, divisor)
}
// swc-format on
// END GENERATED

const GL_NUM_SHADING_LANGUAGE_VERSIONS                      = 0x82E9
const GL_VERTEX_ATTRIB_ARRAY_LONG                           = 0x874E
const GL_COMPRESSED_RGB8_ETC2                               = 0x9274
const GL_COMPRESSED_SRGB8_ETC2                              = 0x9275
const GL_COMPRESSED_RGB8_PUNCHTHROUGH_ALPHA1_ETC2           = 0x9276
const GL_COMPRESSED_SRGB8_PUNCHTHROUGH_ALPHA1_ETC2          = 0x9277
const GL_COMPRESSED_RGBA8_ETC2_EAC                          = 0x9278
const GL_COMPRESSED_SRGB8_ALPHA8_ETC2_EAC                   = 0x9279
const GL_COMPRESSED_R11_EAC                                 = 0x9270
const GL_COMPRESSED_SIGNED_R11_EAC                          = 0x9271
const GL_COMPRESSED_RG11_EAC                                = 0x9272
const GL_COMPRESSED_SIGNED_RG11_EAC                         = 0x9273
const GL_PRIMITIVE_RESTART_FIXED_INDEX                      = 0x8D69
const GL_ANY_SAMPLES_PASSED_CONSERVATIVE                    = 0x8D6A
const GL_MAX_ELEMENT_INDEX                                  = 0x8D6B
const GL_COMPUTE_SHADER                                     = 0x91B9
const GL_MAX_COMPUTE_UNIFORM_BLOCKS                         = 0x91BB
const GL_MAX_COMPUTE_TEXTURE_IMAGE_UNITS                    = 0x91BC
const GL_MAX_COMPUTE_IMAGE_UNIFORMS                         = 0x91BD
const GL_MAX_COMPUTE_SHARED_MEMORY_SIZE                     = 0x8262
const GL_MAX_COMPUTE_UNIFORM_COMPONENTS                     = 0x8263
const GL_MAX_COMPUTE_ATOMIC_COUNTER_BUFFERS                 = 0x8264
const GL_MAX_COMPUTE_ATOMIC_COUNTERS                        = 0x8265
const GL_MAX_COMBINED_COMPUTE_UNIFORM_COMPONENTS            = 0x8266
const GL_MAX_COMPUTE_WORK_GROUP_INVOCATIONS                 = 0x90EB
const GL_MAX_COMPUTE_WORK_GROUP_COUNT                       = 0x91BE
const GL_MAX_COMPUTE_WORK_GROUP_SIZE                        = 0x91BF
const GL_COMPUTE_WORK_GROUP_SIZE                            = 0x8267
const GL_UNIFORM_BLOCK_REFERENCED_BY_COMPUTE_SHADER         = 0x90EC
const GL_ATOMIC_COUNTER_BUFFER_REFERENCED_BY_COMPUTE_SHADER = 0x90ED
const GL_DISPATCH_INDIRECT_BUFFER                           = 0x90EE
const GL_DISPATCH_INDIRECT_BUFFER_BINDING                   = 0x90EF
const GL_COMPUTE_SHADER_BIT                                 = 0x00000020
const GL_MAX_UNIFORM_LOCATIONS                              = 0x826E
const GL_INTERNALFORMAT_SUPPORTED                           = 0x826F
const GL_INTERNALFORMAT_PREFERRED                           = 0x8270
const GL_INTERNALFORMAT_RED_SIZE                            = 0x8271
const GL_INTERNALFORMAT_GREEN_SIZE                          = 0x8272
const GL_INTERNALFORMAT_BLUE_SIZE                           = 0x8273
const GL_INTERNALFORMAT_ALPHA_SIZE                          = 0x8274
const GL_INTERNALFORMAT_DEPTH_SIZE                          = 0x8275
const GL_INTERNALFORMAT_STENCIL_SIZE                        = 0x8276
const GL_INTERNALFORMAT_SHARED_SIZE                         = 0x8277
const GL_INTERNALFORMAT_RED_TYPE                            = 0x8278
const GL_INTERNALFORMAT_GREEN_TYPE                          = 0x8279
const GL_INTERNALFORMAT_BLUE_TYPE                           = 0x827A
const GL_INTERNALFORMAT_ALPHA_TYPE                          = 0x827B
const GL_INTERNALFORMAT_DEPTH_TYPE                          = 0x827C
const GL_INTERNALFORMAT_STENCIL_TYPE                        = 0x827D
const GL_MAX_WIDTH                                          = 0x827E
const GL_MAX_HEIGHT                                         = 0x827F
const GL_MAX_DEPTH                                          = 0x8280
const GL_MAX_LAYERS                                         = 0x8281
const GL_MAX_COMBINED_DIMENSIONS                            = 0x8282
const GL_COLOR_COMPONENTS                                   = 0x8283
const GL_DEPTH_COMPONENTS                                   = 0x8284
const GL_STENCIL_COMPONENTS                                 = 0x8285
const GL_COLOR_RENDERABLE                                   = 0x8286
const GL_DEPTH_RENDERABLE                                   = 0x8287
const GL_STENCIL_RENDERABLE                                 = 0x8288
const GL_FRAMEBUFFER_RENDERABLE                             = 0x8289
const GL_FRAMEBUFFER_RENDERABLE_LAYERED                     = 0x828A
const GL_FRAMEBUFFER_BLEND                                  = 0x828B
const GL_READ_PIXELS                                        = 0x828C
const GL_READ_PIXELS_FORMAT                                 = 0x828D
const GL_READ_PIXELS_TYPE                                   = 0x828E
const GL_TEXTURE_IMAGE_FORMAT                               = 0x828F
const GL_TEXTURE_IMAGE_TYPE                                 = 0x8290
const GL_GET_TEXTURE_IMAGE_FORMAT                           = 0x8291
const GL_GET_TEXTURE_IMAGE_TYPE                             = 0x8292
const GL_MIPMAP                                             = 0x8293
const GL_MANUAL_GENERATE_MIPMAP                             = 0x8294
const GL_AUTO_GENERATE_MIPMAP                               = 0x8295
const GL_COLOR_ENCODING                                     = 0x8296
const GL_SRGB_READ                                          = 0x8297
const GL_SRGB_WRITE                                         = 0x8298
const GL_FILTER                                             = 0x829A
const GL_VERTEX_TEXTURE                                     = 0x829B
const GL_TESS_CONTROL_TEXTURE                               = 0x829C
const GL_TESS_EVALUATION_TEXTURE                            = 0x829D
const GL_GEOMETRY_TEXTURE                                   = 0x829E
const GL_FRAGMENT_TEXTURE                                   = 0x829F
const GL_COMPUTE_TEXTURE                                    = 0x82A0
const GL_TEXTURE_SHADOW                                     = 0x82A1
const GL_TEXTURE_GATHER                                     = 0x82A2
const GL_TEXTURE_GATHER_SHADOW                              = 0x82A3
const GL_SHADER_IMAGE_LOAD                                  = 0x82A4
const GL_SHADER_IMAGE_STORE                                 = 0x82A5
const GL_SHADER_IMAGE_ATOMIC                                = 0x82A6
const GL_IMAGE_TEXEL_SIZE                                   = 0x82A7
const GL_IMAGE_COMPATIBILITY_CLASS                          = 0x82A8
const GL_IMAGE_PIXEL_FORMAT                                 = 0x82A9
const GL_IMAGE_PIXEL_TYPE                                   = 0x82AA
const GL_SIMULTANEOUS_TEXTURE_AND_DEPTH_TEST                = 0x82AC
const GL_SIMULTANEOUS_TEXTURE_AND_STENCIL_TEST              = 0x82AD
const GL_SIMULTANEOUS_TEXTURE_AND_DEPTH_WRITE               = 0x82AE
const GL_SIMULTANEOUS_TEXTURE_AND_STENCIL_WRITE             = 0x82AF
const GL_TEXTURE_COMPRESSED_BLOCK_WIDTH                     = 0x82B1
const GL_TEXTURE_COMPRESSED_BLOCK_HEIGHT                    = 0x82B2
const GL_TEXTURE_COMPRESSED_BLOCK_SIZE                      = 0x82B3
const GL_CLEAR_BUFFER                                       = 0x82B4
const GL_TEXTURE_VIEW                                       = 0x82B5
const GL_VIEW_COMPATIBILITY_CLASS                           = 0x82B6
const GL_FULL_SUPPORT                                       = 0x82B7
const GL_CAVEAT_SUPPORT                                     = 0x82B8
const GL_IMAGE_CLASS_4_X_32                                 = 0x82B9
const GL_IMAGE_CLASS_2_X_32                                 = 0x82BA
const GL_IMAGE_CLASS_1_X_32                                 = 0x82BB
const GL_IMAGE_CLASS_4_X_16                                 = 0x82BC
const GL_IMAGE_CLASS_2_X_16                                 = 0x82BD
const GL_IMAGE_CLASS_1_X_16                                 = 0x82BE
const GL_IMAGE_CLASS_4_X_8                                  = 0x82BF
const GL_IMAGE_CLASS_2_X_8                                  = 0x82C0
const GL_IMAGE_CLASS_1_X_8                                  = 0x82C1
const GL_IMAGE_CLASS_11_11_10                               = 0x82C2
const GL_IMAGE_CLASS_10_10_10_2                             = 0x82C3
const GL_VIEW_CLASS_128_BITS                                = 0x82C4
const GL_VIEW_CLASS_96_BITS                                 = 0x82C5
const GL_VIEW_CLASS_64_BITS                                 = 0x82C6
const GL_VIEW_CLASS_48_BITS                                 = 0x82C7
const GL_VIEW_CLASS_32_BITS                                 = 0x82C8
const GL_VIEW_CLASS_24_BITS                                 = 0x82C9
const GL_VIEW_CLASS_16_BITS                                 = 0x82CA
const GL_VIEW_CLASS_8_BITS                                  = 0x82CB
const GL_VIEW_CLASS_S3TC_DXT1_RGB                           = 0x82CC
const GL_VIEW_CLASS_S3TC_DXT1_RGBA                          = 0x82CD
const GL_VIEW_CLASS_S3TC_DXT3_RGBA                          = 0x82CE
const GL_VIEW_CLASS_S3TC_DXT5_RGBA                          = 0x82CF
const GL_VIEW_CLASS_RGTC1_RED                               = 0x82D0
const GL_VIEW_CLASS_RGTC2_RG                                = 0x82D1
const GL_VIEW_CLASS_BPTC_UNORM                              = 0x82D2
const GL_VIEW_CLASS_BPTC_FLOAT                              = 0x82D3
const GL_UNIFORM                                            = 0x92E1
const GL_UNIFORM_BLOCK                                      = 0x92E2
const GL_PROGRAM_INPUT                                      = 0x92E3
const GL_PROGRAM_OUTPUT                                     = 0x92E4
const GL_BUFFER_VARIABLE                                    = 0x92E5
const GL_SHADER_STORAGE_BLOCK                               = 0x92E6
const GL_VERTEX_SUBROUTINE                                  = 0x92E8
const GL_TESS_CONTROL_SUBROUTINE                            = 0x92E9
const GL_TESS_EVALUATION_SUBROUTINE                         = 0x92EA
const GL_GEOMETRY_SUBROUTINE                                = 0x92EB
const GL_FRAGMENT_SUBROUTINE                                = 0x92EC
const GL_COMPUTE_SUBROUTINE                                 = 0x92ED
const GL_VERTEX_SUBROUTINE_UNIFORM                          = 0x92EE
const GL_TESS_CONTROL_SUBROUTINE_UNIFORM                    = 0x92EF
const GL_TESS_EVALUATION_SUBROUTINE_UNIFORM                 = 0x92F0
const GL_GEOMETRY_SUBROUTINE_UNIFORM                        = 0x92F1
const GL_FRAGMENT_SUBROUTINE_UNIFORM                        = 0x92F2
const GL_COMPUTE_SUBROUTINE_UNIFORM                         = 0x92F3
const GL_TRANSFORM_FEEDBACK_VARYING                         = 0x92F4
const GL_ACTIVE_RESOURCES                                   = 0x92F5
const GL_MAX_NAME_LENGTH                                    = 0x92F6
const GL_MAX_NUM_ACTIVE_VARIABLES                           = 0x92F7
const GL_MAX_NUM_COMPATIBLE_SUBROUTINES                     = 0x92F8
const GL_NAME_LENGTH                                        = 0x92F9
const GL_TYPE                                               = 0x92FA
const GL_ARRAY_SIZE                                         = 0x92FB
const GL_OFFSET                                             = 0x92FC
const GL_BLOCK_INDEX                                        = 0x92FD
const GL_ARRAY_STRIDE                                       = 0x92FE
const GL_MATRIX_STRIDE                                      = 0x92FF
const GL_IS_ROW_MAJOR                                       = 0x9300
const GL_ATOMIC_COUNTER_BUFFER_INDEX                        = 0x9301
const GL_BUFFER_BINDING                                     = 0x9302
const GL_BUFFER_DATA_SIZE                                   = 0x9303
const GL_NUM_ACTIVE_VARIABLES                               = 0x9304
const GL_ACTIVE_VARIABLES                                   = 0x9305
const GL_REFERENCED_BY_VERTEX_SHADER                        = 0x9306
const GL_REFERENCED_BY_TESS_CONTROL_SHADER                  = 0x9307
const GL_REFERENCED_BY_TESS_EVALUATION_SHADER               = 0x9308
const GL_REFERENCED_BY_GEOMETRY_SHADER                      = 0x9309
const GL_REFERENCED_BY_FRAGMENT_SHADER                      = 0x930A
const GL_REFERENCED_BY_COMPUTE_SHADER                       = 0x930B
const GL_TOP_LEVEL_ARRAY_SIZE                               = 0x930C
const GL_TOP_LEVEL_ARRAY_STRIDE                             = 0x930D
const GL_LOCATION                                           = 0x930E
const GL_LOCATION_INDEX                                     = 0x930F
const GL_IS_PER_PATCH                                       = 0x92E7
const GL_SHADER_STORAGE_BUFFER                              = 0x90D2
const GL_SHADER_STORAGE_BUFFER_BINDING                      = 0x90D3
const GL_SHADER_STORAGE_BUFFER_START                        = 0x90D4
const GL_SHADER_STORAGE_BUFFER_SIZE                         = 0x90D5
const GL_MAX_VERTEX_SHADER_STORAGE_BLOCKS                   = 0x90D6
const GL_MAX_GEOMETRY_SHADER_STORAGE_BLOCKS                 = 0x90D7
const GL_MAX_TESS_CONTROL_SHADER_STORAGE_BLOCKS             = 0x90D8
const GL_MAX_TESS_EVALUATION_SHADER_STORAGE_BLOCKS          = 0x90D9
const GL_MAX_FRAGMENT_SHADER_STORAGE_BLOCKS                 = 0x90DA
const GL_MAX_COMPUTE_SHADER_STORAGE_BLOCKS                  = 0x90DB
const GL_MAX_COMBINED_SHADER_STORAGE_BLOCKS                 = 0x90DC
const GL_MAX_SHADER_STORAGE_BUFFER_BINDINGS                 = 0x90DD
const GL_MAX_SHADER_STORAGE_BLOCK_SIZE                      = 0x90DE
const GL_SHADER_STORAGE_BUFFER_OFFSET_ALIGNMENT             = 0x90DF
const GL_SHADER_STORAGE_BARRIER_BIT                         = 0x00002000
const GL_MAX_COMBINED_SHADER_OUTPUT_RESOURCES               = 0x8F39
const GL_DEPTH_STENCIL_TEXTURE_MODE                         = 0x90EA
const GL_TEXTURE_BUFFER_OFFSET                              = 0x919D
const GL_TEXTURE_BUFFER_SIZE                                = 0x919E
const GL_TEXTURE_BUFFER_OFFSET_ALIGNMENT                    = 0x919F
const GL_TEXTURE_VIEW_MIN_LEVEL                             = 0x82DB
const GL_TEXTURE_VIEW_NUM_LEVELS                            = 0x82DC
const GL_TEXTURE_VIEW_MIN_LAYER                             = 0x82DD
const GL_TEXTURE_VIEW_NUM_LAYERS                            = 0x82DE
const GL_TEXTURE_IMMUTABLE_LEVELS                           = 0x82DF
const GL_VERTEX_ATTRIB_BINDING                              = 0x82D4
const GL_VERTEX_ATTRIB_RELATIVE_OFFSET                      = 0x82D5
const GL_VERTEX_BINDING_DIVISOR                             = 0x82D6
const GL_VERTEX_BINDING_OFFSET                              = 0x82D7
const GL_VERTEX_BINDING_STRIDE                              = 0x82D8
const GL_MAX_VERTEX_ATTRIB_RELATIVE_OFFSET                  = 0x82D9
const GL_MAX_VERTEX_ATTRIB_BINDINGS                         = 0x82DA
const GL_VERTEX_BINDING_BUFFER                              = 0x8F4F
