#global internal
#global namespace Viewers.Film

using Core, Pixel, Gui, Video, Audio

impl Panel
{
    // Sizes the run-ahead queue from the picture size.
    //
    // The queue has to cover the longest gap the decoder can leave, which is one key picture,
    // and every slot costs a whole frame of memory. Bounding it by bytes rather than by count
    // gives a small stream a deep queue and a 4K stream one that still covers that gap.
    mtd prepareSlots()
        where ends .slots
    {
        // A planar picture costs half of what the packed one would, so the same budget buys twice
        // the run-ahead on exactly the streams whose key pictures are the most expensive.
        let frameBytes = videoPictureBytes(.video.width(), .video.height(), .planar)
        let memorySlots = Hardware.freeMemoryShare(MinPrefetchBytes) / frameBytes
        let processorSlots = cast(u64, Hardware.processorShare(MinWorkerQueuePictures, 4))
        .slotCount = prefetchSlotCount(memorySlots, processorSlots)
        let frameCount = .video.frameCount()
        if frameCount
        {
            .slotCount = cast(u32, Math.min(cast(u64, .slotCount), frameCount))
        }

        if .sceneViewport.x > 0 and .sceneViewport.y > 0
        {
            // A smaller cell can keep more frames ready for the same amount of memory.
            const MinCellQueueBytes = 2 * 1024 * 1024_u64
            let width  = cast(u64, Math.min(.sceneViewport.x, cast(f32, .video.width())))
            let height = cast(u64, Math.min(.sceneViewport.y, cast(f32, .video.height())))
            let bytes  = Math.max(1, width * height * (.planar ? 3 : 6) / 2)
            let budget = Hardware.freeMemoryShare(MinCellQueueBytes)
            .slotCount = Math.min(.slotCount, prefetchSlotCount(budget / bytes, processorSlots))
        }

        .slots.resize(.slotCount)
        .ready.reserve(.slotCount)
        .freeSlots.reserve(.slotCount)
        .freeSlots.clear()
        for index in .slotCount
        {
            .freeSlots.add(cast(u32, index))
        }
    }

    // Aims the producer at `index`, dropping everything it had already decoded past it.
    //
    // A reposition that is still waiting for its own picture is not repeated: a starved queue
    // asks for the same sync frame on every tick, and restarting the decoder each time would
    // never let it fill.
    //
    // `notifyLoading` lets a loop wrap keep the last picture on screen without the wait overlay:
    // the reposition resolves within one decode, which is not worth announcing as loading.
    mtd repositionTo(index: u64, notifyLoading = true)
    {
        var notify: bool
        scope
        {
            Sync.scopedLock(ref .queueLock)
            if .anchorPending and .produceFrom == index and not .hasFailure
            {
                return
            }

            notify = notifyLoading and .hasFrame and not .awaitingFrame
            for slot in .ready
            {
                .freeSlots.add(slot)
            }

            .ready.clear()
            .nextDecode    = index
            .produceFrom   = index
            .generation    += 1
            .hasFailure    = false
            .awaitsIndex   = false
            .provisional   = {}
            .awaitingFrame = true
            .anchorPending = true
        }

        if notify
        {
            .services.loadingChanged(me)
        }
    }

    // Gives up every picture between here and `index`, and moves playback there.
    //
    // Skipping is a decision that what lies between is not going to be shown; the sound that
    // goes with it cannot be played either, so the position moves with the picture. Leaving the
    // clock where it stood would present the picture that comes back only once the clock
    // reached it, which is a frozen picture for as long as the skip was worth - and a skip is
    // worth a whole group of pictures on a stream that marks one every ten seconds.
    mtd skipTo(index: u64)
    {
        if .playing and .voice
        {
            catch .voice.pause()
            .resumeAudioAfterSeek = true
        }

        .elapsed = .frameSeconds(index)
        .clock.reset()
        .audioClockLast = -1
        if .voice and .audio
        {
            .audioRangePending = not soundCovers(.audio, .elapsed)
        }

        .repositionTo(index)
        .decodeWake.signal()
    }

