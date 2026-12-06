#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core.Errors

func tagBinSchemaDocument(typeId: Guid128, version: u32, payload: [..] const u8)->Array!{u8}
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
struct TagBinDepthNode0
{
    #[Serialization.TagBinFieldId(1)]
    value: u8 = 0
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000001")]
struct TagBinDepthNode1
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode0 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000002")]
struct TagBinDepthNode2
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode1 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000003")]
struct TagBinDepthNode3
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode2 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000004")]
struct TagBinDepthNode4
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode3 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000005")]
struct TagBinDepthNode5
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode4 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000006")]
struct TagBinDepthNode6
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode5 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000007")]
struct TagBinDepthNode7
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode6 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000008")]
struct TagBinDepthNode8
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode7 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000009")]
struct TagBinDepthNode9
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode8 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000a")]
struct TagBinDepthNode10
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode9 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000b")]
struct TagBinDepthNode11
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode10 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000c")]
struct TagBinDepthNode12
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode11 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000d")]
struct TagBinDepthNode13
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode12 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000e")]
struct TagBinDepthNode14
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode13 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000000f")]
struct TagBinDepthNode15
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode14 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000010")]
struct TagBinDepthNode16
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode15 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000011")]
struct TagBinDepthNode17
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode16 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000012")]
struct TagBinDepthNode18
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode17 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000013")]
struct TagBinDepthNode19
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode18 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000014")]
struct TagBinDepthNode20
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode19 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000015")]
struct TagBinDepthNode21
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode20 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000016")]
struct TagBinDepthNode22
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode21 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000017")]
struct TagBinDepthNode23
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode22 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000018")]
struct TagBinDepthNode24
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode23 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000019")]
struct TagBinDepthNode25
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode24 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001a")]
struct TagBinDepthNode26
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode25 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001b")]
struct TagBinDepthNode27
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode26 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001c")]
struct TagBinDepthNode28
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode27 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001d")]
struct TagBinDepthNode29
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode28 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001e")]
struct TagBinDepthNode30
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode29 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000001f")]
struct TagBinDepthNode31
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode30 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000020")]
struct TagBinDepthNode32
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode31 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000021")]
struct TagBinDepthNode33
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode32 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000022")]
struct TagBinDepthNode34
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode33 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000023")]
struct TagBinDepthNode35
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode34 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000024")]
struct TagBinDepthNode36
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode35 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000025")]
struct TagBinDepthNode37
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode36 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000026")]
struct TagBinDepthNode38
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode37 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000027")]
struct TagBinDepthNode39
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode38 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000028")]
struct TagBinDepthNode40
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode39 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000029")]
struct TagBinDepthNode41
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode40 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002a")]
struct TagBinDepthNode42
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode41 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002b")]
struct TagBinDepthNode43
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode42 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002c")]
struct TagBinDepthNode44
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode43 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002d")]
struct TagBinDepthNode45
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode44 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002e")]
struct TagBinDepthNode46
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode45 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000002f")]
struct TagBinDepthNode47
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode46 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000030")]
struct TagBinDepthNode48
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode47 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000031")]
struct TagBinDepthNode49
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode48 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000032")]
struct TagBinDepthNode50
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode49 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000033")]
struct TagBinDepthNode51
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode50 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000034")]
struct TagBinDepthNode52
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode51 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000035")]
struct TagBinDepthNode53
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode52 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000036")]
struct TagBinDepthNode54
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode53 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000037")]
struct TagBinDepthNode55
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode54 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000038")]
struct TagBinDepthNode56
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode55 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000039")]
struct TagBinDepthNode57
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode56 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003a")]
struct TagBinDepthNode58
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode57 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003b")]
struct TagBinDepthNode59
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode58 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003c")]
struct TagBinDepthNode60
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode59 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003d")]
struct TagBinDepthNode61
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode60 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003e")]
struct TagBinDepthNode62
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode61 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000003f")]
struct TagBinDepthNode63
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode62 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000040")]
struct TagBinDepthNode64
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode63 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000041")]
struct TagBinDepthNode65
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode64 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000042")]
struct TagBinDepthNode66
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode65 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000043")]
struct TagBinDepthNode67
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode66 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000044")]
struct TagBinDepthNode68
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode67 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000045")]
struct TagBinDepthNode69
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode68 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000046")]
struct TagBinDepthNode70
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode69 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000047")]
struct TagBinDepthNode71
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode70 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000048")]
struct TagBinDepthNode72
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode71 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000049")]
struct TagBinDepthNode73
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode72 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004a")]
struct TagBinDepthNode74
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode73 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004b")]
struct TagBinDepthNode75
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode74 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004c")]
struct TagBinDepthNode76
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode75 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004d")]
struct TagBinDepthNode77
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode76 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004e")]
struct TagBinDepthNode78
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode77 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000004f")]
struct TagBinDepthNode79
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode78 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000050")]
struct TagBinDepthNode80
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode79 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000051")]
struct TagBinDepthNode81
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode80 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000052")]
struct TagBinDepthNode82
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode81 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000053")]
struct TagBinDepthNode83
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode82 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000054")]
struct TagBinDepthNode84
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode83 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000055")]
struct TagBinDepthNode85
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode84 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000056")]
struct TagBinDepthNode86
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode85 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000057")]
struct TagBinDepthNode87
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode86 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000058")]
struct TagBinDepthNode88
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode87 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000059")]
struct TagBinDepthNode89
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode88 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005a")]
struct TagBinDepthNode90
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode89 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005b")]
struct TagBinDepthNode91
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode90 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005c")]
struct TagBinDepthNode92
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode91 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005d")]
struct TagBinDepthNode93
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode92 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005e")]
struct TagBinDepthNode94
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode93 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000005f")]
struct TagBinDepthNode95
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode94 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000060")]
struct TagBinDepthNode96
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode95 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000061")]
struct TagBinDepthNode97
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode96 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000062")]
struct TagBinDepthNode98
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode97 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000063")]
struct TagBinDepthNode99
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode98 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000064")]
struct TagBinDepthNode100
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode99 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000065")]
struct TagBinDepthNode101
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode100 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000066")]
struct TagBinDepthNode102
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode101 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000067")]
struct TagBinDepthNode103
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode102 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000068")]
struct TagBinDepthNode104
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode103 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000069")]
struct TagBinDepthNode105
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode104 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006a")]
struct TagBinDepthNode106
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode105 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006b")]
struct TagBinDepthNode107
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode106 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006c")]
struct TagBinDepthNode108
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode107 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006d")]
struct TagBinDepthNode109
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode108 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006e")]
struct TagBinDepthNode110
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode109 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000006f")]
struct TagBinDepthNode111
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode110 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000070")]
struct TagBinDepthNode112
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode111 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000071")]
struct TagBinDepthNode113
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode112 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000072")]
struct TagBinDepthNode114
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode113 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000073")]
struct TagBinDepthNode115
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode114 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000074")]
struct TagBinDepthNode116
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode115 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000075")]
struct TagBinDepthNode117
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode116 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000076")]
struct TagBinDepthNode118
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode117 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000077")]
struct TagBinDepthNode119
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode118 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000078")]
struct TagBinDepthNode120
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode119 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000079")]
struct TagBinDepthNode121
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode120 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007a")]
struct TagBinDepthNode122
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode121 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007b")]
struct TagBinDepthNode123
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode122 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007c")]
struct TagBinDepthNode124
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode123 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007d")]
struct TagBinDepthNode125
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode124 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007e")]
struct TagBinDepthNode126
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode125 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-00000000007f")]
struct TagBinDepthNode127
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode126 = {}
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000080")]
struct TagBinDepthNode128
{
    #[Serialization.TagBinFieldId(1)]
    next: TagBinDepthNode127 = {}
}

#[Serialization.TagBinTypeId("00112233-4455-6677-8899-aabbccddeeff")]
struct TagBinSchemaValidNested
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

#[Serialization.TagBinTypeId("10213243-5465-7687-98a9-bacbdcedfe0f")]
struct TagBinSchemaValidRoot
{
    #[Serialization.TagBinFieldId(10)]
    nested: TagBinSchemaValidNested

