import Foundation
import UIKit
import AVFoundation
import VideoToolbox
import Combine

final class H264Player: NSObject, ObservableObject {
    @Published var state: String = "idle"
    @Published var frames: Int = 0
    let layer = AVSampleBufferDisplayLayer()
    private var needsFlush = false

    private var format: CMVideoFormatDescription?
    private var sps: Data?
    private var pps: Data?
    private var buf: [UInt8] = []
    private var session: URLSession?
    private var frameIndex: Int64 = 0
    private var shouldRun = false

    override init() {
        super.init()
        layer.videoGravity = .resizeAspectFill
        layer.backgroundColor = UIColor.black.cgColor
    }

    func start() {
        if shouldRun { return }
        shouldRun = true
        buf.removeAll(keepingCapacity: true)
        sps = nil; pps = nil; format = nil; frameIndex = 0
        guard let url = GolemConfig.streamURL() else { state = "bad url"; return }
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 3600
        cfg.timeoutIntervalForResource = 86400
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.waitsForConnectivity = true
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session = s
        var req = URLRequest(url: url)
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        state = "connecting"
        s.dataTask(with: req).resume()
    }

    func stop() {
        shouldRun = false
        session?.invalidateAndCancel()
        session = nil
        state = "stopped"
    }

    private func append(_ data: Data) {
        buf.append(contentsOf: data)
        parse()
    }

    private func parse() {
        var starts: [Int] = []
        var i = 0
        while i + 3 < buf.count {
            if buf[i] == 0, buf[i+1] == 0, buf[i+2] == 1 { starts.append(i); i += 3; continue }
            if buf[i] == 0, buf[i+1] == 0, buf[i+2] == 0, buf[i+3] == 1 { starts.append(i); i += 4; continue }
            i += 1
        }
        guard starts.count >= 2 else { return }
        var consumed = 0
        for k in 0..<(starts.count - 1) {
            let s = starts[k]
            let e = starts[k + 1]
            let header = (buf[s] == 0 && buf[s+1] == 0 && buf[s+2] == 0) ? s + 4 : s + 3
            if e > header { handle(Array(buf[header..<e])) }
            consumed = e
        }
        if consumed > 0 { buf.removeFirst(consumed) }
    }

    private func handle(_ nal: [UInt8]) {
        guard let first = nal.first else { return }
        let type = first & 0x1f
        if type == 7 { sps = Data(nal); rebuildFormat() }
        else if type == 8 { pps = Data(nal); rebuildFormat() }
        else if type == 1 || type == 5 { enqueue(nal) }
    }

    private func rebuildFormat() {
        guard let s = sps, let p = pps, !s.isEmpty, !p.isEmpty else { return }
        var f: CMVideoFormatDescription?
        let ok = s.withUnsafeBytes { sp -> Bool in
            p.withUnsafeBytes { pp -> Bool in
                let ptrs: [UnsafePointer<UInt8>] = [
                    sp.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    pp.baseAddress!.assumingMemoryBound(to: UInt8.self)
                ]
                let sizes = [s.count, p.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: ptrs,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &f) == noErr
            }
        }
        if ok, let f {
            format = f
            needsFlush = true
        }
    }

    private func enqueue(_ nal: [UInt8]) {
        guard let format else { return }
        let isIDR = (nal[0] & 0x1f) == 5
        var avcc: [UInt8] = []
        var len = UInt32(nal.count).bigEndian
        withUnsafeBytes(of: &len) { avcc.append(contentsOf: $0) }
        avcc.append(contentsOf: nal)

        let count = avcc.count
        guard let raw = malloc(count) else { return }
        avcc.withUnsafeBytes { raw.copyMemory(from: $0.baseAddress!, byteCount: count) }
        var block: CMBlockBuffer?
        let st = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: raw, blockLength: count,
            blockAllocator: kCFAllocatorMalloc, customBlockSource: nil,
            offsetToData: 0, dataLength: count, flags: 0, blockBufferOut: &block)
        guard st == noErr, let block else { free(raw); return }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(value: frameIndex, timescale: 30),
            decodeTimeStamp: .invalid)
        var size = count
        var sample: CMSampleBuffer?
        let cs = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard cs == noErr, let sample else { return }
        frameIndex += 1

        CMSetAttachment(sample, key: kCMSampleAttachmentKey_DisplayImmediately, value: kCFBooleanTrue, attachmentMode: kCMAttachmentMode_ShouldPropagate)
        if !isIDR {
            CMSetAttachment(sample, key: kCMSampleAttachmentKey_NotSync, value: kCFBooleanTrue, attachmentMode: kCMAttachmentMode_ShouldPropagate)
        }

        DispatchQueue.main.async {
            if self.needsFlush {
                self.layer.flush()
                self.needsFlush = false
            }
            if self.layer.status == .failed { self.layer.flush() }
            if self.state != "live" { self.state = "live" }
            self.layer.enqueue(sample)
            self.frames += 1
        }
    }
}

extension H264Player: URLSessionDataDelegate {
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard shouldRun else { return }
        DispatchQueue.main.async {
            self.state = error == nil ? "ended" : "lost — reconnecting"
            self.session?.invalidateAndCancel()
            self.session = nil
            self.shouldRun = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.start() }
        }
    }
}