    // Decodes the planes of frame `index` into `target`.
    //
    // A jump past the indexed part of a long recording shows its picture at once, under a provisional
    // position. Every other picture is reached by its rank.
    private mtd decodePlanes!{T}(target: *T, position: *FramePosition, index: u64, isJump: bool) fail
    {
        if isJump and not .video.frameCount()
        {
            let interval = .video.frameTimestamp(index + 1) - .video.frameTimestamp(index)
            let seconds  = .video.frameTimestamp(index) + interval * 0.25
            #static if T == PlanarFrame
            {
                deref position = try .video.decodeFramePlanesNear(target, seconds)
            }
            else
            {
                deref position = try .video.decodeFrameDeepNear(target, seconds)
            }

            if position.isProvisional or position.index == index
            {
                return
            }
        }

        #static if T == PlanarFrame
        {
            try .video.decodeFramePlanesInto(target, index)
        }
        else
        {
            try .video.decodeFrameDeepInto(target, index)
        }
    }

    // Decodes one picture of a high dynamic range stream into a slot, at the precision of its codec.
    //
    // Returns false, for this picture and those that follow, when the renderer cannot convert its colors:
    // the reader then does.
    private mtd decodeDeepIntoSlot(slot: *Slot, index: u64, isJump: bool, fit: f32)->bool fail
    {
        let decoded = fit < 1 ? ref .deepScratch : ref slot.deep
        try .decodePlanes!{DeepFrame}(decoded, ref slot.position, index, isJump)
        var failure: Swag.Error
        catch { discard try decoded.hdrView() } into failure
        if not failure.isEmpty()
        {
            .isDeep = false
            return false
        }

        slot.isDeep = true
        slot.shown  = shownPictureSize(ref .video, decoded.width, decoded.height)
        if fit == 1
        {
            return true
        }

        let target = ref slot.deep
        let width  = Math.max(1, cast(s32, Math.round(cast(f32, decoded.width) * fit)))
        let height = Math.max(1, cast(s32, Math.round(cast(f32, decoded.height) * fit)))
        target.resize(width, height, decoded.chromaShift, decoded.fullHeightChroma, decoded.bitDepth, decoded.chromaBitDepth, decoded.alphaBitDepth)
        target.studioRange = decoded.studioRange
        target.matrix      = decoded.matrix
        target.color       = decoded.color

        func scale(source, output: *Array!{u16}, stride: u32, sourceWidth, sourceHeight, width, height: s32)
            => scaleScenePlane!{u16}(source.toSlice(), cast(u64, stride), sourceWidth, sourceHeight, output.toSlice(), width, height)

        let chromaWidth       = cast(s32, target.strideChroma)
        let sourceChromaWidth = cast(s32, decoded.strideChroma)
        scale(ref decoded.luma, ref target.luma, decoded.strideLuma, decoded.width, decoded.height, width, height)
        scale(ref decoded.chromaB, ref target.chromaB, decoded.strideChroma, sourceChromaWidth, decoded.chromaHeight(), chromaWidth, target.chromaHeight())
        scale(ref decoded.chromaR, ref target.chromaR, decoded.strideChroma, sourceChromaWidth, decoded.chromaHeight(), chromaWidth, target.chromaHeight())
        if not decoded.alpha.isEmpty()
        {
            scale(ref decoded.alpha, ref target.alpha, decoded.strideLuma, decoded.width, decoded.height, width, height)
        }

        return true
    }

    // Goes on from the provisional picture on screen as soon as the index gives it a rank. Reports
    // whether it still has none.
    private mtd awaitsRank()->bool
    {
        if not .provisional.isProvisional or .awaitingFrame
        {
            return false
        }

        var failure: Swag.Error
        let position = catch .video.resolvePosition(.provisional) into failure orelse {}
        if position.isProvisional
        {
            return true
        }

        if not failure.isEmpty()
        {
            // The film cannot be read that far. Its picture stays, and playback ends there.
            .provisional = {}
            .playing     = false
            .clock.reset()
            .refreshTransport()
            .services.failed(me, Viewer.failureText(failure.value()))
            return true
        }

        scope
        {
            Sync.scopedLock(ref .queueLock)
            .provisional = {}
            .awaitsIndex = false
        }

        .seekFrame(position.index)
        .decodeWake.signal()
        return false
    }

