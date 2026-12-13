//! Format: JPEG XL modular prediction trees and residual streams.
//! Role: Reads prefix-coded contexts and reconstructs bounded residual runs.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

const MaximumTreeNodes          = 4096
internal const PropertyCount             = 32
const MinimumLzSymbol: [4] Tier = [{0, 224}, {0, 512}, {0, 4096}, {15, 8}]
const MinimumLzLength: [4] Tier = [{0, 3}, {0, 4}, {2, 5}, {8, 9}]

internal struct EntropyCode
{
    prefixes: Array!{PrefixTable}
    states:   Array!{AnsTable}
    prefix:   bool
    configs:  Array!{Hybrid}
    contexts: Array!{u32}
    lzSymbol, lzLength: u32
    lzConfig: Hybrid
}

struct EntropyState
{
    value: u32
}

internal func beginEntropy(input: *BitInput, coding: *const EntropyCode)->EntropyState fail
{
    if coding.prefix
    {
        return {}
    }

    let state = try input.read(32)
    if state < 0x10000
    {
        fail InvalidFormatError{"JPEG XL ANS initialization state is invalid"}
    }

    return {state}
}

internal func finishEntropy(state: EntropyState, coding: *const EntropyCode) fail
{
    if not coding.prefix and state.value != AnsMarker
    {
        fail InvalidFormatError{"JPEG XL ANS stream does not reach its final state"}
    }
}

#[Swag.Inline]
func readToken(input: *BitInput, coding: *const EntropyCode, state: *EntropyState, cluster: u32)->u32 fail
{
    if coding.prefix
    {
        return try coding.prefixes[cluster].read(input)
    }

    let slot = coding.states[cluster].slots.storage()[state.value & (AnsRange - 1)]
    state.value = ((slot & (AnsRange - 1)) + 1) * (state.value >> AnsPrecision) + ((slot >> AnsPrecision) & (AnsRange - 1))
    if state.value < 0x10000
    {
        state.value = (state.value << 16) | try input.read(16)
    }

    return slot >> 24
}

#[Swag.Inline]
internal func readValue(input: *BitInput, coding: *const EntropyCode, state: *EntropyState, context: u32)->u32 fail
{
    let cluster = coding.contexts[context]
    return try readInteger(input, try readToken(input, coding, state, cluster), coding.configs[cluster])
}

internal func readEntropy(input: *BitInput, contextCount: u32, allowLz: bool, allowCompressedMap = true)->EntropyCode fail
{
    var result: EntropyCode
    let lz = try input.read(1) != 0
    if lz
    {
        if not allowLz
        {
            fail UnsupportedFormatError{"JPEG XL tree tokens cannot use LZ77 in this profile"}
        }

        result.lzSymbol = try input.tier(MinimumLzSymbol)
        result.lzLength = try input.tier(MinimumLzLength)
        result.lzConfig = try readHybrid(input, 8)
    }

    let total = contextCount + cast(u32, lz)
    result.contexts.resize(total)
    if total > 1
    {
        if try input.read(1)
        {
            let width = try input.read(2)
            for c in total
            {
                result.contexts[c] = try input.read(width)
            }
        }
        else
        {
            if not allowCompressedMap
            {
                fail UnsupportedFormatError{"JPEG XL nested entropy context maps are unsupported"}
            }

            let mtf      = try input.read(1) != 0
            let mapCode  = try readEntropy(input, 1, false, false)
            var mapState = try beginEntropy(input, ref mapCode)
            var alphabet: [256] u8
            if mtf
            {
                for i in 256
                {
                    alphabet[i] = cast(u8, i)
                }
            }

            for c in total
            {
                let index = try readValue(input, ref mapCode, ref mapState, 0)
                if index > 255
                {
                    fail InvalidFormatError{"JPEG XL context map index is invalid"}
                }

                if mtf
                {
                    let symbol = alphabet[index]
                    for i in index
                    {
                        alphabet[index - i] = alphabet[index - i - 1]
                    }

                    alphabet[0]        = symbol
                    result.contexts[c] = symbol
                }
                else
                {
                    result.contexts[c] = index
                }
            }

            try finishEntropy(mapState, ref mapCode)
        }
    }

    var clusters = 1_u32
    var present: [256] bool
    var seen:    u32
    for cluster in result.contexts
    {
        clusters = Math.max(clusters, cluster + 1)
        if not present[cluster]
        {
            present[cluster] = true
            seen += 1
        }
    }

    if seen != clusters
    {
        fail InvalidFormatError{"JPEG XL context map omits a histogram"}
    }

    result.prefix = try input.read(1) != 0
    let bits = result.prefix ? cast(u32, MaximumPrefixBits) : 5 + try input.read(2)
    result.configs.resize(clusters)
    for c in clusters
    {
        result.configs[c] = try readHybrid(input, bits)
    }

    if result.prefix
    {
        var alphabet: [256] u32
        result.prefixes.resize(clusters)
        for c in clusters
        {
            alphabet[c] = 1 + try input.variable()
            if alphabet[c] > 1_u32 << MaximumPrefixBits
            {
                fail InvalidFormatError{"JPEG XL prefix alphabet exceeds its format limit"}
            }
        }

        for c in clusters
        {
            result.prefixes[c] = try readPrefix(input, alphabet[c])
        }
    }
    else
    {
        result.states.resize(clusters)
        for c in clusters
        {
            result.states[c] = try readAnsTable(input, 1_u32 << bits)
        }
    }

    return #move result
}

