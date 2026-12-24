//! Format: H.264/AVC decoder component.
//! Supported: The fields and adaptive frames of interlaced streams, in the formats the progressive decoder reads.
//! Supported: Frames that have a single field, displayed with each of its rows twice.
//! Not supported: The formats listed in `h264.swg`.
//! Role: This file owns the pictures of interlaced streams: their fields, references, and decoding order.
//
#global namespace H264
#global internal

using Core, Core.Errors

// A sequence that can code fields codes each frame in one of three ways: as a plain frame, as an
// adaptive frame whose macroblock pairs each choose frame or field coding, or as two fields one
// after the other. A field is a picture of half the height over every other row of its frame, so
// everything below the slice header decodes it as it decodes a frame.
//
// Prediction references fields as well as frames, so a reference is a pair of marks, one for each
// field, and the lists of a field slice name fields.

impl Decoder
{
    // Names the frame [[startPicture]] allocated and selects what its first slice codes.
    mtd startInterlacedPicture(header: SliceHeader) fail
    {
        // Everything below reads the fields of the references at the geometry of this picture. An
        // IDR picture reads none and drops them all.
        let frame   = unwrap .current
        let maxRefs = .isIdrPicture ? 0_u64 : .shortRefs.count + .longRefs.count
        for index in maxRefs
        {
            let reference = index < .shortRefs.count ? .shortRefs[index] : .longRefs[index - .shortRefs.count]
            if reference.serial < 0 or not reference.hasLayoutOf(frame)
            {
                fail InvalidFormatError{"H.264 interlaced picture keeps references of another sequence"}
            }
        }

        frame.prepareFields()
        frame.serial   = .pictureSerial
        frame.fieldPoc = .fieldPoc
        .pictureSerial += 1
        .secondField   = false
        .startsField   = false
        if header.structure == StructureFrame
        {
            .isAdaptive = .sps!.mbAdaptive
            for parity in 2_u64
            {
                frame.fields[parity]!.poc = .fieldPoc[parity]
            }

            return
        }

        frame.codedAsFields = true
        .selectField(header.structure)
    }

    // Makes one field of the current frame the current picture.
    private mtd selectField(structure: u8)
    {
        let parity = cast(u64, structure) - 1
        let field  = unwrap .current!.frame().fields[parity]
        field.poc = .fieldPoc[parity]
        .current  = field
    }

    // Leaves the first field once a slice of the other parity follows it. Its reference marking
    // applies here, because the lists of the second field already see it.
    mtd enterField(header: SliceHeader) fail
        where ends .longRefs
        where ends .shortRefs
    {
        let current = unwrap .current
        if header.structure == current.structure
        {
            return
        }

        if header.structure == StructureFrame or current.structure == StructureFrame or .secondField
        {
            fail InvalidFormatError{"H.264 access unit mixes the slices of several pictures"}
        }

        // Marking operation 5 restarts the frame numbers at the field that carries it.
        try .applyInterlacedMarking()
        if header.frameNum != current.frame().frameNum
        {
            fail InvalidFormatError{"H.264 fields of one frame have different frame numbers"}
        }

        .markingParsed   = false
        .adaptiveMarking = false
        .mmcoOps.clear()
        .secondField = true
        .startsField = true
    }

    // Starts the second field of the current frame.
    mtd startSecondField(header: *SliceHeader)
    {
        let frame  = .current!.frame()
        let parity = cast(u64, header.structure) - 1
        .startsField  = false
        .isRefPicture = header.isReference
        .isIdrPicture = header.isIdr
        discard .computePoc(header)
        .selectField(header.structure)
        frame.fieldPoc[parity] = .fieldPoc[parity]
    }

    // Reads a picture parameter set that sits between the slices of an interlaced picture. Those
    // slices wait for the whole picture, so each set they use is copied before the new one
    // replaces it or moves the others.
    mtd readFieldPictureSet(nal: [..] const u8) fail
    {
        for ref slice in .pictureSlices where slice.pps == ref .ppsSet[slice.header.ppsId]
        {
            let used = unwrap slice.pps
            let kept = Memory.new!{Pps}()
            deref kept = deref used
            .keptPps.add(kept)
            for ref other in .pictureSlices where other.pps == used
            {
                other.pps = kept
            }
        }

        discard try .readParameterSet(nal)
        .pps = .pictureSlices.backPtr().pps
    }