    // Decodes one picture into a slot, propagating any failure to the producer.
    //
    // A codec that reconstructs planes hands them over as they are; one that does not produces the
    // packed picture itself. Only the queue knows which of the two a slot holds.
    private mtd decodeIntoSlot(slot: u32, index: u64, isJump: bool, viewport: Math.Point) fail
    {
        .slots[cast(u64, slot)].position = {}
        let sourceWidth  = .video.width()
        let sourceHeight = .video.height()
        let fit          = viewport.x > 0 and viewport.y > 0 ?
                           Math.min(viewport.x / cast(f32, sourceWidth), viewport.y / cast(f32, sourceHeight), 1) : 1
        .slots[cast(u64, slot)].isDeep = false
        if .isDeep and (try .decodeDeepIntoSlot(ref .slots[cast(u64, slot)], index, isJump, fit))
        {
            return
        }

        let position = ref .slots[cast(u64, slot)].position
        if .planar and fit < 1
        {
            try .decodePlanes!{PlanarFrame}(ref .sceneScratch, position, index, isJump)
            let source = .sceneScratch.view()
            .slots[cast(u64, slot)].shown = shownPictureSize(ref .video, source.width, source.height)
            let width  = Math.max(1, cast(s32, Math.round(cast(f32, source.width) * fit)))
            let height = Math.max(1, cast(s32, Math.round(cast(f32, source.height) * fit)))
            let target = ref .slots[cast(u64, slot)].planes
            target.resize(width, height, source.chromaShift, fullHeightChroma: source.fullHeightChroma, hasAlpha: source.alpha != null)
            target.matrix      = source.matrix
            target.studioRange = source.studioRange
            scaleScenePlane!{u8}(source.luma, source.lumaStride, source.width, source.height, target.luma.toSlice(), width, height)
            if let alpha = source.alpha
            {
                scaleScenePlane!{u8}(alpha, source.alphaStride, source.width, source.height, target.alpha.toSlice(), width, height)
            }

            let chromaWidth  = cast(s32, target.strideChroma)
            let chromaHeight = target.chromaHeight()
            scaleScenePlane!{u8}(source.chromaB,
                                 source.chromaStride,
                                 source.chromaWidth(),
                                 source.chromaHeight(),
                                 target.chromaB.toSlice(),
                                 chromaWidth,
                                 chromaHeight)
            scaleScenePlane!{u8}(source.chromaR,
                                 source.chromaStride,
                                 source.chromaWidth(),
                                 source.chromaHeight(),
                                 target.chromaR.toSlice(),
                                 chromaWidth,
                                 chromaHeight)
            return
        }

        if .planar
        {
            with ref .slots[cast(u64, slot)]
            {
                try me.decodePlanes!{PlanarFrame}(ref .planes, position, index, isJump)
                .shown = shownPictureSize(ref me.video, .planes.width, .planes.height)
            }

            return
        }

        let image = ref .slots[cast(u64, slot)].image
        try .video.decodeFrameInto(image, index)
        .slots[cast(u64, slot)].shown = shownPictureSize(ref .video, image.width, image.height)
        if fit < 1
        {
            image.resize(Math.max(1, cast(s32, Math.round(cast(f32, image.width) * fit))),
                         Math.max(1, cast(s32, Math.round(cast(f32, image.height) * fit))),
                         .Bilinear)
        }
    }

    // Moves the producer past the damaged pictures at `index`, under `queueLock`. The previous
    // picture stays on screen for their time, and the sound goes on.
    //
    // Returns false when the error has to be shown: it is not about a picture, or nothing is left
    // to go on with, or the film does not decode at all.
    private mtd passDamage(index: u64)->bool
    {
        let range = .video.missingFramesAt(index)
        let count = .video.frameCount()
        .damagedRuns += 1
        if range.isEmpty() or
           (count and range.end >= count) or
           (not .hasDecoded and .damagedRuns > MaxDamagedStart)
        {
            return false
        }

        // A paused viewer waits for the picture it asked for, and takes the next one instead.
        if .produceFrom == index
        {
            .produceFrom = range.end
        }

        .damaged    = range
        .nextDecode = range.end
        return true
    }