struct PredictionNode
{
    property, child, context, predictor: u32
    split, offset: s32
    multiplier:    u32
}

internal const FusedLiteralBits = 11_u32

func makeFusedLiterals(coding: *const EntropyCode)->Array!{Array!{u32}}
{
    var result: Array!{Array!{u32}}
    result.resize(coding.prefixes.count)
    for ref table, cluster in coding.prefixes
    {
        let config     = coding.configs[cluster]
        let firstExtra = 1_u32 << config.split
        let known      = config.most + config.least
        let highMask   = (1_u32 << config.most) - 1
        let lowMask    = (1_u32 << config.least) - 1
        let indexMask  = (1_u32 << table.width) - 1
        let source     = table.lookup.storage()
        let entries    = 1_u32 << FusedLiteralBits
        result[cluster].reserve(entries)
        result[cluster].count = entries
        let destination = result[cluster].storage()
        for key in entries
        {
            destination[key] = 0
            let prefix = source[key & indexMask]
            let token  = prefix & 0xFFFF
            let width  = prefix >> 16
            if width > FusedLiteralBits or (coding.lzSymbol and token >= coding.lzSymbol)
            {
                continue
            }

            var value = token
            var bits  = width
            if token >= firstExtra
            {
                let extra = config.split - known + ((token - firstExtra) >> known)
                bits += extra
                if bits > FusedLiteralBits or extra + known >= 32
                {
                    continue
                }

                let high   = (1_u32 << config.most) | ((token >> config.least) & highMask)
                let low    = token & lowMask
                let suffix = (key >> width) & ((1_u32 << extra) - 1)
                value = (((high << extra) | suffix) << config.least) | low
            }

            if value <= 0x03FF_FFFF
            {
                // The low bit marks a literal, followed by its consumed bits and unsigned value.
                destination[key] = 1 | (bits << 1) | (value << 6)
            }
        }
    }

    return #move result
}

internal struct ResidualPlan
{
    nodes:             Array!{PredictionNode}
    coding:            EntropyCode
    fused:             Array!{Array!{u32}}
    spatial, weighted: bool
    propertyMask:      u64
    simpleGradient = true
    simpleWeighted = true
    references:        u32
}

internal func readGlobalTree(input: *BitInput, large: bool)->ResidualPlan fail
{
    try input.ensure(1, 1)     // Default DC quantization.
    if not try input.read(1)
    {
        return {}
    }

    return try readPredictionPlan(input, large)
}

internal func readPredictionPlan(input: *BitInput, large: bool)->ResidualPlan fail
{
    let treeCodes = try readEntropy(input, 6, false)
    var treeState = try beginEntropy(input, ref treeCodes)
    var result: ResidualPlan
    var todo      = 1_u32
    var leaves: u32
    while todo
    {
        if result.nodes.count >= MaximumTreeNodes
        {
            fail UnsupportedFormatError{"JPEG XL prediction tree exceeds the supported node count"}
        }

        todo -= 1
        let property = try readValue(input, ref treeCodes, ref treeState, 1)
        if property
        {
            if property > PropertyCount
            {
                fail UnsupportedFormatError{"JPEG XL prediction tree needs more reference channels"}
            }

            result.propertyMask |= 1_u64 << (property - 1)
            result.spatial      = result.spatial or property > 2
            result.weighted     = result.weighted or property == 16
            if property > 16
            {
                result.references = Math.max(result.references, (property - 17) / 4 + 1)
            }

            let split = unzigzag(try readValue(input, ref treeCodes, ref treeState, 0))
            let child = cast(u32, result.nodes.count) + todo + 1
            result.nodes.add({property: property, child: child, split: split})
            todo += 2
            continue
        }

        let predictor = try readValue(input, ref treeCodes, ref treeState, 2)
        let offset    = unzigzag(try readValue(input, ref treeCodes, ref treeState, 3))
        let shift     = try readValue(input, ref treeCodes, ref treeState, 4)
        let extra     = try readValue(input, ref treeCodes, ref treeState, 5)
        if shift >= 31 or extra >= (1_u32 << (31 - shift)) - 1
        {
            fail InvalidFormatError{"JPEG XL prediction multiplier is invalid"}
        }

        if predictor >= 14
        {
            fail UnsupportedFormatError{"JPEG XL prediction tree needs an unsupported predictor"}
        }

        result.weighted = result.weighted or predictor == 6
        let multiplier = (extra + 1) << shift
        result.simpleGradient = result.simpleGradient and predictor == 5 and not offset and multiplier == 1
        result.simpleWeighted = result.simpleWeighted and predictor == 6 and not offset and multiplier == 1
        result.nodes.add({context: leaves, predictor: predictor, offset: offset, multiplier: multiplier})
        leaves += 1
    }

    try finishEntropy(treeState, ref treeCodes)
    result.coding = try readEntropy(input, leaves, true)
    if large and
       not result.spatial and
       not result.weighted and
       result.coding.prefix and
       result.coding.prefixes.count <= 8
    {
        result.fused = makeFusedLiterals(ref result.coding)
    }

    return #move result
}

