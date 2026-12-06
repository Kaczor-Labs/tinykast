// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 89d2626's recorder writer: the master file, one track per sound source.

import AVFoundation
import CoreMedia
import VideoToolbox
import os

/// Unchecked: every call from `init` to `finish` runs on the session queue, drained first.
final class RecordingWriter: @unchecked Sendable {
    enum Kind: Sendable { case video, systemAudio, microphone }

    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let systemAudioInput: AVAssetWriterInput?
    private let microphoneInput: AVAssetWriterInput?
    private var systemAudioConverter: AVAudioConverter?
    private var microphoneConverter: AVAudioConverter?
    private var origin = CMTime.invalid
    private var lastVideoSample: CMSampleBuffer?
    private var lastVideoTime = CMTime.zero
    private var lastSystemAudioTime = CMTime.invalid
    private var lastMicrophoneTime = CMTime.invalid
    private var failed = false
    private var pauses = RecordingPauseClock()
    private let onFailure: @Sendable () -> Void
    private(set) var videoFrameCount = 0

    init(url: URL, width: Int, height: Int, codec: RecordingOptions.Codec, systemAudio: Bool, microphone: Bool,
         frameRate: Int = RecordingEncoding.frameRate, onFailure: @escaping @Sendable () -> Void = {}) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Fragments keep a recording that outlives a crash readable.
        writer.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)
        var settings = Self.videoSettings(width: width, height: height, codec: .h264, frameRate: frameRate)
        if codec == .hevc {
            let hevc = Self.videoSettings(width: width, height: height, codec: .hevc, frameRate: frameRate)
            if writer.canApply(outputSettings: hevc, forMediaType: .video), Self.hevcEncodes(width: width, height: height) {
                settings = hevc
            }
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RecordingTarget.Failure.captureFailed
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw RecordingTarget.Failure.captureFailed }
        writer.add(videoInput)
        self.writer = writer
        self.videoInput = videoInput
        self.onFailure = onFailure
        systemAudioInput = systemAudio ? Self.addAudioInput(to: writer) : nil
        microphoneInput = microphone ? Self.addAudioInput(to: writer) : nil
    }

    private static func addAudioInput(to writer: AVAssetWriter) -> AVAssetWriterInput? {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        return input
    }

    /// `canApply` accepts HEVC sizes some encoders reject on frame one, so one frame is encoded.
    static func hevcEncodes(width: Int, height: Int) -> Bool {
        var session: VTCompressionSession?
        guard VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session) == noErr,
            let session
        else { return false }
        defer { VTCompressionSessionInvalidate(session) }
        var frame: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &frame) == noErr, let frame
        else { return false }
        let produced = OSAllocatedUnfairLock(initialState: false)
        guard VTCompressionSessionEncodeFrame(
            session, imageBuffer: frame, presentationTimeStamp: .zero, duration: .invalid, frameProperties: nil,
            infoFlagsOut: nil,
            outputHandler: { status, _, sample in
                let encoded = status == noErr && sample != nil
                produced.withLock { $0 = encoded }
            }) == noErr,
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) == noErr
        else { return false }
        return produced.withLock { $0 }
    }

    private static func videoSettings(
        width: Int, height: Int, codec: AVVideoCodecType, frameRate: Int
    ) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: RecordingEncoding.averageBitRate(width: width, height: height, fps: frameRate),
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalDurationKey: RecordingEncoding.keyframeSeconds,
            // Screen content gains little from reordering; a file with no B-frames cuts cleanly.
            AVVideoAllowFrameReorderingKey: false,
        ]
        if codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        return [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
    }

    private static var audioSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 160_000,
        ]
    }

    func start() -> Bool { writer.startWriting() }

    /// The file's zero is the host time the capture was asked to start at.
    func beginSession(at time: CMTime) {
        guard !origin.isNumeric, time.isNumeric else { return }
        origin = time
        writer.startSession(atSourceTime: .zero)
    }

    /// `time` is the host time of the press, so a frame on its way keeps its side of the cut.
    func setPaused(_ paused: Bool, at time: CMTime) {
        guard origin.isNumeric, time.isNumeric else { return }
        let seconds = (time - origin).seconds
        if paused { pauses.pause(at: seconds) } else { pauses.resume(at: seconds) }
    }

    func append(_ sampleBuffer: CMSampleBuffer, kind: Kind) {
        let presentation = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard !failed, origin.isNumeric, presentation.isNumeric, presentation >= origin else { return }
        let seconds = (presentation - origin).seconds
        guard let fileSeconds = pauses.fileTime(for: seconds) else { return }
        // Only the pauses before this stamp come off it, as one exact time.
        let paused = CMTime(seconds: seconds - fileSeconds, preferredTimescale: 1_000_000_000)
        let shifted = presentation - origin - paused
        guard shifted >= .zero else { return }
        switch kind {
        case .video:
            // The first image is held over startup latency; later stamps keep sound aligned.
            let time = videoFrameCount == 0 ? CMTime.zero : shifted
            guard videoFrameCount == 0 || time > lastVideoTime, videoInput.isReadyForMoreMediaData,
                let retimed = RecordingSampleTiming.retimed(sampleBuffer, to: time)
            else { return }
            guard videoInput.append(retimed) else { return fail() }
            videoFrameCount += 1
            lastVideoSample = sampleBuffer
            lastVideoTime = time
        case .systemAudio:
            append(
                sampleBuffer, to: systemAudioInput, at: shifted, last: &lastSystemAudioTime,
                converter: &systemAudioConverter)
        case .microphone:
            append(
                sampleBuffer, to: microphoneInput, at: shifted, last: &lastMicrophoneTime,
                converter: &microphoneConverter)
        }
    }

    /// A track takes rising stamps only: one out of order would end the writer, so it is dropped.
    private func append(_ sampleBuffer: CMSampleBuffer, to input: AVAssetWriterInput?, at time: CMTime,
                        last: inout CMTime, converter: inout AVAudioConverter?) {
        guard let input, !last.isNumeric || time > last, input.isReadyForMoreMediaData,
            let interleaved = RecordingAudioSample.interleaved(sampleBuffer, converter: &converter),
            let retimed = RecordingSampleTiming.retimed(interleaved, to: time)
        else { return }
        guard input.append(retimed) else { return fail() }
        last = time
    }

    /// Reported when it happens, so the recording ends then instead of failing only at the stop.
    private func fail() {
        guard !failed else { return }
        failed = true
        onFailure()
    }

    /// The last frame is written once more at the stop, so a still screen keeps its length.
    func finish(at end: CMTime) async -> Bool {
        guard origin.isNumeric, !failed, videoFrameCount > 0 else {
            cancel()
            return false
        }
        let length = CMTime(seconds: pauses.length(at: (end - origin).seconds), preferredTimescale: 1_000_000_000)
        if let lastVideoSample, length > lastVideoTime {
            if videoInput.isReadyForMoreMediaData,
                let tail = RecordingSampleTiming.retimed(lastVideoSample, to: length) {
                videoInput.append(tail)
            }
            writer.endSession(atSourceTime: length)
        }
        lastVideoSample = nil
        videoInput.markAsFinished()
        systemAudioInput?.markAsFinished()
        microphoneInput?.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed
    }

    func cancel() {
        lastVideoSample = nil
        if writer.status == .writing { writer.cancelWriting() }
    }
}