    // Decodes one queued picture, and reports whether the producer can immediately do more.
    mtd produceOne()->bool
    {
        var slot       = 0_u32
        var index      = 0_u64
        var generation = 0_u32
        var viewport: Math.Point
        var isJump:   bool
        scope
        {
            Sync.scopedLock(ref .queueLock)
            if .hasFailure or .awaitsIndex or .freeSlots.isEmpty()
            {
                return false
            }

            let count = .video.frameCount()
            if count and .nextDecode >= count
            {
                return false
            }

            // A paused viewer wants the picture it is parked on and nothing more.
            if not .playing and (not .ready.isEmpty() or .inFlight != 0 or .nextDecode != .produceFrom)
            {
                return false
            }

            slot        = .freeSlots.popBack()
            index       = .nextDecode
            generation  = .generation
            viewport    = .sceneViewport
            isJump      = index == .produceFrom
            .nextDecode += 1
            .inFlight   += 1
        }

        var decodeErrorOutcome: Swag.Error
        catch .decodeIntoSlot(slot, index, isJump, viewport) into decodeErrorOutcome
        let decodeError = decodeErrorOutcome.value()

        Sync.scopedLock(ref .queueLock)
        .inFlight -= 1
        if generation != .generation
        {
            .freeSlots.add(slot)
            return true
        }

        if decodeError != null
        {
            .freeSlots.add(slot)
            if .passDamage(index)
            {
                return true
            }

            .failureText = Viewer.failureText(decodeError)
            .hasFailure  = true
            return false
        }

        .hasDecoded  = true
        .damagedRuns = 0
        .slots[cast(u64, slot)].index = index
        .awaitsIndex = .slots[cast(u64, slot)].position.isProvisional
        .ready.add(slot)
        return true
    }