#[Swag.Inline]
internal func predictionFor(plan: *const ResidualPlan, properties: *const ([PropertyCount] s32))->*const PredictionNode
{
    var node = ref plan.nodes[0]
    while node.property
    {
        let value = (deref properties)[node.property - 1]
        node = ref plan.nodes[node.child + cast(u32, value <= node.split)]
    }

    return node
}

internal const LzWindow        = 1_u32 << 20
const NearbyDistances = 120_u32

internal struct ResidualRun
{
    last, left, produced:  u32
    copyIndex, windowMask, distanceWidth: u32
    repeatOnly, copyZeros: bool
    history:               Array!{u32}
    state:                 EntropyState
}

impl ResidualRun
{
    internal mtd init(coding: *const EntropyCode, capacity, distanceWidth: u32)
    {
        if not coding.lzSymbol
        {
            return
        }

        .distanceWidth = distanceWidth
        if coding.prefix
        {
            let distance = coding.contexts[coding.contexts.count - 1]
            let table    = ref coding.prefixes[distance]
            let config   = coding.configs[distance]
            .repeatOnly = not table.width and
                          table.lookup[0] == cast(u32, distanceWidth != 0) and
                          (config.split != 0 or not config.most and not config.least)
        }

        if not .repeatOnly
        {
            let size = 1_u32 << (32 - Math.leadingZeros(Math.min(capacity, LzWindow) - 1))
            .history.reserve(size)
            .windowMask = size - 1
        }
    }

    #[Swag.Inline]
    internal mtd emit(value: u32)->u32
    {
        .last = value
        if .history.capacity
        {
            .history.storage()[.produced & .windowMask] = value
        }

        .produced += 1
        return value
    }

    #[Swag.Inline]
    mtd copy()->u32
    {
        .left -= 1
        if .repeatOnly or .copyZeros
        {
            return .emit(.copyZeros ? 0_u32 : .last)
        }

        let value = .history.storage()[.copyIndex & .windowMask]
        .copyIndex += 1
        return .emit(value)
    }

    #[Swag.Inline]
    internal mtd readUnsigned(input: *BitInput, coding: *const EntropyCode, context, capacity: u32)->u32 fail
    {
        if .left
        {
            return .copy()
        }

        let cluster = coding.contexts[context]
        let token   = try readToken(input, coding, ref .state, cluster)
        if not coding.lzSymbol or token < coding.lzSymbol
        {
            return .emit(try readInteger(input, token, coding.configs[cluster]))
        }

        let count = cast(u64, try readInteger(input, token - coding.lzSymbol, coding.lzConfig)) + coding.lzLength
        if count > capacity - .produced
        {
            fail InvalidFormatError{"JPEG XL modular run exceeds its group"}
        }

        var distance = 1_u32
        if not .repeatOnly
        {
            let code = try readValue(input, coding, ref .state, cast(u32, coding.contexts.count - 1))
            if .distanceWidth
            {
                distance = code < NearbyDistances ? cast(u32, Webp.losslessDistance(cast(s32, .distanceWidth), code + 1)) : code - NearbyDistances + 1
            }
            else
            {
                distance = Math.min(code, Swag.U32.Max - 1) + 1
            }
        }

        let available = Math.min(distance, Math.min(.produced, LzWindow))
        .left      = cast(u32, count)
        .copyZeros = not available
        .copyIndex = .produced - available
        return .copy()
    }

    #[Swag.Inline]
    internal mtd read(input: *BitInput, coding: *const EntropyCode, context, capacity: u32)->s32 fail
    {
        return unzigzag(try .readUnsigned(input, coding, context, capacity))
    }
}
