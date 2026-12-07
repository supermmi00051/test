import Foundation

enum NetMode: String, CaseIterable {
    case both = "雙向全開"
    case up = "僅上傳"
    case dn = "僅下載"
    case stop = "暫停測速"
}

final class SpeedEngine: NSObject, ObservableObject, URLSessionDataDelegate {
    @Published var mode: NetMode = .stop
    @Published var upRateMBs: Double = 0
    @Published var dnRateMBs: Double = 0
    @Published var sumRateMBs: Double = 0
    @Published var customEndpoint: String = ""

    private var session: URLSession!
    private let lock = NSLock()
    private var upBytesAcc: Int64 = 0
    private var dnBytesAcc: Int64 = 0
    private var activeTasks: [URLSessionTask] = []
    private let uploadChunk: Data

    private let dnUrls = [
        "https://speed.cloudflare.com/__down?bytes=25000000",
        "https://speed.cloudflare.com/__down?bytes=20000000"
    ]
    private let upUrls = [
        "https://speed.cloudflare.com/__up"
    ]

    override init() {
        var bytes = [UInt8](repeating: 0x5A, count: 2 * 1024 * 1024)
        for i in stride(from: 0, to: bytes.count, by: 4096) {
            bytes[i] = UInt8((i >> 12) & 0xFF)
        }
        self.uploadChunk = Data(bytes)
        super.init()

        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = 12
        cfg.timeoutIntervalForRequest = 15
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    func setMode(_ newMode: NetMode) {
        mode = newMode
        cancelAll()
        if newMode != .stop {
            for i in 0..<8 {
                if newMode == .both || newMode == .dn { spawnDownload(index: i) }
                if newMode == .both || newMode == .up { spawnUpload(index: i) }
            }
        }
    }

    func flushRates(elapsedSec: Double) {
        lock.lock()
        let u = Double(upBytesAcc)
        let d = Double(dnBytesAcc)
        upBytesAcc = 0
        dnBytesAcc = 0
        lock.unlock()

        let sec = max(0.2, elapsedSec)
        upRateMBs = (u / 1_048_576.0) / sec
        dnRateMBs = (d / 1_048_576.0) / sec
        sumRateMBs = upRateMBs + dnRateMBs
    }

    private func cancelAll() {
        lock.lock()
        let tasks = activeTasks
        activeTasks.removeAll()
        lock.unlock()
        tasks.forEach { $0.cancel() }
    }

    private func spawnDownload(index: Int) {
        guard mode == .both || mode == .dn else { return }
        let trimmed = customEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlStr = trimmed.isEmpty ? "\(dnUrls[index % dnUrls.count])&w=\(index)&r=\(Int.random(in: 1...999999))" : trimmed
        guard let url = URL(string: urlStr) else { return }

        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let task = session.dataTask(with: req)
        task.taskDescription = "dn:\(index)"

        lock.lock()
        activeTasks.append(task)
        lock.unlock()
        task.resume()
    }

    private func spawnUpload(index: Int) {
        guard mode == .both || mode == .up else { return }
        let trimmed = customEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlStr = trimmed.isEmpty ? "\(upUrls[0])?w=\(index)&t=\(Int(Date().timeIntervalSince1970 * 1000))" : trimmed
        guard let url = URL(string: urlStr) else { return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = uploadChunk
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let task = session.dataTask(with: req)
        task.taskDescription = "up:\(index)"

        lock.lock()
        activeTasks.append(task)
        lock.unlock()
        task.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        dnBytesAcc += Int64(data.count)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock()
        upBytesAcc += bytesSent
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        activeTasks.removeAll { $0 === task }
        lock.unlock()

        guard let desc = task.taskDescription else { return }
        let parts = desc.split(separator: ":")
        let idx = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
        if parts.first == "dn" && (mode == .both || mode == .dn) {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { [weak self] in
                self?.spawnDownload(index: idx)
            }
        } else if parts.first == "up" && (mode == .both || mode == .up) {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { [weak self] in
                self?.spawnUpload(index: idx)
            }
        }
    }
}
