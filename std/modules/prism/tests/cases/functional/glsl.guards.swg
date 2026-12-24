#global private

using Core

const OpExtInst           = 12_u32
const OpConstant          = 43_u32
const OpFunction          = 54_u32
const OpAccessChain       = 65_u32
const OpBranchConditional = 250_u32

// A statement whose operation is undefined when its guard is false.
struct Guarded
{
    text:     string
    opcode:   u32              // Operation the guard protects.
    extended: u32  = 0         // For `OpExtInst`, the instruction of GLSL.std.450.
    lastOnly: bool = false     // Whether only the last access chain with a variable index is guarded.
}

// Requires that the program `text`, optimized, runs the operation of `guarded` in a block a
// condition leads to, never in the first one.
func requireGuarded(text: string, guarded: Guarded, stage: Vulkan.Shader.Stage)
{
    let words = expect compileGlsl(text, stage, .Performance)
    var constants:             HashSet!{u32}
    var functions, found:      u32
    var firstBranch, firstUse: u64 = Swag.U64.Max
    var at    = 5_u64
    while at < words.count
    {
        let count  = words[at] >> 16
        let opcode = words[at] & 0xFFFF
        switch opcode
        {
        case OpConstant: constants.add(words[at + 2])
        case OpFunction: functions += 1
        case OpBranchConditional where firstBranch == Swag.U64.Max: firstBranch = at
        }

        var matches = opcode == guarded.opcode
        if matches and opcode == OpExtInst
        {
            matches = words[at + 4] == guarded.extended
        }
        else if matches and opcode == OpAccessChain
        {
            matches = false
            for index in 4 until count
            {
                matches = matches or not constants.contains(words[at + index])
            }
        }

        if matches
        {
            found += 1
            if firstUse == Swag.U64.Max or guarded.lastOnly
            {
                firstUse = at
            }
        }

        at += count
    }

    Swag.require(functions == 1 and found != 0, guarded.text)
    Swag.require(firstBranch < firstUse, guarded.text)
}

// Optimized compute shaders keep the guards of their undefined operations: a division by zero, a
// shift past the width or an index out of bounds never runs.
#test
{
    const Header = """
                   #version 460
                   layout(local_size_x = 1) in;
                   layout(std430, binding = 0) buffer Output { uint ou[8]; float of[8]; int oi[8]; };
                   layout(std430, binding = 1) readonly buffer Input
                   {
                       uint a; uint n; int b; int m; vec3 v; uint k; float x; float y; uint table[4];
                   };
                   layout(std430, binding = 2) readonly buffer List { uint d[]; } lists[4];
                   shared uint s[4];
                   uint ratio(uint p, uint q) { return p / q; }
                   void main()
                   {

                   """
    let cases: [?] Guarded = [
        {"ou[0] = n != 0u ? a / n : 7u;", 134},
        {"oi[0] = m != 0 ? b / m : 7;", 135},
        {"of[0] = y != 0.0 ? x / y : 7.0;", 136},
        {"ou[0] = n != 0u ? a % n : 7u;", 137},
        {"oi[0] = m > 0 ? b % m : 7;", 139},
        {"of[0] = y != 0.0 ? mod(x, y) : 7.0;", 141},
        {"ou[0] = k < 32u ? a >> k : 0u;", 194},
        {"oi[0] = k < 32u ? b >> k : 0;", 195},
        {"ou[0] = k < 32u ? a << k : 0u;", 196},
        {"ou[0] = k < 24u ? bitfieldExtract(a, int(k), 8) : 0u;", 203},
        {"vec3 t = v; of[0] = k < 3u ? t[k] : 1.0;", 77},
        {"vec3 t = v; if (k < 3u) t[k] = x; of[0] = t.x + t.y * t.z;", 78},
        {"uint t[4] = uint[4](a, n, 3u, 4u); ou[1] = t[n & 3u]; ou[0] = k < 4u ? t[k] : 1u;", OpAccessChain, lastOnly: true},
        {"ou[0] = k < 4u ? table[k] : 1u;", OpAccessChain},
        {"s[n & 3u] = a; ou[0] = k < 4u ? s[k] : 1u;", OpAccessChain, lastOnly: true},
        {"ou[0] = k < 4u ? uint(lists[k].d.length()) : 1u;", 68},
        {"oi[0] = abs(x) < 1e9 ? int(x) : 0;", 110},
        {"ou[0] = x >= 0.0 && x < 1e9 ? uint(x) : 0u;", 109},
        {"of[0] = x >= 0.0 ? sqrt(x) : 0.0;", OpExtInst, 31},
        {"of[0] = x > 0.0 ? log2(x) : 0.0;", OpExtInst, 30},
        {"of[0] = x > 0.0 ? pow(x, y) : 0.0;", OpExtInst, 26},
        {"vec3 r = dot(v, v) > 0.0 ? normalize(v) : vec3(0.0); of[0] = r.x + r.y * r.z;", OpExtInst, 69},
        {"of[0] = y >= 0.0 ? clamp(x, 0.0, y) : 7.0;", OpExtInst, 43},
        {"of[0] = y > 0.0 ? smoothstep(0.0, y, x) : 7.0;", OpExtInst, 49},
        {"ou[0] = n != 0u ? atomicAdd(ou[1], 1u) : 7u;", 234},
        {"ou[0] = n != 0u ? ratio(a, n) : 7u;", 134},
        {"uint r = 7u; if (n != 0u) r = a / n; uint t = 9u; if (n != 0u) t = a / n; ou[0] = r; ou[1] = t;", 134},
        {"uint r = 7u; if (k > 2u) { if (n != 0u) r = a / n; } ou[0] = r;", 134},
        {"ou[0] = (n != 0u && a / n > 3u) ? 1u : 0u;", 134}]
    for guarded in cases
    {
        var text: String = Header
        text += guarded.text
        text += "\n}\n"
        requireGuarded(text, guarded, .Compute)
    }
}