    #[Serialization.NoSerialize]
    ignored: u32
}

#[Serialization.TagBinTypeId("20314253-6475-8697-a8b9-cadbecfd0e1f")]
struct TagBinSchemaMissingFieldId
{
    value: u32
}

#[Serialization.TagBinTypeId("30415263-7485-96a7-b8c9-daebfc0d1e2f")]
struct TagBinSchemaZeroFieldId
{
    #[Serialization.TagBinFieldId(0)]
    value: u32
}

#[Serialization.TagBinTypeId("40516273-8495-a6b7-c8d9-eafb0c1d2e3f")]
struct TagBinSchemaDuplicateFieldIds
{
    #[Serialization.TagBinFieldId(3)]
    first: u32

    #[Serialization.TagBinFieldId(3)]
    second: u32
}

#[Serialization.TagBinTypeId("not-a-uuid")]
struct TagBinSchemaInvalidTypeId
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

#[Serialization.TagBinTypeId("00000000-0000-0000-0000-000000000000")]
struct TagBinSchemaZeroTypeId
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

#[Serialization.TagBinTypeId("50617283-94a5-b6c7-d8e9-fa0b1c2d3e4f")]
struct TagBinSchemaDuplicateTypeA
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

#[Serialization.TagBinTypeId("50617283-94a5-b6c7-d8e9-fa0b1c2d3e4f")]
struct TagBinSchemaDuplicateTypeB
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

struct TagBinSchemaMissingTypeId
{
    #[Serialization.TagBinFieldId(1)]
    value: u32
}

#[Serialization.TagBinTypeId("61728394-a5b6-c7d8-e9fa-0b1c2d3e4f50")]
#[Serialization.Version(3)]
struct TagBinTypedNested
{
    #[Serialization.TagBinFieldId(1)]
    name: String