    // Publishes the queued picture the clock is on, and reports whether one reached the screen.
    //
    // Every decoded picture is presented while playback keeps up: the decoder is asked only for
    // the pictures playback intends to show, so a queued one is never obsolete, and presenting
    // them in order is what keeps motion smooth when the clock has run ahead.
    //
    // Past that, one picture per call is a ceiling, and the caller is the event loop of the
    // application: one turn of that loop presents the window, which costs tens of milliseconds
    // whenever the compositor is busy. A stream asking for more pictures than the loop turns
    // would then fall behind by the difference for as long as it plays — silently, since the
    // queue stays full and nothing looks starved. `catchUpTo` names the last picture the clock
    // has reached: everything before it is released unshown, so the picture stays on the clock
    // and the loss is bounded to pictures whose time has already gone.
    mtd publishHead(catchUpTo: u64 = 0, catchUp = false)->bool
    {
        var chosen = NoSlot
        var failure: String
        scope
        {
            Sync.scopedLock(ref .queueLock)
            if not .ready.isEmpty()
            {
                while catchUp and .ready.count > 1 and .slots[cast(u64, .ready[1])].index <= catchUpTo
                {
                    .freeSlots.add(.ready[0])
                    .ready.removeAtOrdered(0)
                }

                chosen = .ready[0]
                .ready.removeAtOrdered(0)
            }
            else if .hasFailure
            {
                failure     = .failureText
                .hasFailure = false
            }
        }

        if not failure.isEmpty()
        {
            .startupPaintClock.reset()
            .resumeAudioAfterSeek = false
            if .voice
            {
                .elapsed = .audio!.timelineStartSeconds() + .voice.playbackPositionSeconds()
                catch .voice.pause()
            }

            .playing       = false
            .awaitingFrame = false
            .clock.reset()
            .services.failed(me, failure)
            return false
        }

        if chosen == NoSlot
        {
            return false
        }

        let notifyLoading = .awaitingFrame
        .frameIndex    = .slots[cast(u64, chosen)].index
        .hasFrame      = true
        .awaitingFrame = false
        .provisional   = .slots[cast(u64, chosen)].position
        catch .finishMetadata() as e
        {
            .services.failed(me, Viewer.failureText(e))
            return false
        }

        if .autoPlayPending
        {
            .autoPlayPending      = false
            .playing              = true
            .resumeAudioAfterSeek = .voice != null
            if .voice and not .sceneSilent and not .sceneManaged and .app().usesNativeWindows()
            {
                .startupPaintTick   = 0
                .startupSteadySince = 0
                .startupPaintClock.restart()
            }
        }

        if .anchorPending
        {
            // A jump moved the producer, so the silent clock follows the picture that came back
            // rather than the position it asked for. Sound is the master clock when there is
            // one, and its timeline is never moved to conceal video decode latency.
            .anchorPending = false
            if .playing
            {
                .elapsed = .frameSeconds(.frameIndex)
                if not .voice and not .provisional.isProvisional
                {
                    .clock.restart()
                }
            }
        }

        let shown = .slots[cast(u64, chosen)].shown
        .imageView.setDisplaySize(shown.width, shown.height)
        if .slots[cast(u64, chosen)].isDeep
        {
            let picture = expect .slots[cast(u64, chosen)].deep.hdrView()
            .imageView.updateVideoFrame(ref picture)
        }
        else if .planar
        {
            let picture = .slots[cast(u64, chosen)].planes.view()
            .imageView.updateVideoFrame(ref picture)
        }
        else
        {
            .imageView.exchangeImage(ref .slots[cast(u64, chosen)].image)
        }

        let turns = (.video.streamInfo().displayRotationQuarterTurns + 4 - .imageView.rotationQuarterTurns) & 3
        switch turns
        {
        case 1:
            .imageView.rotateClockwise()

        case 2:
            .imageView.rotateClockwise()
            .imageView.rotateClockwise()

        case 3:
            .imageView.rotateCounterClockwise()
        }

        scope
        {
            Sync.scopedLock(ref .queueLock)
            .freeSlots.add(chosen)
        }

        .decodeWake.signal()
        .refreshTransport()
        if notifyLoading
        {
            .services.loadingChanged(me)
        }

        // A transport seek holds the audio clock until its target picture is on screen. This
        // avoids showing the previous picture while sound has already jumped to the new time.
        if .resumeAudioAfterSeek and not .provisional.isProvisional
        {
            .resumeAudio()
        }

        return true
    }

    // Positions playback on one picture and asks the producer for it.
    mtd showFrame(index: u64)->bool
    {
        let count = .video.frameCount()
        if count and index >= count
        {
            return false
        }

        if .hasFrame and not .awaitingFrame and index == .frameIndex
        {
            return true
        }

        .repositionTo(index)
        .decodeWake.signal()
        discard .publishHead()
        return true
    }

    // Moves playback to frame `index`, clamped to the last frame. While playing, the sound pauses
    // and resumes only once the requested picture is shown, so both restart together.
    mtd seekFrame(index: u64)
    {
        let count = .video.frameCount()
        if not count and .video.durationInSeconds() <= 0
        {
            return
        }

        let target      = count ? Math.min(index, count - 1) : index
        let resumeAudio = .playing and .voice != null and not .sceneSilent
        .startupPaintClock.reset()
        .resumeAudioAfterSeek = resumeAudio
        if resumeAudio
        {
            catch .voice!.pause()
        }

        if .playing
        {
            .clock.reset()
        }

        .elapsed = .frameSeconds(target)

        if .voice and .audio
        {
            let coversRange = soundCovers(.audio, .elapsed)
            .audioRangePending = not coversRange

            // A paused transport has no later resume point at which to position the sound.
            // Playing seeks wait for the requested picture and are handled by `resumeAudio`.
            if coversRange and not resumeAudio
            {
                let sample = soundSample(.audio, .elapsed)
                catch .voice.seekSampleFrame(sample) as e
                {
                    .playing = false
                    .audioRangePending = false
                    catch .voice.pause()
                    .services.failed(me, Viewer.failureText(e))
                    return
                }
            }
        }

        if not .showFrame(target)
        {
            return
        }

        .refreshTransport()
        if .resumeAudioAfterSeek and .frameIndex == target
        {
            .resumeAudio()
        }

        .audioClockLast = -1
    }

