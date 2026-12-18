#global internal
#global namespace Viewers.Model

using Core, Vulkan

#static if #hastag("Scope.ShadercAdapter")
{
    private const Adapter = #gettag("Scope.ShadercAdapter", string, "")

    #[Swag.Foreign("scope_shaderc", link: Adapter, callconv: .C)]
    private func scope_shaderc_symbol(name: [*] const u8, size: u64)->maybe *const void;

    private var g_ShaderCompiler: Shader.Compiler
    private var g_ShaderCompilerLock: Swag.Mutex
}

func modelShaderCompiler()->maybe Shader.ICompiler fail
{
    #static if #hastag("Scope.ShadercAdapter")
    {
        Sync.scopedLock(ref g_ShaderCompilerLock)
        if g_ShaderCompiler.identity.isEmpty()
        {
            g_ShaderCompiler = try Shader.Compiler.fromSymbols(func||(name) => scope_shaderc_symbol(name.buffer, name.count))
        }

        return ref g_ShaderCompiler
    }
    else
    {
        return null
    }
}