    #[Serialization.TagBinFieldId(4)]
    score: s32
}

enum TagBinTypedMode: u8
{
    Off
    Fast
    Exact
}

#[Serialization.TagBinTypeId("728394a5-b6c7-d8e9-fa0b-1c2d3e4f5061")]
#[Serialization.Version(2)]
struct TagBinTypedRoot
{
    #[Serialization.TagBinFieldId(1)]
    count: s64

    #[Serialization.TagBinFieldId(2)]
    title: String

    #[Serialization.TagBinFieldId(5)]
    values: Array!{u32}

    #[Serialization.TagBinFieldId(9)]
    nested: TagBinTypedNested

    #[Serialization.TagBinFieldId(12)]
    raw: Array!{u8}

    #[Serialization.TagBinFieldId(13)]
    fixedRaw: [4]u8
}

#[Serialization.TagBinTypeId("8394a5b6-c7d8-e9fa-0b1c-2d3e4f506172")]
#[Serialization.Version(1)]
struct TagBinTypedOldShape
{
    #[Serialization.TagBinFieldId(1)]
    count: u32

    #[Serialization.TagBinFieldId(2)]
    name: String
}

#[Serialization.TagBinTypeId("8394a5b6-c7d8-e9fa-0b1c-2d3e4f506172")]
#[Serialization.Version(2)]
struct TagBinTypedNewShape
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
struct TagBinTypedFutureRecord
{
    #[Serialization.TagBinFieldId(1)]
    count: u32

    #[Serialization.TagBinFieldId(8)]
    futureText: String
}

#[Serialization.TagBinTypeId("94a5b6c7-d8e9-fa0b-1c2d-3e4f50617283")]
#[Serialization.Version(1)]
struct TagBinTypedOldReader
{
    #[Serialization.TagBinFieldId(1)]
    count: u32

    #[Serialization.TagBinUnknownFields]
    unknown: Array!{Serialization.UnknownField}
}

#[Serialization.TagBinTypeId("a6b7c8d9-eafb-1c2d-3e4f-5061728394a5")]
#[Serialization.Version(1)]
struct TagBinTypedPlannedSidecar
{
    #[Serialization.TagBinFieldId(3)]
    text: String

    #[Serialization.TagBinUnknownFields]
    unknown: Array!{Serialization.UnknownField}
}

#[Serialization.TagBinTypeId("a5b6c7d8-e9fa-0b1c-2d3e-4f5061728394")]
struct TagBinTypedBorrowedString
{
    #[Serialization.TagBinFieldId(1)]
    text: string = ""

    #[Serialization.TagBinUnknownFields]
    unknown: Array!{Serialization.UnknownField}
}

#[Serialization.TagBinTypeId("b6c7d8e9-fa0b-1c2d-3e4f-5061728394a5")]
struct TagBinTypedEnumRecord
{
    #[Serialization.TagBinFieldId(1)]
    mode: TagBinTypedMode
}

#[Serialization.TagBinTypeId("c7d8e9fa-0b1c-2d3e-4f50-61728394a5b6")]
struct TagBinTypedRuneRecord
{
    #[Serialization.TagBinFieldId(1)]
    value: rune
}

#[Serialization.TagBinTypeId("d8e9fa0b-1c2d-3e4f-5061-728394a5b6c7")]
struct TagBinTypedBorrowedStringArray
{
    #[Serialization.TagBinFieldId(1)]
    values: Array!{string}
}

#[Serialization.TagBinTypeId("e9fa0b1c-2d3e-4f50-6172-8394a5b6c7d8")]
struct TagBinTypedCoreStringArray
{
    #[Serialization.TagBinFieldId(1)]
    values: Array!{Core.String}
}

#[Serialization.TagBinTypeId("fa0b1c2d-3e4f-5061-7283-94a5b6c7d8e9")]
struct TagBinTypedLargeBlob
{
    #[Serialization.TagBinFieldId(1)]
    bytes: Array!{u8}
}

#[Serialization.TagBinTypeId("0b1c2d3e-4f50-6172-8394-a5b6c7d8e9fa")]
struct TagBinTypedCompressedChild
{
    #[Serialization.TagBinFieldId(1)]
    count: u32
}

#[Serialization.TagBinTypeId("1c2d3e4f-5061-7283-94a5-b6c7d8e9fa0b")]
struct TagBinTypedCompressedRoot
{
    #[Serialization.TagBinFieldId(1)]
    #[Serialization.Compress]
    child: TagBinTypedCompressedChild
}

#[Serialization.TagBinTypeId("2d3e4f50-6172-8394-a5b6-c7d8e9fa0b1c")]
struct TagBinTypedNullableString
{
    #[Serialization.TagBinFieldId(1)]
    value: maybe string = null