    // Releases the parameter sets [[readFieldPictureSet]] kept for the slices of a picture.
    mtd releaseKeptSets()
    {
        for pps in .keptPps
        {
            Memory.delete(pps)
        }

        .keptPps.clear()
    }

    // Publishes the prediction state of a complete interlaced picture before it decodes.
    mtd prepareInterlacedPicture() fail
    {
        let frame   = .current!.frame()
        let isField = .current.structure != StructureFrame
        if isField and not .secondField
        {
            // The container index took the two fields of a frame for two pictures.
            if .loneField == StructureFrame - .current.structure and .loneFrameNum == frame.frameNum
            {
                fail UnsupportedFormatError{"video decoder cannot join the H.264 fields of a frame in this sample layout"}
            }

            .loneField = .current.structure

            // The order count of the missing field plays no part in that of the frame.
            let parity = cast(u64, .loneField) - 1
            frame.fieldPoc[parity ^ 1] = frame.fieldPoc[parity]
        }
        else
        {
            .loneField = 0
        }

        if .isAdaptive
        {
            for ref slice in .pictureSlices
            {
                .addFieldContexts(slice)
            }
        }

        try .applyInterlacedMarking()
        .holdPictureReferences()

        // Until here the frame stood in the reference lists with the order of its first field.
        frame.poc     = Math.min(frame.fieldPoc[0], frame.fieldPoc[1])
        .loneFrameNum = frame.frameNum
        .preparedData = true
    }

    // Decodes the frame, or its two fields in coded order. The second field can predict from the
    // first, so each one is complete before the next begins.
    mtd decodeInterlacedPicture()->*Frame fail
    {
        defer .releasePictureReferences()
        let frame = .current!.frame()
        for ref slice in .pictureSlices where slice.header.type == SliceTypeB
        {
            try .awaitReferenceProgress(false)
            break
        }

        let first = .pictureSlices[0].header.structure
        if first == StructureFrame
        {
            try .decodeInterlacedPass(frame, isLast: true)
        }
        else
        {
            let field = unwrap frame.fields[cast(u64, first) - 1]
            try .decodeInterlacedPass(field, isLast: not .secondField)
            if .secondField
            {
                field.extendFieldSides()
                try .decodeInterlacedPass(unwrap frame.fields[2 - cast(u64, first)], isLast: true)
            }
            else
            {
                frame.repeatField(field)
            }
        }

        .current      = frame
        .preparedData = false
        return .completeAccessUnit()
    }

    // Decodes the slices of one field, or of the whole frame.
    private mtd decodeInterlacedPass(picture: *Frame, isLast: bool) fail
    {
        let frame = picture.frame()
        .current = picture
        if .sps!.separateColourPlanes
        {
            // Each colour plane is a picture of its own, down to the kinds of its macroblock pairs.
            defer frame.selectPlane(0)
            for plane in 3_u32
            {
                frame.selectPlane(plane)
                try .decodeInterlacedPlane(picture, isLast: isLast and plane == 2, colourPlane: cast(u8, plane))
            }

            return
        }

        try .decodeInterlacedPlane(picture, isLast, colourPlane: 0)
    }

    private mtd decodeInterlacedPlane(picture: *Frame, isLast: bool, colourPlane: u8) fail
    {
        let frame = picture.frame()
        .clearPictureMacroblocks()
        if not .isAdaptive
        {
            Memory.clear(frame.mbField.storage(), frame.mbField.count)
        }

        for ref slice in .pictureSlices
            where slice.header.structure == picture.structure and slice.header.colourPlaneId == colourPlane
        {
            // Direct prediction reads the motion the same plane had in the reference.
            let colocated = slice.refs[1, 0].frame
            if .sps!.separateColourPlanes and slice.header.type == SliceTypeB and colocated
            {
                colocated.frame().selectFrameMotion(colourPlane)
            }

            .pps = slice.pps
            .isRefPicture = slice.header.isReference
            if .isAdaptive
            {
                try slice.decodeAdaptiveData()
            }
            else
            {
                try slice.decodeInterlacedData()
            }
        }

        try .validatePicture()
        if isLast
        {
            frame.publishParsedRows(frame.progressComplete())
        }

        try .awaitReferenceProgress(true)
        try .reconstructPicture()
        deblockInterlacedPicture(me)
    }