// So do optimized fragment shaders, with their derivatives and their textures.
#test
{
    const Header = """
                   #version 460
                   layout(location = 0) in vec2 uv;
                   layout(location = 1) flat in uint k;
                   layout(location = 0) out vec4 color;
                   layout(binding = 0) uniform sampler2D image;
                   layout(binding = 1) uniform sampler2D images[4];
                   void main()
                   {

                   """
    let cases: [?] Guarded = [
        {"color = k != 0u ? vec4(dFdx(uv.x)) : vec4(0.0);",                                                      207},
        {"color = k != 0u ? texture(image, uv) : vec4(0.0);",                                                    87},
        {"color = k < 4u ? textureLod(images[k], uv, 0.0) : vec4(0.0);",                                         OpAccessChain},
        {"color = k < 4u ? texelFetch(image, ivec2(k), 0) : vec4(0.0);",                                         95},
        {"color = int(k) < textureQueryLevels(image) ? vec4(textureSize(image, int(k)), 0.0, 0.0) : vec4(0.0);", 103}]
    for guarded in cases
    {
        var text: String = Header
        text += guarded.text
        text += "\n}\n"
        requireGuarded(text, guarded, .Fragment)
    }
}

// A function that returns early stays a call: only a loop or a switch around its body could leave it,
// and drivers compile those badly. A negated condition swaps the sides of its branch.
#test
{
    const OpSwitch     = 251_u32
    const OpLoopMerge  = 246_u32
    const OpLogicalNot = 168_u32
    const Text         = """
                 #version 460
                 layout(local_size_x = 1) in;
                 layout(std430, binding = 0) buffer Output { uint o[4]; };
                 uint early(uint x)
                 {
                     if (x == 0u) return 7u;
                     o[1] = x;
                     return 100u / x;
                 }
                 void main()
                 {
                     uint x = o[0];
                     if (x > 3u || o[x] == 2u) o[2] = early(x);
                     bool small = x < 2u;
                     if (!small) o[3] = o[2] + 1u;
                 }
                 """

    let words = expect compileGlsl(Text, .Compute, .Performance)
    var functions: u32
    for var at = 5_u64; at < words.count; at += words[at] >> 16
    {
        let opcode = words[at] & 0xFFFF
        Swag.require(opcode != OpSwitch and opcode != OpLoopMerge and opcode != OpLogicalNot)
        functions += opcode == OpFunction ? 1 : 0
    }

    Swag.require(functions == 2)
}