    #[Serialization.TagBinUnknownFields]
    unknown: Array!{Serialization.UnknownField}
}

#[Serialization.Compress]
#[Serialization.TagBinTypeId("3e4f5061-7283-94a5-b6c7-d8e9fa0b1c2d")]
struct TagBinTypedCompressedRootType
{
    #[Serialization.TagBinFieldId(1)]
    count: u32
}

#test
{
    let rootId   = expect Serialization.validateTagBinSchema(#typeof(TagBinSchemaValidRoot))
    let nestedId = expect Serialization.validateTagBinSchema(#typeof(TagBinSchemaValidNested))
    Swag.require(rootId == expect Guid128.parse("10213243-5465-7687-98a9-bacbdcedfe0f"))
    Swag.require(nestedId == expect Guid128.parse("00112233-4455-6677-8899-aabbccddeeff"))

    let types = [#typeof(TagBinSchemaValidRoot), #typeof(TagBinSchemaValidNested)]
    expect Serialization.validateTagBinTypeSet(types)
}

#test
{
    let source = TagBinTypedRuneRecord{value: cast(rune, 0x1F642_u32)}
    let bytes  = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinTypedRuneRecord))
    var decoded: TagBinTypedRuneRecord
    expect Serialization.TagBin.decodeTyped(bytes.toSlice(), ref decoded, #typeof(TagBinTypedRuneRecord))
    Swag.require(decoded.value == source.value)

    var invalid = TagBinTypedRuneRecord{value: cast #bit (rune, 0xD800_u32)}
    var error: Swag.Error
    discard catch Serialization.TagBin.encodeTyped(ref invalid, #typeof(TagBinTypedRuneRecord)) into error
    Swag.require(error.value() is Errors.SerializationError)

    let typeId      = expect Guid128.parse("c7d8e9fa-0b1c-2d3e-4f50-61728394a5b6")
    var invalidWire = expect Serialization.Value.record(typeId, 0)
    expect invalidWire.addField(1, Serialization.Value.fromU64(0xD800))
    let invalidBytes = expect Serialization.TagBin.encode(ref invalidWire)
    discard catch Serialization.TagBin.decodeTyped(invalidBytes.toSlice(), ref decoded, #typeof(TagBinTypedRuneRecord)) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    // Unknown fields arrive in arbitrary application order. The writer emits their IDs
    // canonically, with bounded O(n log n) sorting rather than insertion-sort behavior.
    var source = TagBinTypedOldReader{count: 8}
    for index in 2048
    {
        var unknown: Serialization.UnknownField
        unknown.id    = cast(u32, 2049 - index)
        unknown.value = Serialization.Value.fromU64(index)
        source.unknown.add(#move unknown)
    }

    let bytes = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinTypedOldReader))
    var decoded: TagBinTypedOldReader
    expect Serialization.TagBin.decodeTyped(bytes.toSlice(), ref decoded, #typeof(TagBinTypedOldReader))
    Swag.require(decoded.unknown.count == 2048)
    Swag.require(decoded.unknown[0].id == 2 and decoded.unknown[2047].id == 2049)
}

#test
{
    var source = TagBinTypedPlannedSidecar{text: String.from("planned field")}
    var before: Serialization.UnknownField
    before.id    = 2
    before.value = Serialization.Value.fromU64(21)
    source.unknown.add(#move before)
    var after: Serialization.UnknownField
    after.id    = 5
    after.value = Serialization.Value.fromU64(55)
    source.unknown.add(#move after)

    let bytes = expect Serialization.TagBin.encodeTyped(ref source,
                                                         #typeof(TagBinTypedPlannedSidecar))
    var directBuffer:  ConcatBuffer
    var directEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect directEncoder.writeAll(ref directBuffer, source)
    directBuffer.makeLinear()
    Swag.require(Slice.equals(bytes.toSlice(), unwrap directBuffer.toSlice()),
                 "planned text fields must keep unknown sidecars in canonical ID order")

    var decoded: TagBinTypedPlannedSidecar
    expect Serialization.TagBin.decodeTyped(bytes.toSlice(), ref decoded, #typeof(TagBinTypedPlannedSidecar))
    Swag.require(decoded.text == source.text and
                 decoded.unknown.count == 2 and
                 decoded.unknown[0].id == 2 and
                 decoded.unknown[1].id == 5,
                 "planned field encoding must retain unknown fields before and after the known field")
    let reencoded = expect Serialization.TagBin.encodeTyped(ref decoded,
                                                             #typeof(TagBinTypedPlannedSidecar))
    Swag.require(Slice.equals(bytes.toSlice(), reencoded.toSlice()),
                 "planned sidecar relay must preserve canonical bytes")

    var collision = TagBinTypedPlannedSidecar{text: String.from("collision")}
    var duplicate: Serialization.UnknownField
    duplicate.id    = 3
    duplicate.value = Serialization.Value.fromU64(33)
    collision.unknown.add(#move duplicate)
    var error: Swag.Error
    discard catch Serialization.TagBin.encodeTyped(ref collision,
                                                    #typeof(TagBinTypedPlannedSidecar)) into error
    Swag.require(error.value() is Errors.SerializationError and
                 Utf8.contains(Errors.message(error.value()), "collides"),
                 "planned fields must preserve unknown-field collision diagnostics")
}

#test
{
    var bytes: Array!{u8}
    bytes.resize(Serialization.TagBin.MaxValueBytes + 1)
    let source = TagBinTypedLargeBlob{bytes: bytes}
    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    var error:   Swag.Error
    discard catch encoder.writeAll(ref output, source) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let source = TagBinTypedCompressedRoot{child: TagBinTypedCompressedChild{count: 7}}
    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    var error:   Swag.Error
    discard catch encoder.writeAll(ref output, source) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
    Swag.require(Utf8.contains(Errors.message(error.value()), "compression is not implemented"))
}

#test
{
    let source = TagBinTypedCompressedRootType{count: 7}
    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    var error:   Swag.Error
    discard catch encoder.writeAll(ref output, source) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

#test
{
    let source = TagBinTypedNullableString{value: "present"}
    let typedPresentBytes = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinTypedNullableString))
    var typedDestination  = TagBinTypedNullableString{value: null}
    expect Serialization.TagBin.decodeTyped(typedPresentBytes.toSlice(), ref typedDestination, #typeof(TagBinTypedNullableString))
    Swag.require(typedDestination.value == "present" and
                 typedDestination.unknown.count == 1 and
                 typedDestination.unknown[0].ownsStringView)

    let typedAbsent      = TagBinTypedNullableString{value: null}
    let typedAbsentBytes = expect Serialization.TagBin.encodeTyped(ref typedAbsent, #typeof(TagBinTypedNullableString))
    expect Serialization.TagBin.decodeTyped(typedAbsentBytes.toSlice(), ref typedDestination, #typeof(TagBinTypedNullableString))
    Swag.require(typedDestination.value == null and typedDestination.unknown.isEmpty())

    var presentBytes: ConcatBuffer
    var encoder:      Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref presentBytes, source)

    var destination = TagBinTypedNullableString{value: null}
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let reader:  Serialization.IDecoder = ref decoder
    expect reader.start(unwrap presentBytes.toSlice())
    expect reader.read(ref destination, #typeof(TagBinTypedNullableString))
    expect reader.end()
    Swag.require(destination.value == "present" and destination.unknown.count == 1)

    let absent = TagBinTypedNullableString{value: null}
    var absentBytes:   ConcatBuffer
    var absentEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect absentEncoder.writeAll(ref absentBytes, absent)
    expect reader.start(unwrap absentBytes.toSlice())
    expect reader.read(ref destination, #typeof(TagBinTypedNullableString))
    expect reader.end()
    Swag.require(destination.value == null and destination.unknown.isEmpty())
}

#test
{
    var values: Array!{string}
    values.add(["borrowed"])
    let source = TagBinTypedBorrowedStringArray{values: values}
    var error: Swag.Error
    discard catch Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinTypedBorrowedStringArray)) into error
    Swag.require(error.value() is Errors.SerializationError)
    Swag.require(Utf8.contains(Errors.message(error.value()), "borrowed string arrays are unsupported"))

    var bytes:   ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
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
        let document = tagBinSchemaDocument(typeId, 0, body.toSlice())
        var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
        var error:   Swag.Error
        discard catch decoder.readAll!{TagBinTypedBorrowedStringArray}(document.toSlice()) into error
        Swag.require(error.value() is Errors.UnsupportedFormatError)
        Swag.require(Utf8.contains(Errors.message(error.value()), "borrowed string arrays are unsupported"))
    }
}

#test
{
    var values: Array!{Core.String}
    values.add([String.from("one"), String.from("two")])
    let source = TagBinTypedCoreStringArray{values: values}
    var bytes:   ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref bytes, source)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinTypedCoreStringArray}(unwrap bytes.toSlice())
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
    let source = TagBinTypedRoot{
        count: -1234567890123,
        title: String.from("TagBin typed ✓"),
        values: values,
        nested: TagBinTypedNested{name: String.from("inner"), score: -27},
        raw: raw,
        fixedRaw: fixedRaw}

    let bytes  = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinTypedRoot))
    var target = TagBinTypedRoot{title: String.from("default"), nested: {name: String.from("old"), score: 0}}
    expect Serialization.TagBin.decodeTyped(bytes.toSlice(), ref target, #typeof(TagBinTypedRoot))
    Swag.require(target.count == source.count)
    Swag.require(target.title == source.title)
    Swag.require(target.values.count == 3)
    Swag.require(target.values[0] == 0 and target.values[1] == 42 and target.values[2] == 0xFFFF_FFFF)
    Swag.require(target.nested.name == source.nested.name and target.nested.score == -27)
    Swag.require(Slice.equals(target.raw.toSlice(), [0_u8, 0x7F, 0x80, 0xFF]))
    Swag.require(Slice.equals(target.fixedRaw, [0_u8, 0x7F, 0x80, 0xFF]))
    let generic = expect Serialization.TagBin.decode(bytes.toSlice())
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
    let source = TagBinTypedRoot{
        count: -1234567890123,
        title: String.from("TagBin direct writer ✓"),
        values: values,
        nested: TagBinTypedNested{name: String.from("inner"), score: -27},
        raw: raw,
        fixedRaw: fixedRaw}

    let expected = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinTypedRoot))
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref buffer, source)
    Swag.require(Slice.equals(buffer.toSlice(), expected.toSlice()))

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinTypedRoot}(unwrap buffer.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.count == source.count and decoded.title == source.title)
    Swag.require(decoded.values.count == source.values.count and decoded.values[1] == source.values[1])
    Swag.require(decoded.nested.name == source.nested.name and decoded.nested.score == source.nested.score)
    Swag.require(Slice.equals(decoded.raw.toSlice(), source.raw.toSlice()))
    Swag.require(Slice.equals(decoded.fixedRaw, source.fixedRaw))
}

#test
{
    let source = TagBinTypedEnumRecord{mode: .Fast}
    let bytes  = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinTypedEnumRecord))
    var decoded: TagBinTypedEnumRecord
    expect Serialization.TagBin.decodeTyped(bytes.toSlice(), ref decoded, #typeof(TagBinTypedEnumRecord))
    Swag.require(decoded.mode == .Fast)

    let typeId  = expect Guid128.parse("b6c7d8e9-fa0b-1c2d-3e4f-5061728394a5")
    var invalid = expect Serialization.Value.record(typeId, 0)
    expect invalid.addField(1, Serialization.Value.fromU64(255))
    let invalidBytes = expect Serialization.TagBin.encode(ref invalid)
    var error: Swag.Error
    discard catch Serialization.TagBin.decodeTyped(invalidBytes.toSlice(), ref decoded, #typeof(TagBinTypedEnumRecord)) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let future      = TagBinTypedFutureRecord{count: 8, futureText: String.from("kept across edit")}
    let futureBytes = expect Serialization.TagBin.encodeTyped(ref future, #typeof(TagBinTypedFutureRecord))
    var old         = TagBinTypedOldReader{}
    expect Serialization.TagBin.decodeTyped(futureBytes.toSlice(), ref old, #typeof(TagBinTypedOldReader))
    Swag.require(old.count == 8 and old.unknown.count == 1)
    Swag.require(old.unknown[0].id == 8)
    old.count = 55

    let editedBytes = expect Serialization.TagBin.encodeTyped(ref old, #typeof(TagBinTypedOldReader))
    var current     = TagBinTypedFutureRecord{}
    expect Serialization.TagBin.decodeTyped(editedBytes.toSlice(), ref current, #typeof(TagBinTypedFutureRecord))
    Swag.require(current.count == 55 and current.futureText == future.futureText)
}

#test
{
    let future = TagBinTypedFutureRecord{count: 27, futureText: String.from("future schema")}
    let old    = TagBinTypedOldReader{count: 13}

    var futureBytes: ConcatBuffer
    var oldBytes:    ConcatBuffer
    var encoder:     Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref futureBytes, future)
    expect encoder.writeAll(ref oldBytes, old)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decodedFuture = expect decoder.readAll!{TagBinTypedFutureRecord}(unwrap futureBytes.toSlice())
    defer Memory.delete(decodedFuture)
    let decodedOld = expect decoder.readAll!{TagBinTypedOldReader}(unwrap oldBytes.toSlice())
    defer Memory.delete(decodedOld)

    Swag.require(decodedFuture.count == future.count and decodedFuture.futureText == future.futureText)
    Swag.require(decodedOld.count == old.count and decodedOld.unknown.isEmpty())
}

#test
{
    let source      = TagBinTypedFutureRecord{count: 41, futureText: String.from("out of order")}
    let bytes       = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinTypedFutureRecord))
    let type        = assume cast(*const Swag.TypeInfoStruct, #typeof(TagBinTypedFutureRecord))
    var destination = TagBinTypedFutureRecord{}
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let backend     = ref decoder.serializer

    expect backend.startRead(bytes.toSlice())
    expect backend.setExpectedRootType(#typeof(TagBinTypedFutureRecord))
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
    let document   = tagBinSchemaDocument(rootTypeId, 2, body.toSlice())

    var decoded: TagBinTypedOldReader
    expect Serialization.TagBin.decodeTyped(document.toSlice(), ref decoded, #typeof(TagBinTypedOldReader))
    Swag.require(decoded.unknown.count == 1 and decoded.unknown[0].id == 8)
    decoded.count = 55
    let rewritten = expect Serialization.TagBin.encodeTyped(ref decoded, #typeof(TagBinTypedOldReader))
    Swag.require(Slice.equals(rewritten.toSlice()[56 until 62], legacyArray))

    var directDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let direct = expect directDecoder.readAll!{TagBinTypedOldReader}(document.toSlice())
    defer Memory.delete(direct)
    direct.count = 56
    var directBuffer:  ConcatBuffer
    var directEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect directEncoder.writeAll(ref directBuffer, deref direct)
    let directBytes = unwrap directBuffer.toSlice()
    Swag.require(Slice.equals(directBytes[56 until 62], legacyArray))
}

#test
{
    // A compatible future minor version preserves the direct reader's root schema
    // validation and record decoding behavior.
    let source = TagBinTypedFutureRecord{count: 19, futureText: String.from("minor")}
    var bytes  = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinTypedFutureRecord))
    bytes[10] = 1

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinTypedFutureRecord}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.count == 19 and decoded.futureText == "minor")
}

#test
{
    // The direct reader rejects unconsumed bytes in a packed varint array payload.
    let rootTypeId = expect Guid128.parse("728394a5-b6c7-d8e9-fa0b-1c2d3e4f5061")
    let malformed  = tagBinSchemaDocument(rootTypeId, 2, [1_u8, 5, 6, 14, 4, 2, 1, 1, 0])
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var error:   Swag.Error
    discard catch decoder.readAll!{TagBinTypedRoot}(malformed.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let future = TagBinTypedFutureRecord{count: 8, futureText: String.from("kept by direct backend")}
    var futureBytes:   ConcatBuffer
    var futureEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect futureEncoder.writeAll(ref futureBytes, future)

    var oldDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let old = expect oldDecoder.readAll!{TagBinTypedOldReader}(unwrap futureBytes.toSlice())
    defer Memory.delete(old)
    Swag.require(old.count == 8 and old.unknown.count == 1 and old.unknown[0].id == 8)
    old.count = 55

    var editedBytes: ConcatBuffer
    var oldEncoder:  Serialization.Encoder!{Serialization.Write.TagBin}
    expect oldEncoder.writeAll(ref editedBytes, deref old)

    var currentDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let current = expect currentDecoder.readAll!{TagBinTypedFutureRecord}(unwrap editedBytes.toSlice())
    defer Memory.delete(current)
    Swag.require(current.count == 55 and current.futureText == future.futureText)
}

#test
{
    let source      = TagBinTypedBorrowedString{text: "borrowed but copied"}
    let bytes       = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinTypedBorrowedString))
    var destination = TagBinTypedBorrowedString{text: "default"}
    for 5
    {
        expect Serialization.TagBin.decodeTyped(bytes.toSlice(), ref destination, #typeof(TagBinTypedBorrowedString))
    }

    Swag.require(destination.text == source.text)
    Swag.require(destination.unknown.count == 1 and destination.unknown[0].ownsStringView)
}

#test
{
    let source = TagBinTypedBorrowedString{text: "direct borrowed owner ✓"}
    var bytes:   ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref bytes, source)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinTypedBorrowedString}(unwrap bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.text == source.text)
    Swag.require(decoded.unknown.count == 1 and decoded.unknown[0].ownsStringView)

    var edited:        ConcatBuffer
    var editedEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect editedEncoder.writeAll(ref edited, deref decoded)
    var reopenedDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let reopened = expect reopenedDecoder.readAll!{TagBinTypedBorrowedString}(unwrap edited.toSlice())
    defer Memory.delete(reopened)
    Swag.require(reopened.text == source.text)
}

#test
{
    let source      = TagBinTypedBorrowedString{text: "replace the old borrowed owner"}
    let bytes       = expect Serialization.TagBin.encodeTyped(ref source, #typeof(TagBinTypedBorrowedString))
    var destination = TagBinTypedBorrowedString{text: "initial"}
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let reader:  Serialization.IDecoder = ref decoder
    for 5
    {
        expect reader.start(bytes.toSlice())
        expect reader.read(ref destination, #typeof(TagBinTypedBorrowedString))
        expect reader.end()
        Swag.require(destination.text == source.text)
        Swag.require(destination.unknown.count == 1 and destination.unknown[0].ownsStringView)
    }
}

#test
{
    let valid = TagBinTypedRuneRecord{value: cast(rune, 0x1F642_u32)}
    var validBytes: ConcatBuffer
    var encoder:    Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref validBytes, valid)
    var decoded: Serialization.Decoder!{Serialization.Read.TagBin}
    let roundtrip = expect decoded.readAll!{TagBinTypedRuneRecord}(unwrap validBytes.toSlice())
    defer Memory.delete(roundtrip)
    Swag.require(roundtrip.value == valid.value)

    let invalid = TagBinTypedRuneRecord{value: cast #bit (rune, 0xD800_u32)}
    var invalidOutput:  ConcatBuffer
    var invalidEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    var error:          Swag.Error
    discard catch invalidEncoder.writeAll(ref invalidOutput, invalid) into error
    Swag.require(error.value() is Errors.SerializationError)

    let typeId      = expect Guid128.parse("c7d8e9fa-0b1c-2d3e-4f50-61728394a5b6")
    var invalidWire = expect Serialization.Value.record(typeId, 0)
    expect invalidWire.addField(1, Serialization.Value.fromU64(0xD800))
    let malformed = expect Serialization.TagBin.encode(ref invalidWire)
    var invalidDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    discard catch invalidDecoder.readAll!{TagBinTypedRuneRecord}(malformed.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let source = TagBinTypedRuneRecord{value: cast(rune, 0x1F642_u32)}
    var bytes:   ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref bytes, source)
    var trailing: Array!{u8}
    trailing.add(bytes.toSlice())
    trailing.add(0xAA)

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    var error:   Swag.Error
    discard catch decoder.readAll!{TagBinTypedRuneRecord}(trailing.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let newer = TagBinTypedNewShape{count: 19, displayName: String.from("renamed by stable ID"), enabled: true}
    let bytes = expect Serialization.TagBin.encodeTyped(ref newer, #typeof(TagBinTypedNewShape))
    var older = TagBinTypedOldShape{name: String.from("default")}
    expect Serialization.TagBin.decodeTyped(bytes.toSlice(), ref older, #typeof(TagBinTypedOldShape))
    Swag.require(older.count == newer.count)
    Swag.require(older.name == newer.displayName)

    let oldBytes = expect Serialization.TagBin.encodeTyped(ref older, #typeof(TagBinTypedOldShape))
    var newShape = TagBinTypedNewShape{enabled: true}
    expect Serialization.TagBin.decodeTyped(oldBytes.toSlice(), ref newShape, #typeof(TagBinTypedNewShape))
    Swag.require(newShape.count == older.count and newShape.displayName == older.name)

    // Missing fields retain caller defaults; future fields from the new shape were skipped above.
    Swag.require(newShape.enabled)
}

#test
{
    var error: Swag.Error
    discard catch Serialization.validateTagBinSchema(#typeof(TagBinSchemaMissingTypeId)) into error
    Swag.require(error.value() is Errors.SerializationError)

    error = {}
    discard catch Serialization.validateTagBinSchema(#typeof(TagBinSchemaInvalidTypeId)) into error
    Swag.require(error.value() is Errors.SerializationError)

    error = {}
    discard catch Serialization.validateTagBinSchema(#typeof(TagBinSchemaZeroTypeId)) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    var error: Swag.Error
    discard catch Serialization.validateTagBinSchema(#typeof(TagBinSchemaMissingFieldId)) into error
    Swag.require(error.value() is Errors.SerializationError)

    error = {}
    discard catch Serialization.validateTagBinSchema(#typeof(TagBinSchemaZeroFieldId)) into error
    Swag.require(error.value() is Errors.SerializationError)

    error = {}
    discard catch Serialization.validateTagBinSchema(#typeof(TagBinSchemaDuplicateFieldIds)) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let duplicateTypes = [#typeof(TagBinSchemaDuplicateTypeA), #typeof(TagBinSchemaDuplicateTypeB)]
    var error: Swag.Error
    discard catch Serialization.validateTagBinTypeSet(duplicateTypes) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    let atLimit = TagBinDepthNode127{}
    var bytes:   ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref bytes, atLimit)
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{TagBinDepthNode127}(unwrap bytes.toSlice())
    defer Memory.delete(decoded)

    let overLimit = TagBinDepthNode128{}
    var rejected:        ConcatBuffer
    var rejectedEncoder: Serialization.Encoder!{Serialization.Write.TagBin}
    var error:           Swag.Error
    discard catch rejectedEncoder.writeAll(ref rejected, overLimit) into error
    Swag.require(error.value() is Errors.SerializationError)

    // Embed the maximum-depth Node127 value in one additional record so the reader
    // receives a valid checksum and framing but a value at depth 129.
    let generic     = expect Serialization.TagBin.decode(unwrap bytes.toSlice())
    let nestedValue = Serialization.TagBin.encodeValueBytes(ref generic)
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
    var deepDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    discard catch deepDecoder.readAll!{TagBinDepthNode128}(tooDeep.toSlice()) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    var unknown = Serialization.Value.array()
    expect unknown.appendMove(Serialization.Value.fromU64(7))
    var encodeNodes = 1_u64
    let overBudget  = Serialization.TagBin.encodeValueBytesWithBudget(ref unknown, ref encodeNodes, 0, 2)
    Swag.require(overBudget.isEmpty())

    let raw         = Serialization.TagBin.encodeValueBytes(ref unknown)
    var decodeNodes = 1_u64
    var error: Swag.Error
    discard catch Serialization.TagBin.decodeValueBytesWithBudget(raw.toSlice(), ref decodeNodes, 0, 2) into error
    Swag.require(error.value() is Errors.SerializationError)
}

#test
{
    var allocationBytes = 0_u64
    expect Serialization.TagBin.chargeDecodedAllocationBudget(ref allocationBytes, 31, 126)
    Swag.require(allocationBytes == 126)

    var error: Swag.Error
    discard catch Serialization.TagBin.chargeDecodedAllocationBudget(ref allocationBytes, 0, 189) into error
    Swag.require(error.value() is Errors.SerializationError)

    var nodeCount = 0_u64
    allocationBytes = 0
    var value = Serialization.Value.fromBytes([0x2A_u8])
    let wire  = Serialization.TagBin.encodeValueBytes(ref value)
    let first = expect Serialization.TagBin.decodeValueBytesWithSharedBudget(wire.toSlice(), ref nodeCount, ref allocationBytes, 0, Serialization.TagBin.MaxNodes, 131)
    discard first
    Swag.require(allocationBytes > 0)
    discard catch Serialization.TagBin.decodeValueBytesWithSharedBudget(wire.toSlice(), ref nodeCount, ref allocationBytes, 0, Serialization.TagBin.MaxNodes, 131) into error
    Swag.require(error.value() is Errors.SerializationError)
}