    // Steps to an adjacent decoded frame and pauses so the selected picture remains inspectable.
    mtd stepFrame(forward: bool)->bool
    {
        if not .hasFrame
        {
            return false
        }

        if .playing
        {
            .togglePlayback()
        }

        let count = .video.frameCount()
        if forward
        {
            if count and .frameIndex + 1 >= count
            {
                return true
            }

            .seekFrame(.frameIndex + 1)
        }
        else
        {
            if not .frameIndex
            {
                return true
            }

            var target = .frameIndex - 1
            scope
            {
                Sync.scopedLock(ref .queueLock)
                if .damaged.first <= target and target < .damaged.end
                {
                    if not .damaged.first
                    {
                        return true
                    }

                    target = .damaged.first - 1
                }
            }

            .seekFrame(target)
        }

        return true
    }

    // Wraps playback to the first picture without the pause a cold user seek shows.
    //
    // A replay is not a reader's seek: the sound restarts at its first sample right away instead
    // of waiting for the picture queue to rebuffer, and the last picture keeps the screen,
    // without the wait overlay, for exactly the decode of the first one.
    mtd restartForLoop()
    {
        .elapsed              = 0
        .resumeAudioAfterSeek = false
        .audioClockLast       = -1
        .clock.restart()

        if .voice and .audio
        {
            .audioRangePending = not soundCovers(.audio, 0)
            if not .audioRangePending
            {
                catch .voice.seekSampleFrame(soundSample(.audio, 0)) as e
                {
                    .playing = false
                    catch .voice.pause()
                    .refreshTransport()
                    .services.failed(me, Viewer.failureText(e))
                    return
                }

                catch .voice.play()
            }
        }

        .repositionTo(0, notifyLoading: false)
        .decodeWake.signal()
    }

    mtd requestPlaybackToggle()
    {
        if not .sceneToggle or not .sceneToggle()
        {
            .togglePlayback()
        }
    }

    mtd requestPlaybackStop()
    {
        if not .sceneStop or not .sceneStop()
        {
            .stopPlayback()
        }
    }

    // Pauses or resumes playback; resuming at the last frame restarts from the beginning.
    mtd togglePlayback()
    {
        if not .hasFrame
        {
            return
        }

        if .playing
        {
            .startupPaintClock.reset()
            .resumeAudioAfterSeek = false
            .elapsed = .currentSeconds()
            if .voice
            {
                catch .voice.pause()
            }

            .clock.reset()
            .playing = false
        }
        else
        {
            let count = .video.frameCount()
            if not .awaitingFrame and count and .frameIndex + 1 >= count
            {
                .elapsed = 0
                discard .showFrame(0)
                if .voice
                {
                    catch .voice.seekSampleFrame(0)
                }
            }

            .audioClockLast = -1
            .playing        = true

            // The old frame and sound cursor can still be parked at the end or at zero.
            // Keep the requested position until the seek's picture and audio are ready.
            .resumeAudioAfterSeek = .voice != null and not .sceneSilent and (.awaitingFrame or .audioRangePending)
            if .awaitingFrame or .resumeAudioAfterSeek
            {
                .clock.reset()
            }
            else
            {
                .clock.restart()
            }

            if not .awaitingFrame
            {
                .resumeAudio()
            }

            if not .playing
            {
                return
            }

            .decodeWake.signal()
        }

        .refreshTransport()
    }

    mtd stopPlayback()
    {
        if not .hasFrame
        {
            return
        }

        .startupPaintClock.reset()
        .playing              = false
        .resumeAudioAfterSeek = false
        .audioRangePending    = false
        .elapsed              = 0
        .clock.reset()
        if .voice
        {
            catch .voice.stop()
        }

        discard .showFrame(0)
        .refreshTransport()
    }

    // Returns the picture the playback clock is currently on.
    mtd clockFrame()->u64 => .video.frameAtTime(.currentSeconds())