    // Applies the reference marking of the current field or frame, section 8.2.5.
    private mtd applyInterlacedMarking() fail
    {
        if not .isRefPicture
        {
            return
        }

        let picture = unwrap .current
        let frame   = picture.frame()
        if .isIdrPicture
        {
            if not .secondField
            {
                .dropAllReferences()
            }

            if .idrLongTerm
            {
                .assignLongIndex(frame, 0, picture.structure)
            }
        }
        else if .adaptiveMarking
        {
            try .applyInterlacedMmco()
        }
        else if not .secondField or not frame.shortFields
        {
            // The second field of a reference frame takes no room of its own.
            .makeReferenceRoom()
        }

        if (frame.longFields & picture.structure) == 0
        {
            if not frame.shortFields
            {
                .shortRefs.insertAt(0, frame)
            }

            frame.shortFields |= picture.structure
            frame.isShortTerm = true
        }

        .prevRefFrameNum = frame.frameNum
        if .countReferenceFrames() > MaxReferenceFrames
        {
            fail InvalidFormatError{"H.264 stream marks more reference frames than a valid stream can"}
        }
    }

    // Slides the window of short-term references: the oldest frame leaves when the buffer is full.
    private mtd makeReferenceRoom()
    {
        let maxRefs = cast(u64, Math.max(.sps!.maxRefFrames, 1))
        while .countReferenceFrames() >= maxRefs and .shortRefs.count
        {
            .unmarkShort(.shortRefs.back(), StructureFrame)
        }
    }

    // Adds both fields of a frame the stream skipped to the short-term references.
    mtd slideInterlacedWindow(frame: *Frame)
        where .shortRefs keeps frame
        where ends .shortRefs
    {
        frame.prepareFields()
        frame.fieldPoc = .fieldPoc
        frame.serial   = .pictureSerial
        .pictureSerial += 1
        for parity in 2_u64
        {
            frame.fields[parity]!.poc = .fieldPoc[parity]
        }

        .makeReferenceRoom()
        .shortRefs.insertAt(0, frame)
        frame.shortFields = StructureFrame
        frame.isShortTerm = true
    }

    // Counts the frames with a field marked for reference. A frame can hold one mark of each kind.
    private mtd const countReferenceFrames()->u64
    {
        var count = .shortRefs.count
        for frame in .longRefs where not frame.shortFields
        {
            count += 1
        }

        return count
    }

    private mtd dropAllReferences()
    {
        while .shortRefs.count
        {
            .unmarkShort(.shortRefs.back(), StructureFrame)
        }

        while .longRefs.count
        {
            .unmarkLong(.longRefs.back(), StructureFrame)
        }
    }

    // Removes the short-term mark of the fields in `structure`.
    private mtd unmarkShort(frame: *Frame, structure: u8)
    {
        frame.shortFields &= ~structure
        if frame.shortFields
        {
            return
        }

        frame.isShortTerm = false
        for index in .shortRefs.count where .shortRefs[index] == frame
        {
            .shortRefs.removeAtOrdered(index)
            break
        }
    }

    // Removes the long-term mark of the fields in `structure`.
    private mtd unmarkLong(frame: *Frame, structure: u8)
    {
        frame.longFields &= ~structure
        if frame.longFields
        {
            return
        }

        frame.isLongTerm = false
        for index in .longRefs.count where .longRefs[index] == frame
        {
            .longRefs.removeAtOrdered(index)
            break
        }
    }

    // Marks the fields in `structure` as the long-term reference `longIndex`, taking the index away
    // from any other frame that holds it.
    private mtd assignLongIndex(frame: *Frame, longIndex: s32, structure: u8)
    {
        for other in .longRefs where other.longTermIdx == longIndex and other != frame
        {
            .unmarkLong(other, StructureFrame)
            break
        }

        // Both fields of a frame share one index, so a field marked under another one loses it.
        if frame.longFields and frame.longTermIdx != longIndex
        {
            .unmarkLong(frame, StructureFrame)
        }

        if not frame.longFields
        {
            frame.longTermIdx = longIndex
            .insertLong(frame)
        }

        frame.longFields |= structure
        frame.isLongTerm = true
    }

