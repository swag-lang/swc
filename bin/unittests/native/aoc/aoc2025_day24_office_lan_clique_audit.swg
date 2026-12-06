#global private

// Real-life example: audit a small office LAN for trusted triplets touching a
// team-lead workstation and identify the largest fully connected admin group.

const MaxComputers     = 20
const MaxPasswordBytes = MaxComputers * 3 - 1

struct LanAudit
{
    leadTripletCount:  u32
    largestCliqueSize: u32
    passwordLength:    u32
    password:          [MaxPasswordBytes] u8
}

func parseLabel(bytes: [..] const u8, startIndex: u32)->u16
{
    return (cast(u16, bytes[startIndex]) << 8) | cast(u16, bytes[startIndex + 1])
}

func labelFirstByte(label: u16)->u8
{
    return cast(u8, (label >> 8))
}

func labelSecondByte(label: u16)->u8
{
    return cast(u8, (label & 0x00FF_u16))
}

func labelLess(left, right: u16)->bool
{
    if labelFirstByte(left) < labelFirstByte(right)
    {
        return true
    }

    if labelFirstByte(left) > labelFirstByte(right)
    {
        return false
    }

    return labelSecondByte(left) < labelSecondByte(right)
}

func isLeadComputer(label: u16)->bool
{
    return labelFirstByte(label) == 't'_u8
}

func edgeIndex(fromComputer, toComputer: u32)->u32
{
    return fromComputer * MaxComputers + toComputer
}

func findComputerIndex(labels: [..] const u16, labelCount: u32, target: u16)->u32
{
    for idx in labelCount
    {
        let index = cast(u32, idx)
        if labels[index] == target
        {
            return index
        }
    }

    return Swag.U32.Max
}

func countBits(value: u32)->u32
{
    var bits = value
    var result: u32

    while bits != 0
    {
        if (bits & 1_u32) != 0_u32
        {
            result += 1
        }
        bits >>= 1
    }

    return result
}

func isClique(mask: u32, adjacency: [..] const bool, computerCount: u32)->bool
{
    for index in computerCount
    {
        let left = cast(u32, index)
        if (mask & (1_u32 << left)) == 0_u32
        {
            continue
        }

        for idx in computerCount
        {
            let right = cast(u32, idx)
            if right <= left
            {
                continue
            }

            if (mask & (1_u32 << right)) == 0_u32
            {
                continue
            }

            if not adjacency[edgeIndex(left, right)]
            {
                return false
            }
        }
    }

    return true
}

func buildPassword(outPassword: [..] u8, outLength: *u32, labels: [..] const u16, computerCount: u32, mask: u32)
{
    var selected:      [MaxComputers] u16
    var selectedCount: u32

    for idx in computerCount
    {
        let index = cast(u32, idx)
        if (mask & (1_u32 << index)) != 0_u32
        {
            selected[selectedCount] = labels[index]
            selectedCount += 1
        }
    }

    for idx in selectedCount
    {
        let left = cast(u32, idx)
        for ordinal in selectedCount
        {
            let right = cast(u32, ordinal)
            if right <= left
            {
                continue
            }

            if labelLess(selected[right], selected[left])
            {
                let temp = selected[left]
                selected[left]  = selected[right]
                selected[right] = temp
            }
        }
    }

    var length: u32
    for idx in selectedCount
    {
        let index = cast(u32, idx)
        let label = selected[index]

        if index != 0
        {
            outPassword[length] = ','_u8
            length += 1
        }

        outPassword[length] = labelFirstByte(label)
        length              += 1
        outPassword[length] = labelSecondByte(label)
        length              += 1
    }

    deref outLength = length
}

func passwordLess(leftPassword: [..] const u8, leftLength: u32, rightPassword: [..] const u8, rightLength: u32)->bool
{
    let commonLength = Swag.min(leftLength, rightLength)

    for idx in commonLength
    {
        let index = cast(u32, idx)
        if leftPassword[index] < rightPassword[index]
        {
            return true
        }
        if leftPassword[index] > rightPassword[index]
        {
            return false
        }
    }

    return leftLength < rightLength
}

func passwordMatches(audit: LanAudit, expected: string)->bool
{
    let expectedBytes = cast([..] const u8, expected)
    if audit.passwordLength != cast(u32, expectedBytes.count)
    {
        return false
    }

    for idx in audit.passwordLength
    {
        let index = cast(u32, idx)
        if audit.password[index] != expectedBytes[index]
        {
            return false
        }
    }

    return true
}