    mtd setSceneViewport(viewport: Math.Point)
    {
        scope
        {
            Sync.scopedLock(ref .queueLock)
            if .sceneViewport == viewport
            {
                return
            }

            .sceneViewport = viewport
        }

        if .hasFrame and not .playing
        {
            .repositionTo(.frameIndex, notifyLoading: false)
            .decodeWake.signal()
        }
    }

    // A linked follower stays on the scene clock even while its next frame is pending.
    mtd followSceneClock(seconds: f64)
    {
        let previous = .sceneSeconds
        .sceneSeconds = seconds
        let count         = .video.frameCount()
        let wanted        = .video.frameAtTime(seconds)
        let target        = count ? Math.min(count - 1, wanted) : wanted
        let discontinuity = previous < 0 or seconds < previous
        if not .awaitingFrame and target != .frameIndex and (not .playing or discontinuity)
        {
            .repositionTo(target, notifyLoading: false)
            .decodeWake.signal()
        }
    }

    mtd clearSceneClock()
    {
        if .sceneSeconds < 0
        {
            return
        }

        .elapsed      = .sceneSeconds
        .sceneSeconds = -1
        if .playing
        {
            .clock.restart()
        }
    }

    // Warm the native surface with the first picture while sound is still parked. A slow
    // presentation restarts the settling interval. The deadline also lets slow hosts play.
    mtd startupPaintReady(elapsedUs: u64)->bool
    {
        let interval = elapsedUs - .startupPaintTick
        .startupPaintTick = elapsedUs
        let rate   = .video.frameRate().framesPerSecond() * .playbackRate
        let budget = rate > 0 ? Math.max(1_000_000.0 / rate, 20_000.0) : 40_000.0
        if cast(f64, interval) > budget
        {
            .startupSteadySince = elapsedUs
        }

        return elapsedUs - .startupSteadySince >= StartupSteadyPaintUs or elapsedUs >= StartupPaintTimeoutUs
    }

