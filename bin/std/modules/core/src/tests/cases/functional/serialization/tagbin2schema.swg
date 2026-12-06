#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core.Errors

func tagBin2SchemaDocument(typeId: Guid128, version: u32, payload: [..] const u8)->Array!{u8}
{
    var document: Array!{u8}
    document.add([0x53_u8, 0x57, 0x41, 0x47, 0x54, 0x42, 0x32, 0x00,
                  0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
    document.add(typeId.bytes)
    document.add([0_u8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    document.add(payload)
    var stream = ByteStream.openWrite(ref document)
    stream.setPosition(32)
    stream.writeLittleEndian(version)
    stream.setPosition(36)
    stream.writeLittleEndian(payload.count)
    stream.writeLittleEndian(Hash.crc32c(payload))
    return document
}

// Concrete schema chain for the direct backend's MaxDepth boundary tests.
#[Serialization.TagBinTypeId("ffff0000-0000-0000-0000-000000000000")]
struct TagBin2DepthNode0
{
    #[Serialization.TagBinFieldId(1)]
    value: u8 = 0
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000001")]
struct TagBin2DepthNode1
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode0 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000002")]
struct TagBin2DepthNode2
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode1 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000003")]
struct TagBin2DepthNode3
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode2 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000004")]
struct TagBin2DepthNode4
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode3 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000005")]
struct TagBin2DepthNode5
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode4 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000006")]
struct TagBin2DepthNode6
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode5 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000007")]
struct TagBin2DepthNode7
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode6 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000008")]
struct TagBin2DepthNode8
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode7 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000009")]
struct TagBin2DepthNode9
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode8 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000a")]
struct TagBin2DepthNode10
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode9 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000b")]
struct TagBin2DepthNode11
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode10 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000c")]
struct TagBin2DepthNode12
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode11 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000d")]
struct TagBin2DepthNode13
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode12 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000e")]
struct TagBin2DepthNode14
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode13 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000f")]
struct TagBin2DepthNode15
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode14 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000010")]
struct TagBin2DepthNode16
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode15 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000011")]
struct TagBin2DepthNode17
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode16 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000012")]
struct TagBin2DepthNode18
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode17 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000013")]
struct TagBin2DepthNode19
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode18 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000014")]
struct TagBin2DepthNode20
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode19 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000015")]
struct TagBin2DepthNode21
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode20 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000016")]
struct TagBin2DepthNode22
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode21 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000017")]
struct TagBin2DepthNode23
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode22 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000018")]
struct TagBin2DepthNode24
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode23 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000019")]
struct TagBin2DepthNode25
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode24 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001a")]
struct TagBin2DepthNode26
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode25 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001b")]
struct TagBin2DepthNode27
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode26 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001c")]
struct TagBin2DepthNode28
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode27 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001d")]
struct TagBin2DepthNode29
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode28 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001e")]
struct TagBin2DepthNode30
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode29 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001f")]
struct TagBin2DepthNode31
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode30 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000020")]
struct TagBin2DepthNode32
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode31 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000021")]
struct TagBin2DepthNode33
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode32 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000022")]
struct TagBin2DepthNode34
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode33 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000023")]
struct TagBin2DepthNode35
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode34 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000024")]
struct TagBin2DepthNode36
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode35 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000025")]
struct TagBin2DepthNode37
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode36 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000026")]
struct TagBin2DepthNode38
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode37 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000027")]
struct TagBin2DepthNode39
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode38 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000028")]
struct TagBin2DepthNode40
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode39 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000029")]
struct TagBin2DepthNode41
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode40 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002a")]
struct TagBin2DepthNode42
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode41 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002b")]
struct TagBin2DepthNode43
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode42 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002c")]
struct TagBin2DepthNode44
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode43 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002d")]
struct TagBin2DepthNode45
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode44 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002e")]
struct TagBin2DepthNode46
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode45 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002f")]
struct TagBin2DepthNode47
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode46 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000030")]
struct TagBin2DepthNode48
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode47 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000031")]
struct TagBin2DepthNode49
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode48 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000032")]
struct TagBin2DepthNode50
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode49 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000033")]
struct TagBin2DepthNode51
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode50 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000034")]
struct TagBin2DepthNode52
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode51 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000035")]
struct TagBin2DepthNode53
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode52 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000036")]
struct TagBin2DepthNode54
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode53 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000037")]
struct TagBin2DepthNode55
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode54 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000038")]
struct TagBin2DepthNode56
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode55 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000039")]
struct TagBin2DepthNode57
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode56 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003a")]
struct TagBin2DepthNode58
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode57 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003b")]
struct TagBin2DepthNode59
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode58 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003c")]
struct TagBin2DepthNode60
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode59 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003d")]
struct TagBin2DepthNode61
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode60 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003e")]
struct TagBin2DepthNode62
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode61 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003f")]
struct TagBin2DepthNode63
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode62 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000040")]
struct TagBin2DepthNode64
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode63 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000041")]
struct TagBin2DepthNode65
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode64 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000042")]
struct TagBin2DepthNode66
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode65 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000043")]
struct TagBin2DepthNode67
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode66 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000044")]
struct TagBin2DepthNode68
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode67 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000045")]
struct TagBin2DepthNode69
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode68 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000046")]
struct TagBin2DepthNode70
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode69 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000047")]
struct TagBin2DepthNode71
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode70 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000048")]
struct TagBin2DepthNode72
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode71 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000049")]
struct TagBin2DepthNode73
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode72 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004a")]
struct TagBin2DepthNode74
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode73 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004b")]
struct TagBin2DepthNode75
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode74 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004c")]
struct TagBin2DepthNode76
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode75 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004d")]
struct TagBin2DepthNode77
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode76 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004e")]
struct TagBin2DepthNode78
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode77 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004f")]
struct TagBin2DepthNode79
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode78 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000050")]
struct TagBin2DepthNode80
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode79 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000051")]
struct TagBin2DepthNode81
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode80 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000052")]
struct TagBin2DepthNode82
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode81 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000053")]
struct TagBin2DepthNode83
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode82 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000054")]
struct TagBin2DepthNode84
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode83 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000055")]
struct TagBin2DepthNode85
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode84 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000056")]
struct TagBin2DepthNode86
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode85 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000057")]
struct TagBin2DepthNode87
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode86 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000058")]
struct TagBin2DepthNode88
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode87 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000059")]
struct TagBin2DepthNode89
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode88 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005a")]
struct TagBin2DepthNode90
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode89 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005b")]
struct TagBin2DepthNode91
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode90 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005c")]
struct TagBin2DepthNode92
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode91 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005d")]
struct TagBin2DepthNode93
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode92 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005e")]
struct TagBin2DepthNode94
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode93 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005f")]
struct TagBin2DepthNode95
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode94 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000060")]
struct TagBin2DepthNode96
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode95 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000061")]
struct TagBin2DepthNode97
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode96 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000062")]
struct TagBin2DepthNode98
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode97 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000063")]
struct TagBin2DepthNode99
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode98 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000064")]
struct TagBin2DepthNode100
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode99 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000065")]
struct TagBin2DepthNode101
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode100 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000066")]
struct TagBin2DepthNode102
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode101 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000067")]
struct TagBin2DepthNode103
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode102 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000068")]
struct TagBin2DepthNode104
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode103 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000069")]
struct TagBin2DepthNode105
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode104 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006a")]
struct TagBin2DepthNode106
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode105 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006b")]
struct TagBin2DepthNode107
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode106 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006c")]
struct TagBin2DepthNode108
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode107 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006d")]
struct TagBin2DepthNode109
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode108 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006e")]
struct TagBin2DepthNode110
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode109 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006f")]
struct TagBin2DepthNode111
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode110 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000070")]
struct TagBin2DepthNode112
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode111 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000071")]
struct TagBin2DepthNode113
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode112 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000072")]
struct TagBin2DepthNode114
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode113 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000073")]
struct TagBin2DepthNode115
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode114 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000074")]
struct TagBin2DepthNode116
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode115 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000075")]
struct TagBin2DepthNode117
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode116 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000076")]
struct TagBin2DepthNode118
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode117 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000077")]
struct TagBin2DepthNode119
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode118 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000078")]
struct TagBin2DepthNode120
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode119 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000079")]
struct TagBin2DepthNode121
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode120 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007a")]
struct TagBin2DepthNode122
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode121 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007b")]
struct TagBin2DepthNode123
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode122 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007c")]
struct TagBin2DepthNode124
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode123 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007d")]
struct TagBin2DepthNode125
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode124 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007e")]
struct TagBin2DepthNode126
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode125 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007f")]
struct TagBin2DepthNode127
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode126 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000080")]
struct TagBin2DepthNode128
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBin2DepthNode127 = {}
}

#[Serialization.TagBinTypeId("00112233-4455-6677-8899-aabbccddeeff")]
struct TagBin2SchemaValidNested
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

#[Serialization.TagBinTypeId("10213243-5465-7687-98a9-bacbdcedfe0f")]
struct TagBin2SchemaValidRoot
{
    #[Serialization.TagBinFieldId(10)]
    nested: TagBin2SchemaValidNested

    #[Serialization.NoSerialize]
    ignored: u32
}

#[Serialization.TagBinTypeId("20314253-6475-8697-a8b9-cadbecfd0e1f")]
struct TagBin2SchemaMissingFieldId
{
    value: u32
}

#[Serialization.TagBinTypeId("30415263-7485-96a7-b8c9-daebfc0d1e2f")]
struct TagBin2SchemaZeroFieldId
{
    #[Serialization.TagBinFieldId(0)]
    value: u32
}

#[Serialization.TagBinTypeId("40516273-8495-a6b7-c8d9-eafb0c1d2e3f")]
struct TagBin2SchemaDuplicateFieldIds
{
    #[Serialization.TagBinFieldId(3)]
    first: u32

    #[Serialization.TagBinFieldId(3)]
    second: u32
}

#[Serialization.TagBinTypeId("not-a-uuid")]
struct TagBin2SchemaInvalidTypeId
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000000")]
struct TagBin2SchemaZeroTypeId
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

#[Serialization.TagBinTypeId("50617283-94a5-b6c7-d8e9-fa0b1c2d3e4f")]
struct TagBin2SchemaDuplicateTypeA
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

#[Serialization.TagBinTypeId("50617283-94a5-b6c7-d8e9-fa0b1c2d3e4f")]
struct TagBin2SchemaDuplicateTypeB
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

struct TagBin2SchemaMissingTypeId
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

#[Serialization.TagBinTypeId("61728394-a5b6-c7d8-e9fa-0b1c2d3e4f50")]
#[Serialization.Version(3)]
struct TagBin2TypedNested
{
    #[Serialization.TagBinFieldId(1)]
    name: String

    #[Serialization.TagBinFieldId(4)]
    score: s32
}

enum TagBin2TypedMode: u8
{
    Off
    Fast
    Exact
}

#[Serialization.TagBinTypeId("728394a5-b6c7-d8e9-fa0b-1c2d3e4f5061")]
#[Serialization.Version(2)]
struct TagBin2TypedRoot
{
    #[Serialization.TagBinFieldId(1)]
    count: s64

    #[Serialization.TagBinFieldId(2)]
    title: String

    #[Serialization.TagBinFieldId(5)]
    values: Array!{u32}

    #[Serialization.TagBinFieldId(9)]
    nested: TagBin2TypedNested

    #[Serialization.TagBinFieldId(12)]
    raw: Array!{u8}

    #[Serialization.TagBinFieldId(13)]
    fixedRaw: [4]u8
}

#[Serialization.TagBinTypeId("8394a5b6-c7d8-e9fa-0b1c-2d3e4f506172")]
#[Serialization.Version(1)]
struct TagBin2TypedOldShape
{
    #[Serialization.TagBinFieldId(1)]
    count: u32

    #[Serialization.TagBinFieldId(2)]
    name: String
}

#[Serialization.TagBinTypeId("8394a5b6-c7d8-e9fa-0b1c-2d3e4f506172")]
#[Serialization.Version(2)]
struct TagBin2TypedNewShape
{
    #[Serialization.TagBinFieldId(1)]
    count: u32

    #[Serialization.TagBinFieldId(2)]
    displayName: String

    #[Serialization.TagBinFieldId(7)]
    enabled: bool
}

#[Serialization.TagBinTypeId("94a5b6c7-d8e9-fa0b-1c2d-3e4f50617283")]
#[Serialization.Version(2)]
struct TagBin2TypedFutureRecord
{
    #[Serialization.TagBinFieldId(1)]
    count: u32

    #[Serialization.TagBinFieldId(8)]
    futureText: String
}

#[Serialization.TagBinTypeId("94a5b6c7-d8e9-fa0b-1c2d-3e4f50617283")]
#[Serialization.Version(1)]
struct TagBin2TypedOldReader
{
    #[Serialization.TagBinFieldId(1)]
    count: u32

    #[Serialization.TagBinUnknownFields]
    unknown: Array!{Serialization.UnknownField}
}

#[Serialization.TagBinTypeId("a6b7c8d9-eafb-1c2d-3e4f-5061728394a5")]
#[Serialization.Version(1)]
struct TagBin2TypedPlannedSidecar
{
    #[Serialization.TagBinFieldId(3)]
    text: String

    #[Serialization.TagBinUnknownFields]
    unknown: Array!{Serialization.UnknownField}
}

#[Serialization.TagBinTypeId("a5b6c7d8-e9fa-0b1c-2d3e-4f5061728394")]
struct TagBin2TypedBorrowedString
{
    #[Serialization.TagBinFieldId(1)]
    text: string = ""

    #[Serialization.TagBinUnknownFields]
    unknown: Array!{Serialization.UnknownField}
}

#[Serialization.TagBinTypeId("b6c7d8e9-fa0b-1c2d-3e4f-5061728394a5")]
struct TagBin2TypedEnumRecord
{
    #[Serialization.TagBinFieldId(1)]
    mode: TagBin2TypedMode
}

#[Serialization.TagBinTypeId("c7d8e9fa-0b1c-2d3e-4f50-61728394a5b6")]
struct TagBin2TypedRuneRecord
{
    #[Serialization.TagBinFieldId(1)]
    value: rune
}

#[Serialization.TagBinTypeId("d8e9fa0b-1c2d-3e4f-5061-728394a5b6c7")]
struct TagBin2TypedBorrowedStringArray
{
    #[Serialization.TagBinFieldId(1)]
    values: Array!{string}
}

#[Serialization.TagBinTypeId("e9fa0b1c-2d3e-4f50-6172-8394a5b6c7d8")]
struct TagBin2TypedCoreStringArray
{
    #[Serialization.TagBinFieldId(1)]
    values: Array!{Core.String}
}

#[Serialization.TagBinTypeId("fa0b1c2d-3e4f-5061-7283-94a5b6c7d8e9")]
struct TagBin2TypedLargeBlob
{
    #[Serialization.TagBinFieldId(1)]
    bytes: Array!{u8}
}

#[Serialization.TagBinTypeId("0b1c2d3e-4f50-6172-8394-a5b6c7d8e9fa")]
struct TagBin2TypedCompressedChild
{
    #[Serialization.TagBinFieldId(1)]
    count: u32
}

#[Serialization.TagBinTypeId("1c2d3e4f-5061-7283-94a5-b6c7d8e9fa0b")]
struct TagBin2TypedCompressedRoot
{
    #[Serialization.TagBinFieldId(1)]
    #[Serialization.Compress]
    child: TagBin2TypedCompressedChild
}

#[Serialization.TagBinTypeId("2d3e4f50-6172-8394-a5b6-c7d8e9fa0b1c")]
struct TagBin2TypedNullableString
{
    #[Serialization.TagBinFieldId(1)]
    value: maybe string = null

    #[Serialization.TagBinUnknownFields]
    unknown: Array!{Serialization.UnknownField}
}

#[Serialization.Compress]
#[Serialization.TagBinTypeId("3e4f5061-7283-94a5-b6c7-d8e9fa0b1c2d")]
struct TagBin2TypedCompressedRootType
{
    #[Serialization.TagBinFieldId(1)]
    count: u32
}

#test
{
    let rootId   = expect Serialization.validateTagBin2Schema(#typeof(TagBin2SchemaValidRoot))
    let nestedId = expect Serialization.validateTagBin2Schema(#typeof(TagBin2SchemaValidNested))
    Swag.require(rootId == expect Guid128.parse("10213243-5465-7687-98a9-bacbdcedfe0f"))
    Swag.require(nestedId == expect Guid128.parse("00112233-4455-6677-8899-aabbccddeeff"))

    let types = [#typeof(TagBin2SchemaValidRoot), #typeof(TagBin2SchemaValidNested)]
    expect Serialization.validateTagBin2TypeSet(types)
}

#test
{
    let source = TagBin2TypedRuneRecord{value: cast(rune, 0x1F642_u32)}
    let bytes  = expect Serialization.TagBin2.encodeTyped(ref source, #typeof(TagBin2TypedRuneRecord))
    var decoded: TagBin2TypedRuneRecord
    expect Serialization.TagBin2.decodeTyped(bytes.toSlice(), ref decoded, #typeof(TagBin2TypedRuneRecord))
    Swag.require(decoded.value == source.value)

    var invalid = TagBin2TypedRuneRecord{value: cast #bit (rune, 0xD800_u32)}
    var error: Swag.Error
    discard catch Serialization.TagBin2.encodeTyped(ref invalid, #typeof(TagBin2TypedRuneRecord)) into error
    Swag.require(error.value() is Errors.SerializationError)

    let typeId      = expect Guid128.parse("c7d8e9fa-0b1c-2d3e-4f50-61728394a5b6")
    var invalidWire = expect Serialization.Value.record(typeId, 0)
    expect invalidWire.addField(1, Serialization.Value.fromU64(0xD800))
    let invalidBytes = expect Serialization.TagBin2.encode(ref invalidWire)
    discard catch Serialization.TagBin2.decodeTyped(invalidBytes.toSlice(), ref decoded, #typeof(TagBin2TypedRuneRecord)) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    // Unknown fields arrive in arbitrary application order. The writer emits their IDs
    // canonically, with bounded O(n log n) sorting rather than insertion-sort behavior.
    var source = TagBin2TypedOldReader{count: 8}
    for index in 2048
    {
        var unknown: Serialization.UnknownField
        unknown.id    = cast(u32, 2049 - index)
        unknown.value = Serialization.Value.fromU64(index)
        source.unknown.add(#move unknown)
    }

    let bytes = expect Serialization.TagBin2.encodeTyped(ref source, #typeof(TagBin2TypedOldReader))
    var decoded: TagBin2TypedOldReader
    expect Serialization.TagBin2.decodeTyped(bytes.toSlice(), ref decoded, #typeof(TagBin2TypedOldReader))
    Swag.require(decoded.unknown.count == 2048)
    Swag.require(decoded.unknown[0].id == 2 and decoded.unknown[2047].id == 2049)
}

#test
{
    var source = TagBin2TypedPlannedSidecar{text: String.from("planned field")}
    var before: Serialization.UnknownField
    before.id    = 2
    before.value = Serialization.Value.fromU64(21)
    source.unknown.add(#move before)
    var after: Serialization.UnknownField
    after.id    = 5
    after.value = Serialization.Value.fromU64(55)
    source.unknown.add(#move after)

    let bytes = expect Serialization.TagBin2.encodeTyped(ref source,
                                                         #typeof(TagBin2TypedPlannedSidecar))
    var directBuffer:  ConcatBuffer
    var directEncoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    expect directEncoder.writeAll(ref directBuffer, source)
    directBuffer.makeLinear()
    Swag.require(Slice.equals(bytes.toSlice(), unwrap directBuffer.toSlice()),
                 "planned text fields must keep unknown sidecars in canonical ID order")

    var decoded: TagBin2TypedPlannedSidecar
    expect Serialization.TagBin2.decodeTyped(bytes.toSlice(), ref decoded, #typeof(TagBin2TypedPlannedSidecar))
    Swag.require(decoded.text == source.text and
                 decoded.unknown.count == 2 and
                 decoded.unknown[0].id == 2 and
                 decoded.unknown[1].id == 5,
                 "planned field encoding must retain unknown fields before and after the known field")
    let reencoded = expect Serialization.TagBin2.encodeTyped(ref decoded,
                                                             #typeof(TagBin2TypedPlannedSidecar))
    Swag.require(Slice.equals(bytes.toSlice(), reencoded.toSlice()),
                 "planned sidecar relay must preserve canonical bytes")

    var collision = TagBin2TypedPlannedSidecar{text: String.from("collision")}
    var duplicate: Serialization.UnknownField
    duplicate.id    = 3
    duplicate.value = Serialization.Value.fromU64(33)
    collision.unknown.add(#move duplicate)
    var error: Swag.Error
    discard catch Serialization.TagBin2.encodeTyped(ref collision,
                                                    #typeof(TagBin2TypedPlannedSidecar)) into error
    Swag.require(error.value() is Errors.SerializationError and
                 Utf8.contains(Errors.message(error.value()), "collides"),
                 "planned fields must preserve unknown-field collision diagnostics")
}

#test
{
    var bytes: Array!{u8}
    bytes.resize(Serialization.TagBin2.MaxValueBytes + 1)
    let source = TagBin2TypedLargeBlob{bytes: bytes}
    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    var error:   Swag.Error
    discard catch encoder.writeAll(ref output, source) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let source = TagBin2TypedCompressedRoot{child: TagBin2TypedCompressedChild{count: 7}}
    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    var error:   Swag.Error
    discard catch encoder.writeAll(ref output, source) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
    Swag.require(Utf8.contains(Errors.message(error.value()), "compression is not implemented"))
}

#test
{
    let source = TagBin2TypedCompressedRootType{count: 7}
    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    var error:   Swag.Error
    discard catch encoder.writeAll(ref output, source) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

#test
{
    let source = TagBin2TypedNullableString{value: "present"}
    let typedPresentBytes = expect Serialization.TagBin2.encodeTyped(ref source, #typeof(TagBin2TypedNullableString))
    var typedDestination  = TagBin2TypedNullableString{value: null}
    expect Serialization.TagBin2.decodeTyped(typedPresentBytes.toSlice(), ref typedDestination, #typeof(TagBin2TypedNullableString))
    Swag.require(typedDestination.value == "present" and
                 typedDestination.unknown.count == 1 and
                 typedDestination.unknown[0].ownsStringView)

    let typedAbsent      = TagBin2TypedNullableString{value: null}
    let typedAbsentBytes = expect Serialization.TagBin2.encodeTyped(ref typedAbsent, #typeof(TagBin2TypedNullableString))
    expect Serialization.TagBin2.decodeTyped(typedAbsentBytes.toSlice(), ref typedDestination, #typeof(TagBin2TypedNullableString))
    Swag.require(typedDestination.value == null and typedDestination.unknown.isEmpty())

    var presentBytes: ConcatBuffer
    var encoder:      Serialization.Encoder!{Serialization.Write.TagBin2}
    expect encoder.writeAll(ref presentBytes, source)

    var destination = TagBin2TypedNullableString{value: null}
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let reader:  Serialization.IDecoder = ref decoder
    expect reader.start(unwrap presentBytes.toSlice())
    expect reader.read(ref destination, #typeof(TagBin2TypedNullableString))
    expect reader.end()
    Swag.require(destination.value == "present" and destination.unknown.count == 1)

    let absent = TagBin2TypedNullableString{value: null}
    var absentBytes:   ConcatBuffer
    var absentEncoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    expect absentEncoder.writeAll(ref absentBytes, absent)
    expect reader.start(unwrap absentBytes.toSlice())
    expect reader.read(ref destination, #typeof(TagBin2TypedNullableString))
    expect reader.end()
    Swag.require(destination.value == null and destination.unknown.isEmpty())
}

#test
{
    var values: Array!{string}
    values.add(["borrowed"])
    let source = TagBin2TypedBorrowedStringArray{values: values}
    var error: Swag.Error
    discard catch Serialization.TagBin2.encodeTyped(ref source, #typeof(TagBin2TypedBorrowedStringArray)) into error
    Swag.require(error.value() is Errors.SerializationError)
    Swag.require(Utf8.contains(Errors.message(error.value()), "borrowed string arrays are unsupported"))

    var bytes:   ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    discard catch encoder.writeAll(ref bytes, source) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
    Swag.require(Utf8.contains(Errors.message(error.value()), "borrowed string arrays are unsupported"))
}

#test
{
    // Both legacy arrays and packed text arrays must reject borrowed string elements
    // before allocation: one owner per field cannot safely back several array items.
    const Kind9  = [9_u8, 11, 1, 7, 8, 0x62, 0x6F, 0x72, 0x72, 0x6F, 0x77, 0x65, 0x64]
    const Kind14 = [14_u8, 11, 5, 1, 8, 0x62, 0x6F, 0x72, 0x72, 0x6F, 0x77, 0x65, 0x64]
    let typeId = expect Guid128.parse("d8e9fa0b-1c2d-3e4f-5061-728394a5b6c7")
    for node in [Kind9, Kind14]
    {
        var body: Array!{u8}
        body.add([1_u8, 1, cast(u8, node.count)])
        body.add(node)
        let document = tagBin2SchemaDocument(typeId, 0, body.toSlice())
        var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
        var error:   Swag.Error
        discard catch decoder.readAll!{TagBin2TypedBorrowedStringArray}(document.toSlice()) into error
        Swag.require(error.value() is Errors.UnsupportedFormatError)
        Swag.require(Utf8.contains(Errors.message(error.value()), "borrowed string arrays are unsupported"))
    }
}

#test
{
    var values: Array!{Core.String}
    values.add([String.from("one"), String.from("two")])
    let source = TagBin2TypedCoreStringArray{values: values}
    var bytes:   ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    expect encoder.writeAll(ref bytes, source)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let decoded = expect decoder.readAll!{TagBin2TypedCoreStringArray}(unwrap bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.values.count == 2)
    Swag.require(decoded.values[0] == values[0] and decoded.values[1] == values[1])
}

#test
{
    var values: Array!{u32}
    values.add(0)
    values.add(42)
    values.add(0xFFFF_FFFF)
    var raw: Array!{u8}
    raw.add([0_u8, 0x7F, 0x80, 0xFF])
    var fixedRaw: [4]u8
    fixedRaw[0] = 0
    fixedRaw[1] = 0x7F
    fixedRaw[2] = 0x80
    fixedRaw[3] = 0xFF
    let source = TagBin2TypedRoot{
        count: -1234567890123,
        title: String.from("TagBin2 typed ✓"),
        values: values,
        nested: TagBin2TypedNested{name: String.from("inner"), score: -27},
        raw: raw,
        fixedRaw: fixedRaw}

    let bytes  = expect Serialization.TagBin2.encodeTyped(ref source, #typeof(TagBin2TypedRoot))
    var target = TagBin2TypedRoot{title: String.from("default"), nested: {name: String.from("old"), score: 0}}
    expect Serialization.TagBin2.decodeTyped(bytes.toSlice(), ref target, #typeof(TagBin2TypedRoot))
    Swag.require(target.count == source.count)
    Swag.require(target.title == source.title)
    Swag.require(target.values.count == 3)
    Swag.require(target.values[0] == 0 and target.values[1] == 42 and target.values[2] == 0xFFFF_FFFF)
    Swag.require(target.nested.name == source.nested.name and target.nested.score == -27)
    Swag.require(Slice.equals(target.raw.toSlice(), [0_u8, 0x7F, 0x80, 0xFF]))
    Swag.require(Slice.equals(target.fixedRaw, [0_u8, 0x7F, 0x80, 0xFF]))
    let generic = expect Serialization.TagBin2.decode(bytes.toSlice())
    Swag.require((unwrap generic.findField(12)).valueKind() == .Bytes)
    Swag.require((unwrap generic.findField(13)).valueKind() == .Bytes)
}

#test
{
    var values: Array!{u32}
    values.add(0)
    values.add(42)
    var raw: Array!{u8}
    raw.add([0_u8, 0x7F, 0x80, 0xFF])
    var fixedRaw: [4]u8 = [0_u8, 0x7F, 0x80, 0xFF]
    let source = TagBin2TypedRoot{
        count: -1234567890123,
        title: String.from("TagBin2 direct writer ✓"),
        values: values,
        nested: TagBin2TypedNested{name: String.from("inner"), score: -27},
        raw: raw,
        fixedRaw: fixedRaw}

    let expected = expect Serialization.TagBin2.encodeTyped(ref source, #typeof(TagBin2TypedRoot))
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    expect encoder.writeAll(ref buffer, source)
    Swag.require(Slice.equals(buffer.toSlice(), expected.toSlice()))

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let decoded = expect decoder.readAll!{TagBin2TypedRoot}(unwrap buffer.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.count == source.count and decoded.title == source.title)
    Swag.require(decoded.values.count == source.values.count and decoded.values[1] == source.values[1])
    Swag.require(decoded.nested.name == source.nested.name and decoded.nested.score == source.nested.score)
    Swag.require(Slice.equals(decoded.raw.toSlice(), source.raw.toSlice()))
    Swag.require(Slice.equals(decoded.fixedRaw, source.fixedRaw))
}

#test
{
    let source = TagBin2TypedEnumRecord{mode: .Fast}
    let bytes  = expect Serialization.TagBin2.encodeTyped(ref source, #typeof(TagBin2TypedEnumRecord))
    var decoded: TagBin2TypedEnumRecord
    expect Serialization.TagBin2.decodeTyped(bytes.toSlice(), ref decoded, #typeof(TagBin2TypedEnumRecord))
    Swag.require(decoded.mode == .Fast)

    let typeId  = expect Guid128.parse("b6c7d8e9-fa0b-1c2d-3e4f-5061728394a5")
    var invalid = expect Serialization.Value.record(typeId, 0)
    expect invalid.addField(1, Serialization.Value.fromU64(255))
    let invalidBytes = expect Serialization.TagBin2.encode(ref invalid)
    var error: Swag.Error
    discard catch Serialization.TagBin2.decodeTyped(invalidBytes.toSlice(), ref decoded, #typeof(TagBin2TypedEnumRecord)) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let future      = TagBin2TypedFutureRecord{count: 8, futureText: String.from("kept across edit")}
    let futureBytes = expect Serialization.TagBin2.encodeTyped(ref future, #typeof(TagBin2TypedFutureRecord))
    var old         = TagBin2TypedOldReader{}
    expect Serialization.TagBin2.decodeTyped(futureBytes.toSlice(), ref old, #typeof(TagBin2TypedOldReader))
    Swag.require(old.count == 8 and old.unknown.count == 1)
    Swag.require(old.unknown[0].id == 8)
    old.count = 55

    let editedBytes = expect Serialization.TagBin2.encodeTyped(ref old, #typeof(TagBin2TypedOldReader))
    var current     = TagBin2TypedFutureRecord{}
    expect Serialization.TagBin2.decodeTyped(editedBytes.toSlice(), ref current, #typeof(TagBin2TypedFutureRecord))
    Swag.require(current.count == 55 and current.futureText == future.futureText)
}

#test
{
    let future = TagBin2TypedFutureRecord{count: 27, futureText: String.from("future schema")}
    let old    = TagBin2TypedOldReader{count: 13}

    var futureBytes: ConcatBuffer
    var oldBytes:    ConcatBuffer
    var encoder:     Serialization.Encoder!{Serialization.Write.TagBin2}
    expect encoder.writeAll(ref futureBytes, future)
    expect encoder.writeAll(ref oldBytes, old)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let decodedFuture = expect decoder.readAll!{TagBin2TypedFutureRecord}(unwrap futureBytes.toSlice())
    defer Memory.delete(decodedFuture)
    let decodedOld = expect decoder.readAll!{TagBin2TypedOldReader}(unwrap oldBytes.toSlice())
    defer Memory.delete(decodedOld)

    Swag.require(decodedFuture.count == future.count and decodedFuture.futureText == future.futureText)
    Swag.require(decodedOld.count == old.count and decodedOld.unknown.isEmpty())
}

#test
{
    let source      = TagBin2TypedFutureRecord{count: 41, futureText: String.from("out of order")}
    let bytes       = expect Serialization.TagBin2.encodeTyped(ref source, #typeof(TagBin2TypedFutureRecord))
    let type        = assume cast(*const Swag.TypeInfoStruct, #typeof(TagBin2TypedFutureRecord))
    var destination = TagBin2TypedFutureRecord{}
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let backend     = ref decoder.serializer

    expect backend.startRead(bytes.toSlice())
    expect backend.setExpectedRootType(#typeof(TagBin2TypedFutureRecord))
    expect backend.beginRoot()
    expect backend.beginValue()
    Swag.require(not expect backend.beginStruct(type, cast([*]u8, ref destination)))

    Swag.require(expect backend.beginElementId(8))
    expect backend.beginValue()
    destination.futureText = expect backend.readNative!{String}()
    expect backend.endValue()
    expect backend.endElementId()

    Swag.require(expect backend.beginElementId(1))
    expect backend.beginValue()
    destination.count = expect backend.readNative!{u32}()
    expect backend.endValue()
    expect backend.endElementId()

    expect backend.finishStruct()
    expect backend.endStruct()
    expect backend.endValue()
    expect backend.endRoot()
    Swag.require(destination.count == source.count and destination.futureText == source.futureText)
}

#test
{
    // Unknown homogeneous kind-9 arrays retain their original bytes after a typed edit.
    let legacyArray = [9_u8, 4, 1, 3, 1, 2]
    var body: Array!{u8}
    body.add([2_u8, 1, 3, 4, 1, 8, 8, cast(u8, legacyArray.count)])
    body.add(legacyArray)
    let rootTypeId = expect Guid128.parse("94a5b6c7-d8e9-fa0b-1c2d-3e4f50617283")
    let document   = tagBin2SchemaDocument(rootTypeId, 2, body.toSlice())

    var decoded: TagBin2TypedOldReader
    expect Serialization.TagBin2.decodeTyped(document.toSlice(), ref decoded, #typeof(TagBin2TypedOldReader))
    Swag.require(decoded.unknown.count == 1 and decoded.unknown[0].id == 8)
    decoded.count = 55
    let rewritten = expect Serialization.TagBin2.encodeTyped(ref decoded, #typeof(TagBin2TypedOldReader))
    Swag.require(Slice.equals(rewritten.toSlice()[56 until 62], legacyArray))

    var directDecoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let direct = expect directDecoder.readAll!{TagBin2TypedOldReader}(document.toSlice())
    defer Memory.delete(direct)
    direct.count = 56
    var directBuffer:  ConcatBuffer
    var directEncoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    expect directEncoder.writeAll(ref directBuffer, deref direct)
    let directBytes = unwrap directBuffer.toSlice()
    Swag.require(Slice.equals(directBytes[56 until 62], legacyArray))
}

#test
{
    // A compatible future minor version preserves the direct reader's root schema
    // validation and record decoding behavior.
    let source = TagBin2TypedFutureRecord{count: 19, futureText: String.from("minor")}
    var bytes  = expect Serialization.TagBin2.encodeTyped(ref source, #typeof(TagBin2TypedFutureRecord))
    bytes[10] = 1

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let decoded = expect decoder.readAll!{TagBin2TypedFutureRecord}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.count == 19 and decoded.futureText == "minor")
}

#test
{
    // The direct reader rejects unconsumed bytes in a packed varint array payload.
    let rootTypeId = expect Guid128.parse("728394a5-b6c7-d8e9-fa0b-1c2d3e4f5061")
    let malformed  = tagBin2SchemaDocument(rootTypeId, 2, [1_u8, 5, 6, 14, 4, 2, 1, 1, 0])
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    var error:   Swag.Error
    discard catch decoder.readAll!{TagBin2TypedRoot}(malformed.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let future = TagBin2TypedFutureRecord{count: 8, futureText: String.from("kept by direct backend")}
    var futureBytes:   ConcatBuffer
    var futureEncoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    expect futureEncoder.writeAll(ref futureBytes, future)

    var oldDecoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let old = expect oldDecoder.readAll!{TagBin2TypedOldReader}(unwrap futureBytes.toSlice())
    defer Memory.delete(old)
    Swag.require(old.count == 8 and old.unknown.count == 1 and old.unknown[0].id == 8)
    old.count = 55

    var editedBytes: ConcatBuffer
    var oldEncoder:  Serialization.Encoder!{Serialization.Write.TagBin2}
    expect oldEncoder.writeAll(ref editedBytes, deref old)

    var currentDecoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let current = expect currentDecoder.readAll!{TagBin2TypedFutureRecord}(unwrap editedBytes.toSlice())
    defer Memory.delete(current)
    Swag.require(current.count == 55 and current.futureText == future.futureText)
}

#test
{
    let source      = TagBin2TypedBorrowedString{text: "borrowed but copied"}
    let bytes       = expect Serialization.TagBin2.encodeTyped(ref source, #typeof(TagBin2TypedBorrowedString))
    var destination = TagBin2TypedBorrowedString{text: "default"}
    for 5
    {
        expect Serialization.TagBin2.decodeTyped(bytes.toSlice(), ref destination, #typeof(TagBin2TypedBorrowedString))
    }

    Swag.require(destination.text == source.text)
    Swag.require(destination.unknown.count == 1 and destination.unknown[0].ownsStringView)
}

#test
{
    let source = TagBin2TypedBorrowedString{text: "direct borrowed owner ✓"}
    var bytes:   ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    expect encoder.writeAll(ref bytes, source)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let decoded = expect decoder.readAll!{TagBin2TypedBorrowedString}(unwrap bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.text == source.text)
    Swag.require(decoded.unknown.count == 1 and decoded.unknown[0].ownsStringView)

    var edited:        ConcatBuffer
    var editedEncoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    expect editedEncoder.writeAll(ref edited, deref decoded)
    var reopenedDecoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let reopened = expect reopenedDecoder.readAll!{TagBin2TypedBorrowedString}(unwrap edited.toSlice())
    defer Memory.delete(reopened)
    Swag.require(reopened.text == source.text)
}

#test
{
    let source      = TagBin2TypedBorrowedString{text: "replace the old borrowed owner"}
    let bytes       = expect Serialization.TagBin2.encodeTyped(ref source, #typeof(TagBin2TypedBorrowedString))
    var destination = TagBin2TypedBorrowedString{text: "initial"}
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let reader:  Serialization.IDecoder = ref decoder
    for 5
    {
        expect reader.start(bytes.toSlice())
        expect reader.read(ref destination, #typeof(TagBin2TypedBorrowedString))
        expect reader.end()
        Swag.require(destination.text == source.text)
        Swag.require(destination.unknown.count == 1 and destination.unknown[0].ownsStringView)
    }
}

#test
{
    let valid = TagBin2TypedRuneRecord{value: cast(rune, 0x1F642_u32)}
    var validBytes: ConcatBuffer
    var encoder:    Serialization.Encoder!{Serialization.Write.TagBin2}
    expect encoder.writeAll(ref validBytes, valid)
    var decoded: Serialization.Decoder!{Serialization.Read.TagBin2}
    let roundtrip = expect decoded.readAll!{TagBin2TypedRuneRecord}(unwrap validBytes.toSlice())
    defer Memory.delete(roundtrip)
    Swag.require(roundtrip.value == valid.value)

    let invalid = TagBin2TypedRuneRecord{value: cast #bit (rune, 0xD800_u32)}
    var invalidOutput:  ConcatBuffer
    var invalidEncoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    var error:          Swag.Error
    discard catch invalidEncoder.writeAll(ref invalidOutput, invalid) into error
    Swag.require(error.value() is Errors.SerializationError)

    let typeId      = expect Guid128.parse("c7d8e9fa-0b1c-2d3e-4f50-61728394a5b6")
    var invalidWire = expect Serialization.Value.record(typeId, 0)
    expect invalidWire.addField(1, Serialization.Value.fromU64(0xD800))
    let malformed = expect Serialization.TagBin2.encode(ref invalidWire)
    var invalidDecoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    discard catch invalidDecoder.readAll!{TagBin2TypedRuneRecord}(malformed.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let source = TagBin2TypedRuneRecord{value: cast(rune, 0x1F642_u32)}
    var bytes:   ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    expect encoder.writeAll(ref bytes, source)
    var trailing: Array!{u8}
    trailing.add(bytes.toSlice())
    trailing.add(0xAA)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    var error:   Swag.Error
    discard catch decoder.readAll!{TagBin2TypedRuneRecord}(trailing.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let newer = TagBin2TypedNewShape{count: 19, displayName: String.from("renamed by stable ID"), enabled: true}
    let bytes = expect Serialization.TagBin2.encodeTyped(ref newer, #typeof(TagBin2TypedNewShape))
    var older = TagBin2TypedOldShape{name: String.from("default")}
    expect Serialization.TagBin2.decodeTyped(bytes.toSlice(), ref older, #typeof(TagBin2TypedOldShape))
    Swag.require(older.count == newer.count)
    Swag.require(older.name == newer.displayName)

    let oldBytes = expect Serialization.TagBin2.encodeTyped(ref older, #typeof(TagBin2TypedOldShape))
    var newShape = TagBin2TypedNewShape{enabled: true}
    expect Serialization.TagBin2.decodeTyped(oldBytes.toSlice(), ref newShape, #typeof(TagBin2TypedNewShape))
    Swag.require(newShape.count == older.count and newShape.displayName == older.name)

    // Missing fields retain caller defaults; future fields from the new shape were skipped above.
    Swag.require(newShape.enabled)
}

#test
{
    var error: Swag.Error
    discard catch Serialization.validateTagBin2Schema(#typeof(TagBin2SchemaMissingTypeId)) into error
    Swag.require(error.value() is Errors.SerializationError)

    error = {}
    discard catch Serialization.validateTagBin2Schema(#typeof(TagBin2SchemaInvalidTypeId)) into error
    Swag.require(error.value() is Errors.SerializationError)

    error = {}
    discard catch Serialization.validateTagBin2Schema(#typeof(TagBin2SchemaZeroTypeId)) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    var error: Swag.Error
    discard catch Serialization.validateTagBin2Schema(#typeof(TagBin2SchemaMissingFieldId)) into error
    Swag.require(error.value() is Errors.SerializationError)

    error = {}
    discard catch Serialization.validateTagBin2Schema(#typeof(TagBin2SchemaZeroFieldId)) into error
    Swag.require(error.value() is Errors.SerializationError)

    error = {}
    discard catch Serialization.validateTagBin2Schema(#typeof(TagBin2SchemaDuplicateFieldIds)) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let duplicateTypes = [#typeof(TagBin2SchemaDuplicateTypeA), #typeof(TagBin2SchemaDuplicateTypeB)]
    var error: Swag.Error
    discard catch Serialization.validateTagBin2TypeSet(duplicateTypes) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let atLimit = TagBin2DepthNode127{}
    var bytes:   ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    expect encoder.writeAll(ref bytes, atLimit)
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    let decoded = expect decoder.readAll!{TagBin2DepthNode127}(unwrap bytes.toSlice())
    defer Memory.delete(decoded)

    let overLimit = TagBin2DepthNode128{}
    var rejected:        ConcatBuffer
    var rejectedEncoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    var error:           Swag.Error
    discard catch rejectedEncoder.writeAll(ref rejected, overLimit) into error
    Swag.require(error.value() is Errors.SerializationError)

    // Embed the maximum-depth Node127 value in one additional record so the reader
    // receives a valid checksum and framing but a value at depth 129.
    let generic     = expect Serialization.TagBin2.decode(unwrap bytes.toSlice())
    let nestedValue = Serialization.TagBin2.encodeValueBytes(ref generic)
    Swag.require(not nestedValue.isEmpty())
    var rootPayload: Array!{u8}

    func appendTestVarint(output: *Array!{u8}, value: u64)
    {
        var current = value
        while current >= 0x80
        {
            output.add(cast(u8, (current & 0x7F) | 0x80))
            current >>= 7
        }

        output.add(cast(u8, current))
    }

    appendTestVarint(ref rootPayload, 1)
    appendTestVarint(ref rootPayload, 1)
    appendTestVarint(ref rootPayload, nestedValue.count)
    rootPayload.add(nestedValue.toSlice())

    let rootTypeId = expect Guid128.parse("00000000-0000-0000-0000-000000000080")
    var tooDeep: Array!{u8}
    tooDeep.add("SWAGTB2\0")
    var stream = ByteStream.openWrite(ref tooDeep)
    stream.setPosition(tooDeep.count)
    stream.writeLittleEndian(2_u16)
    stream.writeLittleEndian(0_u16)
    stream.writeLittleEndian(0_u32)
    tooDeep.add(rootTypeId.bytes)
    stream = ByteStream.openWrite(ref tooDeep)
    stream.setPosition(tooDeep.count)
    stream.writeLittleEndian(0_u32)
    stream.writeLittleEndian(rootPayload.count)
    stream.writeLittleEndian(Hash.crc32c(rootPayload.toSlice()))
    tooDeep.add(rootPayload.toSlice())
    var deepDecoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    discard catch deepDecoder.readAll!{TagBin2DepthNode128}(tooDeep.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    var unknown = Serialization.Value.array()
    expect unknown.appendMove(Serialization.Value.fromU64(7))
    var encodeNodes = 1_u64
    let overBudget  = Serialization.TagBin2.encodeValueBytesWithBudget(ref unknown, ref encodeNodes, 0, 2)
    Swag.require(overBudget.isEmpty())

    let raw         = Serialization.TagBin2.encodeValueBytes(ref unknown)
    var decodeNodes = 1_u64
    var error: Swag.Error
    discard catch Serialization.TagBin2.decodeValueBytesWithBudget(raw.toSlice(), ref decodeNodes, 0, 2) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    var allocationBytes = 0_u64
    expect Serialization.TagBin2.chargeDecodedAllocationBudget(ref allocationBytes, 31, 126)
    Swag.require(allocationBytes == 126)

    var error: Swag.Error
    discard catch Serialization.TagBin2.chargeDecodedAllocationBudget(ref allocationBytes, 0, 189) into error
    Swag.require(error.value() is Errors.SerializationError)

    var nodeCount = 0_u64
    allocationBytes = 0
    var value = Serialization.Value.fromBytes([0x2A_u8])
    let wire  = Serialization.TagBin2.encodeValueBytes(ref value)
    let first = expect Serialization.TagBin2.decodeValueBytesWithSharedBudget(wire.toSlice(), ref nodeCount, ref allocationBytes, 0, Serialization.TagBin2.MaxNodes, 131)
    discard first
    Swag.require(allocationBytes > 0)
    discard catch Serialization.TagBin2.decodeValueBytesWithSharedBudget(wire.toSlice(), ref nodeCount, ref allocationBytes, 0, Serialization.TagBin2.MaxNodes, 131) into error
    Swag.require(error.value() is Errors.SerializationError)
}