    // Executes the memory-management control operations of the current field or frame. Its picture
    // numbers name fields when it is a field.
    private mtd applyInterlacedMmco() fail
    {
        .numberReferences(.current!.frame().frameNum)
        let picture    = .current
        let frame      = picture.frame()
        let isField    = picture.structure != StructureFrame
        let currentNum = isField ? cast(s32, frame.frameNum) * 2 + 1 : cast(s32, frame.frameNum)
        for operation in .mmcoOps
        {
            let argument = cast #bit (s32, operation.arg0)
            switch operation.op
            {
            case 1:
                let target = .findShortReference(currentNum - #wrap argument - #wrap 1)
                if target
                {
                    .unmarkShort(target.frame(), target.structure)
                }

            case 2:
                let target = .findLongReference(argument)
                if target
                {
                    .unmarkLong(target.frame(), target.structure)
                }

            case 3:
                let target = .findShortReference(currentNum - #wrap argument - #wrap 1)
                if target
                {
                    .unmarkShort(target.frame(), target.structure)
                    .assignLongIndex(target.frame(), cast #bit (s32, operation.arg1), target.structure)
                    .numberReferences(frame.frameNum)
                }

            case 4:

                // The long-term references are kept in the order of their indexes.
                while .longRefs.count and .longRefs.back().longTermIdx >= argument
                {
                    .unmarkLong(.longRefs.back(), StructureFrame)
                }

            case 5:
                .dropAllReferences()
                .resetInterlacedOrder(frame, picture.structure)

            case 6:
                .assignLongIndex(frame, argument, picture.structure)

            default:
                fail InvalidFormatError{"H.264 slice carries an unknown reference marking operation"}
            }
        }
    }

    // MMCO 5 makes the current picture the origin of the order counts and frame numbers after it.
    private mtd resetInterlacedOrder(frame: *Frame, structure: u8)
    {
        .prevPocMsb         = 0
        .prevPocLsb         = 0
        .prevFrameNum       = 0
        .prevFrameNumOffset = 0
        frame.frameNum      = 0
        if structure != StructureFrame
        {
            let parity = cast(u64, structure) - 1
            frame.fieldPoc[parity]    = 0
            frame.fields[parity]!.poc = 0
        }
        else
        {
            let base = Math.min(frame.fieldPoc[0], frame.fieldPoc[1])
            for parity in 2_u64
            {
                frame.fieldPoc[parity]    -= base
                frame.fields[parity]!.poc = frame.fieldPoc[parity]
            }

            .prevPocLsb = frame.fieldPoc[0]
        }

        frame.poc = 0
    }

    // Numbers every reference against the current picture, section 8.2.4.1. A field has the odd
    // number of its frame when it has the parity of the current field.
    mtd numberReferences(frameNum: u32)
    {
        let maxFrameNum = 1_s32 << .sps!.log2MaxFrameNum
        for frame in .shortRefs
        {
            let number = cast(s32, frame.frameNum)
            frame.frameNumWrap = number > cast(s32, frameNum) ? number - maxFrameNum : number
            frame.picNum       = frame.frameNumWrap
        }

        for structure in StructureTop to StructureBottom
        {
            let same   = .current!.structure == structure ? 1_s32 : 0_s32
            let parity = cast(u64, structure) - 1
            for frame in .shortRefs
            {
                frame.fields[parity]!.picNum = frame.frameNumWrap * 2 + same
            }

            for frame in .longRefs
            {
                frame.fields[parity]!.longPicNum = frame.longTermIdx * 2 + same
            }
        }
    }

    // Returns the short-term reference with the picture number `picNum`: a frame, or one field
    // when the current picture is a field.
    mtd findShortReference(picNum: s32)->maybe *Frame
    {
        for frame in .shortRefs
        {
            if not .interlaced or .current!.structure == StructureFrame
            {
                if frame.picNum == picNum and (not .interlaced or frame.shortFields == StructureFrame)
                {
                    return frame
                }

                continue
            }

            for field in frame.fields where field!.picNum == picNum and (frame.shortFields & field.structure) != 0
            {
                return field
            }
        }

        return null
    }

    // Returns the long-term reference with the long-term picture number `picNum`.
    mtd findLongReference(picNum: s32)->maybe *Frame
    {
        for frame in .longRefs
        {
            if not .interlaced or .current!.structure == StructureFrame
            {
                if frame.longTermIdx == picNum and (not .interlaced or frame.longFields == StructureFrame)
                {
                    return frame
                }

                continue
            }

            for field in frame.fields where field!.longPicNum == picNum and (frame.longFields & field.structure) != 0
            {
                return field
            }
        }

        return null
    }

    // Builds what the field macroblocks of an adaptive slice need to be parsed and reconstructed,
    // section 8.4.2.1: each frame of its lists stands for its two fields, the one of the parity of
    // the macroblock first. The two fields share the explicit weights of their frame.
    mtd addFieldContexts(slice: *Slice)
        where ends .fieldContexts
    {
        let frame = unwrap .current
        for parity in 2_u64
        {
            var context: Slice
            context.dec                    = slice.dec
            context.pps                    = slice.pps
            context.header                 = slice.header
            context.isCabac                = slice.isCabac
            context.hasNonDefaultUniWeight = slice.hasNonDefaultUniWeight
            context.lumaLog2Denom          = slice.lumaLog2Denom
            context.chromaLog2Denom        = slice.chromaLog2Denom
            context.useWeights             = slice.useWeights
            context.useImplicit            = slice.useImplicit
            context.target                 = frame.fields[parity]
            context.currentPoc             = frame.fieldPoc[parity]
            context.fieldScan              = true
            for list in 2_u64
            {
                context.refCount[list] = slice.refCount[list] * 2
                for index in cast(u64, context.refCount[list])
                {
                    let entry = ref context.refs[list, index]
                    deref entry = slice.refs[list, index >> 1]
                    if not entry.frame
                    {
                        continue
                    }

                    entry.frame = entry.frame.fields[parity ^ (index & 1)]
                    context.describeInterlacedReference(entry)
                }
            }

            if context.useImplicit
            {
                context.buildImplicitWeights()
            }

            .fieldContexts.add(#move context)
        }
    }
}

// The most frames an interlaced stream can hold for reference.
private const MaxReferenceFrames = 16_u64

impl Slice
{
    // Fills what prediction and filtering ask about a reference of an interlaced stream.
    mtd describeInterlacedReference(entry: *RefPic)
    {
        let dec       = unwrap .dec
        let picture   = unwrap entry.frame
        let frame     = picture.frame()
        let structure = picture.structure
        let identity  = cast(s32, dec.referenceIdentity(frame.serial))
        entry.poc           = picture.poc
        entry.key           = frame.serial * 4 + cast(s32, structure)
        entry.isLong        = (frame.longFields & structure) == structure
        entry.identity      = cast(s8, (identity - 1) * 3 + cast(s32, structure))
        entry.chromaShiftMv = 0

        // An interlaced picture reconstructs once every reference is complete.
        entry.readyRows = Swag.S32.Max

        let target = .target!.structure
        if target != StructureFrame and target != structure and dec.sps!.chromaFormat == 1
        {
            entry.chromaShiftMv = structure == StructureBottom ? -2 : 2
        }
    }

    // Builds the initial reference list of an interlaced picture, sections 8.2.4.2.1 to 8.2.4.2.5.
    mtd initInterlacedList(list: *Array!{*Frame}, listIndex: u32)
        where ends list
    {
        let dec       = unwrap .dec
        let structure = .header.structure
        for isLong in [false, true]
        {
            // A frame can only be referenced whole; a field list takes any frame with a mark.
            var frames: Array!{*Frame}
            for frame in isLong ? dec.longRefs : dec.shortRefs where not .skipsMissing(frame)
            {
                let marks = isLong ? frame.longFields : frame.shortFields
                if structure != StructureFrame or marks == StructureFrame
                {
                    frames.add(frame)
                }
            }

            // The long-term references are already in the order of their indexes.
            if not isLong and .header.type == SliceTypeP
            {
                Slice.sortByPicNumDescending(ref frames)
            }
            else if not isLong
            {
                Slice.sortForB(ref frames, .currentPoc, listIndex == 1)
            }

            if structure == StructureFrame
            {
                list.add(frames.toSlice())
                continue
            }

            // The fields alternate from the parity of the current one. A frame without the wanted
            // field is passed over, and one parity finishes alone when the other runs out.
            var next: [2] u64
            var parity = cast(u64, structure) - 1
            for
            {
                let field = Slice.nextMarkedField(frames, ref next[parity], parity, isLong)
                if not field
                {
                    break
                }

                list.add(field)
                parity ^= 1
            }

            parity ^= 1
            while true
            {
                let field = Slice.nextMarkedField(frames, ref next[parity], parity, isLong)
                if not field
                {
                    break
                }

                list.add(field)
            }
        }
    }

    // Returns the next field of `parity` marked for reference, or null after the last one.
    private func nextMarkedField(frames: Array!{*Frame}, next: *u64, parity: u64, isLong: bool)->maybe *Frame
    {
        while deref next < frames.count
        {
            let frame = frames[deref next]
            let marks = isLong ? frame.longFields : frame.shortFields
            deref next += 1
            if (marks & (1_u8 << cast(u32, parity))) != 0
            {
                return frame.fields[parity]
            }
        }

        return null
    }
}
