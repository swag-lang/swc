# Compile shaders

`Vulkan.Shader` compiles GLSL to SPIR-V for Vulkan 1.3 and reflects
its resource layout for pipeline creation.

- [[Prism.Vulkan.Shader.Compiler]] compiles GLSL 4.50 and 4.60 to SPIR-V 1.6 for Vulkan 1.3. It is
  written in Swag and part of Prism: it loads no library and starts no process.
- [[Prism.Vulkan.Shader.Source]] carries [[Prism.Vulkan.Shader.CompileOptions]]: optimization level,
  debug information, automatic resource bindings and automatic stage locations. A shader cache
  keys on every option. The `Implicit` dialect keeps names and automatic assignments enabled so
  [[Prism.Vulkan.Shader.Remap]] continues to match stages by name while performance optimization runs.
- [[Prism.Vulkan.Shader.Reflection.parse]] reads the SPIR-V words of one stage, and [[Prism.Vulkan.Shader.Layout.merge]]
  combines the stages of a pipeline into its descriptor sets and push-constant range.

```swag
const ComputeText = """
                    #version 450
                    layout(local_size_x = TILE) in;
                    void main() {}
                    """

let source   = Vulkan.Shader.Source{text: ComputeText, stage: .Compute, defines: [{"TILE", "16"}], compileOptions: {optimization: .Performance}}
var compiler: Vulkan.Shader.Compiler
let words    = try compiler.compile(source)
let stage    = try Vulkan.Shader.Reflection.parse(words.toSlice())
let layout   = try Vulkan.Shader.Layout.merge([stage])
```

Compilation and parsing report malformed input through `fail`; the message of a
[[Prism.Vulkan.Shader.CompileError]] names the file and the line. Several threads can share one
[[Prism.Vulkan.Shader.Compiler]]. Prism caches the compiled shaders
as cooked assets (`Prism.ShaderCache`).