    // Advances presentation by at most one picture, and decides when to give up and skip.
    //
    // Presentation follows the run-ahead queue: a picture is shown once the clock reaches it,
    // and every decoded picture is shown. Only a starved queue means the decoder is not
    // keeping up, and only a queue starved for whole seconds is worth answering with a jump to
    // the next sync frame — the one target that costs a single decoded picture rather than the
    // decode of everything in between.
    mtd updatePlayback()
    {
        if .retireRequested
        {
            return
        }

        if not .openFinished
        {
            catch .completeOpen() as e { .services.failed(me, Viewer.failureText(e)) }
            return
        }

        if not .video.isOpen()
        {
            return
        }

        catch .finishMetadata() as e
        {
            .services.failed(me, Viewer.failureText(e))
            return
        }

        if .awaitsRank()
        {
            return
        }

        // Compile-time execution has no executor thread. Produce only the bounded
        // run-ahead queue here, then let the next timer tick continue after publication.
        if Swag.jit()
        {
            while .produceOne() {}
        }

        if not .playing
        {
            // Only a requested seek or the first picture may publish while paused. Draining the
            // run-ahead queue here made pause and stop appear to advance several frames.
            if .awaitingFrame
            {
                discard .publishHead()
            }

            return
        }

        if .startupPaintClock.isRunning()
        {
            if not .sceneManaged and not .startupPaintReady(.startupPaintClock.elapsedMicroseconds())
            {
                .imageView.invalidate()
                return
            }

            .startupPaintClock.reset()
        }

        // A jump left the sound waiting on the queue rather than on the first picture; see
        // `RebufferPictures`. Until it fills, the clock stands where the jump put it.
        if .resumeAudioAfterSeek and .voice and .hasFrame and not .awaitingFrame and not .sceneSilent
        {
            let count = .video.frameCount()
            var depth = 0_u64
            var more: bool
            scope
            {
                Sync.scopedLock(ref .queueLock)
                depth = .ready.count
                more  = not .hasFailure and (not count or .nextDecode < count)
            }

            // The end of the stream is the one place where the queue never reaches the mark.
            if depth < rebufferPictureCount(.slotCount, Hardware.processorShare(MinRebufferPictures)) and more
            {
                return
            }

            .resumeAudio()
        }

        if .sceneSeconds < 0 and not .sceneSilent
        {
            .followAudioClock()
        }

        if .sceneSeconds < 0 and .followLoop()
        {
            return
        }

        if not .awaitingFrame and
           .audioRangePending and
           .audio and
           soundCovers(.audio, .currentSeconds())
        {
            .resumeAudio()
        }

        var head  = 0_u64
        var empty = true
        var failed: bool
        scope
        {
            Sync.scopedLock(ref .queueLock)
            failed = .hasFailure
            if not .ready.isEmpty()
            {
                head  = .slots[cast(u64, .ready[0])].index
                empty = false
            }
        }

        let clock        = .clockFrame()
        let synchronized = .voice != null or .sceneSeconds >= 0
        if not empty
        {
            // Sound and a linked scene own their clocks. With a local silent clock, timing
            // follows the first ready picture after a delay and every picture gets its turn.
            if .anchorPending or head <= clock
            {
                if not synchronized and not .anchorPending and (head < clock or not .clock.isRunning())
                {
                    .elapsed = .frameSeconds(head)
                    .clock.restart()
                }

                // A brief audio lead can drain one picture at a time as the presentation
                // loop recovers. A linked scene still presents the picture due on its clock.
                let catchUp = .sceneSeconds >= 0 or
                              (.voice != null and .currentSeconds() - .frameSeconds(head) > AudioCatchUpSeconds * .playbackRate)
                discard .publishHead(clock, catchUp and not .anchorPending)
            }
            // The silent clock was parked for a picture that is damaged. The next one has its turn
            // when its time comes.
            else if not synchronized and not .clock.isRunning()
            {
                .clock.restart()
            }

            return
        }

        if failed
        {
            discard .publishHead()
            return
        }

        // The movie has been played through: the window's play mode says what follows. Parked
        // on its last picture, the transport keeps that picture on screen until the reader acts
        // or, when another file is on its way, until the host can show that one.
        let count = .video.frameCount()
        if count and clock >= count and .frameIndex + 1 >= count
        {
            if not .sceneOwnsEnd and .services.finished(me) == .Replay
            {
                .restartForLoop()
                return
            }

            .playing              = false
            .resumeAudioAfterSeek = false
            .audioRangePending    = false
            .elapsed              = .video.durationInSeconds()
            .clock.reset()
            if .voice
            {
                catch .voice.pause()
            }

            .refreshTransport()
            return
        }

        // A jump already asked for has not produced its picture yet. Waiting for it is not
        // falling behind, and asking for another one would restart the whole decoder over and
        // over while its pipeline fills.
        if .anchorPending or .sceneSeconds >= 0
        {
            return
        }

        if not synchronized
        {
            // Park at the first due picture until the decoder has it. The silent transport
            // resumes from that picture, keeping both the displayed index and the clock in step.
            if clock > .frameIndex
            {
                .elapsed = .frameSeconds(.frameIndex + 1)
                .clock.reset()
            }

            return
        }

        // With a sound clock, resynchronize at a clean picture if the gap has grown too large.
        let rate      = .video.frameRate()
        let resyncLag = cast(u64, (rate.framesPerSecond() * ResyncSeconds))
        if clock < .frameIndex + resyncLag
        {
            return
        }

        let sync = .video.syncFrameAt(clock)
        let cap  = cast(u64, (rate.framesPerSecond() * ResyncMaxJumpSeconds))
        if (count and sync >= count) or sync - clock > cap
        {
            return
        }

        .skipTo(sync)
    }
}

private func scaleScenePlane!{T}(source: [..] const T, stride: u64, sourceWidth, sourceHeight: s32, destination: [..] T, width, height: s32)
{
    let sw = cast(u64, sourceWidth)
    let sh = cast(u64, sourceHeight)
    let dw = cast(u64, width)
    let dh = cast(u64, height)
    for y in dh
    {
        let row = source[Math.min((2 * y + 1) * sh / (2 * dh), sh - 1) * stride to]
        for x in dw
        {
            destination[y * dw + x] = row[Math.min((2 * x + 1) * sw / (2 * dw), sw - 1)]
        }
    }
}
