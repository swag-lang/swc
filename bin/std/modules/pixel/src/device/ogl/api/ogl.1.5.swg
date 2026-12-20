#global public
#global namespace Ogl

using Swag

alias GLintptr   = s64
alias GLsizeiptr = s64

// BEGIN GENERATED ogl.1.5.swg 0
// swc-format off

#[Swag.CallingConvention(.C)]
internal alias extType_glBeginQuery = func(target: GLenum, id: GLuint)
internal var ext_glBeginQuery: maybe extType_glBeginQuery
public func glBeginQuery(target: GLenum, id: GLuint)
{
    let exfn_ = unwrap ext_glBeginQuery
    exfn_(target, id)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBindBuffer = func(target: GLenum, buffer: GLuint)
internal var ext_glBindBuffer: maybe extType_glBindBuffer
public func glBindBuffer(target: GLenum, buffer: GLuint)
{
    let exfn_ = unwrap ext_glBindBuffer
    exfn_(target, buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBufferData = func(target: GLenum, size: GLsizeiptr, data: maybe *const void, usage: GLenum)
internal var ext_glBufferData: maybe extType_glBufferData
public func glBufferData(target: GLenum, size: GLsizeiptr, data: maybe *const void, usage: GLenum)
{
    let exfn_ = unwrap ext_glBufferData
    exfn_(target, size, data, usage)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glBufferSubData = func(target: GLenum, offset: GLintptr, size: GLsizeiptr, data: maybe *const void)
internal var ext_glBufferSubData: maybe extType_glBufferSubData
public func glBufferSubData(target: GLenum, offset: GLintptr, size: GLsizeiptr, data: maybe *const void)
{
    let exfn_ = unwrap ext_glBufferSubData
    exfn_(target, offset, size, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteBuffers = func(n: GLsizei, buffers: maybe *const GLuint)
internal var ext_glDeleteBuffers: maybe extType_glDeleteBuffers
public func glDeleteBuffers(n: GLsizei, buffers: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glDeleteBuffers
    exfn_(n, buffers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glDeleteQueries = func(n: GLsizei, ids: maybe *const GLuint)
internal var ext_glDeleteQueries: maybe extType_glDeleteQueries
public func glDeleteQueries(n: GLsizei, ids: maybe *const GLuint)
{
    let exfn_ = unwrap ext_glDeleteQueries
    exfn_(n, ids)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glEndQuery = func(target: GLenum)
internal var ext_glEndQuery: maybe extType_glEndQuery
public func glEndQuery(target: GLenum)
{
    let exfn_ = unwrap ext_glEndQuery
    exfn_(target)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenBuffers = func(n: GLsizei, buffers: maybe *GLuint)
internal var ext_glGenBuffers: maybe extType_glGenBuffers
public func glGenBuffers(n: GLsizei, buffers: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGenBuffers
    exfn_(n, buffers)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGenQueries = func(n: GLsizei, ids: maybe *GLuint)
internal var ext_glGenQueries: maybe extType_glGenQueries
public func glGenQueries(n: GLsizei, ids: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGenQueries
    exfn_(n, ids)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetBufferParameteriv = func(target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetBufferParameteriv: maybe extType_glGetBufferParameteriv
public func glGetBufferParameteriv(target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetBufferParameteriv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetBufferPointerv = func(target: GLenum, pname: GLenum, params: maybe *maybe *void)
internal var ext_glGetBufferPointerv: maybe extType_glGetBufferPointerv
public func glGetBufferPointerv(target: GLenum, pname: GLenum, params: maybe *maybe *void)
{
    let exfn_ = unwrap ext_glGetBufferPointerv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetBufferSubData = func(target: GLenum, offset: GLintptr, size: GLsizeiptr, data: maybe *void)
internal var ext_glGetBufferSubData: maybe extType_glGetBufferSubData
public func glGetBufferSubData(target: GLenum, offset: GLintptr, size: GLsizeiptr, data: maybe *void)
{
    let exfn_ = unwrap ext_glGetBufferSubData
    exfn_(target, offset, size, data)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetQueryObjectiv = func(id: GLuint, pname: GLenum, params: maybe *GLint)
internal var ext_glGetQueryObjectiv: maybe extType_glGetQueryObjectiv
public func glGetQueryObjectiv(id: GLuint, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetQueryObjectiv
    exfn_(id, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetQueryObjectuiv = func(id: GLuint, pname: GLenum, params: maybe *GLuint)
internal var ext_glGetQueryObjectuiv: maybe extType_glGetQueryObjectuiv
public func glGetQueryObjectuiv(id: GLuint, pname: GLenum, params: maybe *GLuint)
{
    let exfn_ = unwrap ext_glGetQueryObjectuiv
    exfn_(id, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glGetQueryiv = func(target: GLenum, pname: GLenum, params: maybe *GLint)
internal var ext_glGetQueryiv: maybe extType_glGetQueryiv
public func glGetQueryiv(target: GLenum, pname: GLenum, params: maybe *GLint)
{
    let exfn_ = unwrap ext_glGetQueryiv
    exfn_(target, pname, params)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsBuffer = func(buffer: GLuint)->GLboolean
internal var ext_glIsBuffer: maybe extType_glIsBuffer
public func glIsBuffer(buffer: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsBuffer
    return exfn_(buffer)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glIsQuery = func(id: GLuint)->GLboolean
internal var ext_glIsQuery: maybe extType_glIsQuery
public func glIsQuery(id: GLuint)->GLboolean
{
    let exfn_ = unwrap ext_glIsQuery
    return exfn_(id)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glMapBuffer = func(target: GLenum, access: GLenum)->maybe *void
internal var ext_glMapBuffer: maybe extType_glMapBuffer
public func glMapBuffer(target: GLenum, access: GLenum)->maybe *void
{
    let exfn_ = unwrap ext_glMapBuffer
    return exfn_(target, access)
}

#[Swag.CallingConvention(.C)]
internal alias extType_glUnmapBuffer = func(target: GLenum)->GLboolean
internal var ext_glUnmapBuffer: maybe extType_glUnmapBuffer
public func glUnmapBuffer(target: GLenum)->GLboolean
{
    let exfn_ = unwrap ext_glUnmapBuffer
    return exfn_(target)
}
// swc-format on
// END GENERATED

const GL_CURRENT_FOG_COORD                    = GL_CURRENT_FOG_COORDINATE
const GL_FOG_COORD                            = GL_FOG_COORDINATE
const GL_FOG_COORD_ARRAY                      = GL_FOG_COORDINATE_ARRAY
const GL_FOG_COORD_ARRAY_BUFFER_BINDING       = GL_FOG_COORDINATE_ARRAY_BUFFER_BINDING
const GL_FOG_COORD_ARRAY_POINTER              = GL_FOG_COORDINATE_ARRAY_POINTER
const GL_FOG_COORD_ARRAY_STRIDE               = GL_FOG_COORDINATE_ARRAY_STRIDE
const GL_FOG_COORD_ARRAY_TYPE                 = GL_FOG_COORDINATE_ARRAY_TYPE
const GL_FOG_COORD_SRC                        = GL_FOG_COORDINATE_SOURCE
const GL_SRC0_ALPHA                           = GL_SOURCE0_ALPHA
const GL_SRC0_RGB                             = GL_SOURCE0_RGB
const GL_SRC1_ALPHA                           = GL_SOURCE1_ALPHA
const GL_SRC1_RGB                             = GL_SOURCE1_RGB
const GL_SRC2_ALPHA                           = GL_SOURCE2_ALPHA
const GL_SRC2_RGB                             = GL_SOURCE2_RGB
const GL_BUFFER_SIZE                          = 0x8764
const GL_BUFFER_USAGE                         = 0x8765
const GL_QUERY_COUNTER_BITS                   = 0x8864
const GL_CURRENT_QUERY                        = 0x8865
const GL_QUERY_RESULT                         = 0x8866
const GL_QUERY_RESULT_AVAILABLE               = 0x8867
const GL_ARRAY_BUFFER                         = 0x8892
const GL_ELEMENT_ARRAY_BUFFER                 = 0x8893
const GL_ARRAY_BUFFER_BINDING                 = 0x8894
const GL_ELEMENT_ARRAY_BUFFER_BINDING         = 0x8895
const GL_VERTEX_ARRAY_BUFFER_BINDING          = 0x8896
const GL_NORMAL_ARRAY_BUFFER_BINDING          = 0x8897
const GL_COLOR_ARRAY_BUFFER_BINDING           = 0x8898
const GL_INDEX_ARRAY_BUFFER_BINDING           = 0x8899
const GL_TEXTURE_COORD_ARRAY_BUFFER_BINDING   = 0x889A
const GL_EDGE_FLAG_ARRAY_BUFFER_BINDING       = 0x889B
const GL_SECONDARY_COLOR_ARRAY_BUFFER_BINDING = 0x889C
const GL_FOG_COORDINATE_ARRAY_BUFFER_BINDING  = 0x889D
const GL_WEIGHT_ARRAY_BUFFER_BINDING          = 0x889E
const GL_VERTEX_ATTRIB_ARRAY_BUFFER_BINDING   = 0x889F
const GL_READ_ONLY                            = 0x88B8
const GL_WRITE_ONLY                           = 0x88B9
const GL_READ_WRITE                           = 0x88BA
const GL_BUFFER_ACCESS                        = 0x88BB
const GL_BUFFER_MAPPED                        = 0x88BC
const GL_BUFFER_MAP_POINTER                   = 0x88BD
const GL_STREAM_DRAW                          = 0x88E0
const GL_STREAM_READ                          = 0x88E1
const GL_STREAM_COPY                          = 0x88E2
const GL_STATIC_DRAW                          = 0x88E4
const GL_STATIC_READ                          = 0x88E5
const GL_STATIC_COPY                          = 0x88E6
const GL_DYNAMIC_DRAW                         = 0x88E8
const GL_DYNAMIC_READ                         = 0x88E9
const GL_DYNAMIC_COPY                         = 0x88EA
const GL_SAMPLES_PASSED                       = 0x8914