func auditLan(connections: [..] const string)->LanAudit
{
    var result:         LanAudit
    var labels:         [MaxComputers] u16
    var adjacency:      [MaxComputers * MaxComputers] bool
    var labelSlice:     [..] u16  = labels
    var adjacencySlice: [..] bool = adjacency
    var computerCount:  u32

    for line in connections
    {
        let bytes = cast([..] const u8, line)
        Swag.assert(bytes.count == 5)
        Swag.assert(bytes[2] == '-'_u8)

        let leftLabel  = parseLabel(bytes, 0)
        let rightLabel = parseLabel(bytes, 3)

        var leftIndex = findComputerIndex(labelSlice, computerCount, leftLabel)
        if leftIndex == Swag.U32.Max
        {
            Swag.assert(computerCount < MaxComputers)
            leftIndex             = computerCount
            labels[computerCount] = leftLabel
            computerCount         += 1
        }

        var rightIndex = findComputerIndex(labelSlice, computerCount, rightLabel)
        if rightIndex == Swag.U32.Max
        {
            Swag.assert(computerCount < MaxComputers)
            rightIndex            = computerCount
            labels[computerCount] = rightLabel
            computerCount         += 1
        }

        adjacency[edgeIndex(leftIndex, rightIndex)] = true
        adjacency[edgeIndex(rightIndex, leftIndex)] = true
    }

    for idx in computerCount
    {
        let first = cast(u32, idx)
        for ordinal in computerCount
        {
            let second = cast(u32, ordinal)
            if second <= first
            {
                continue
            }

            if not adjacency[edgeIndex(first, second)]
            {
                continue
            }

            for position in computerCount
            {
                let third = cast(u32, position)
                if third <= second
                {
                    continue
                }

                if adjacency[edgeIndex(first, third)] and adjacency[edgeIndex(second, third)]
                {
                    if isLeadComputer(labels[first]) or
                       isLeadComputer(labels[second]) or
                       isLeadComputer(labels[third])
                    {
                        result.leadTripletCount += 1
                    }
                }
            }
        }
    }

    Swag.assert(computerCount < 31)
    let subsetCount = 1_u32 << computerCount

    for idx in subsetCount - 1
    {
        let mask       = cast(u32, idx) + 1
        let cliqueSize = countBits(mask)
        if cliqueSize < result.largestCliqueSize
        {
            continue
        }

        if not isClique(mask, adjacencySlice, computerCount)
        {
            continue
        }

        var candidatePassword:      [MaxPasswordBytes] u8
        var candidatePasswordSlice: [..] u8 = candidatePassword
        var resultPasswordSlice:    [..] u8 = result.password
        var candidateLength:        u32
        buildPassword(candidatePasswordSlice, ref candidateLength, labelSlice, computerCount, mask)

        if cliqueSize > result.largestCliqueSize or passwordLess(candidatePasswordSlice, candidateLength, resultPasswordSlice, result.passwordLength)
        {
            result.largestCliqueSize = cliqueSize
            result.passwordLength    = candidateLength

            for ordinal in candidateLength
            {
                let index = cast(u32, ordinal)
                result.password[index] = candidatePassword[index]
            }
        }
    }

    return result
}

#test
{
    const sampleConnections: [32] string =
        [
        "kh-tc",
        "qp-kh",
        "de-cg",
        "ka-co",
        "yn-aq",
        "qp-ub",
        "cg-tb",
        "vc-aq",
        "tb-ka",
        "wh-tc",
        "yn-cg",
        "kh-ub",
        "ta-co",
        "de-co",
        "tc-td",
        "tb-wq",
        "wh-td",
        "ta-ka",
        "td-qp",
        "aq-cg",
        "wq-ub",
        "ub-vc",
        "de-ta",
        "wq-aq",
        "wq-vc",
        "wh-yn",
        "ka-de",
        "kh-ta",
        "co-tc",
        "wh-qp",
        "tb-vc",
        "td-yn"
        ]

    let sampleAudit = auditLan(sampleConnections)

    Swag.require(sampleAudit.leadTripletCount == 7)
    Swag.require(sampleAudit.largestCliqueSize == 4)
    Swag.require(passwordMatches(sampleAudit, "co,de,ka,ta"))

    const compactConnections: [6] string =
        [
        "aa-bb",
        "aa-cc",
        "aa-tt",
        "bb-cc",
        "bb-tt",
        "cc-tt"
        ]

    let compactAudit = auditLan(compactConnections)

    Swag.require(compactAudit.leadTripletCount == 3)
    Swag.require(compactAudit.largestCliqueSize == 4)
    Swag.require(passwordMatches(compactAudit, "aa,bb,cc,tt"))
}
