# Compile shaders

Prism contains `swc` and compiles each stage from Swag to SPIR-V 1.6 for Vulkan 1.3. It loads no library, starts no
process and reads no file, and several threads compile at once.

- [[Prism.Vulkan.Shader.Source]] is the text of one stage. Its first line names the function and the bits of its generic
  arguments, so each variant is a text of its own. The [device contract](01-device-contract.md) gives its form.
- [[Prism.ShaderCache]] compiles a source, or finds its SPIR-V in the tiers of cooked shaders.
- [[Prism.Vulkan.Shader.Reflection.parse]] reads the SPIR-V words of one stage, and [[Prism.Vulkan.Shader.Layout.merge]]
  combines the stages of a pipeline into its descriptor sets and push-constant range.

```swag
let words  = try cache.load(source)
let stage  = try Vulkan.Shader.Reflection.parse(words.toSlice())
let layout = try Vulkan.Shader.Layout.merge([stage])
```

Compilation and parsing report malformed input through `fail`; the message of a
[[Prism.Vulkan.Shader.CompileError]] names the file and the line.
