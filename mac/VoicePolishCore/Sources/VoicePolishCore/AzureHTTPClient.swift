// Author: Zeno Ren
import Foundation

struct AzureHTTPResponse {
    let data: Data
    let response: HTTPURLResponse
    let attempts: Int
    var requestID: String? {
        response.value(forHTTPHeaderField: "apim-request-id") ?? response.value(forHTTPHeaderField: "x-request-id")
            ?? response.value(forHTTPHeaderField: "request-id")
    }
}

/// One bounded retry, only on explicit transient HTTP failures, to the same endpoint.
/// A connection dropped before any response is resent once: idle keep-alive connections are
/// commonly closed by the service or the network. Other network errors are surfaced, and an
/// interrupted stream is never reissued over partial text.
final class AzureHTTPClient {
    private let session: URLSession
    init(session: URLSession) { self.session = session }

    @discardableResult
    func send(_ request: URLRequest, onData: ((Data) -> Void)? = nil, maxAttempts: Int = 2,
              completion: @escaping (Result<AzureHTTPResponse, Error>) -> Void) -> AIRequestCancelling {
        let call = AzureHTTPCall(request: request, session: session, onData: onData, maxAttempts: maxAttempts, completion: completion)
        call.start()
        return call
    }
}

private final class AzureHTTPCall: NSObject, AIRequestCancelling, URLSessionDataDelegate, @unchecked Sendable {
    private let request: URLRequest
    private let sourceSession: URLSession
    private let onData: ((Data) -> Void)?
    private let completion: (Result<AzureHTTPResponse, Error>) -> Void
    private let lock = NSLock()
    private var completed = false
    private var task: URLSessionDataTask?
    private var retry: DispatchWorkItem?
    private var timeout: DispatchWorkItem?
    private var streamSession: URLSession?
    private var response: HTTPURLResponse?
    private var buffer = Data()
    private var attempt = 0
    private var resent = false
    private let deadline: Date
    private let maxAttempts: Int

    init(request: URLRequest, session: URLSession, onData: ((Data) -> Void)?, maxAttempts: Int,
         completion: @escaping (Result<AzureHTTPResponse, Error>) -> Void) {
        self.request = request; sourceSession = session; self.onData = onData; self.completion = completion
        self.maxAttempts = max(1, min(2, maxAttempts))
        deadline = Date().addingTimeInterval(request.timeoutInterval)
    }

    func start() {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        attempt += 1
        if attempt == 1 {
            let timeout = DispatchWorkItem { [weak self] in self?.finish(.failure(URLError(.timedOut))) }
            self.timeout = timeout
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0.1, deadline.timeIntervalSinceNow), execute: timeout)
        }
        var next = request
        next.timeoutInterval = max(0.1, deadline.timeIntervalSinceNow)
        response = nil; buffer = Data()
        if onData != nil {
            let session = URLSession(configuration: sourceSession.configuration, delegate: self, delegateQueue: nil)
            streamSession = session
            task = session.dataTask(with: next)
        } else {
            task = sourceSession.dataTask(with: next) { data, response, error in
                self.received(data: data ?? Data(), response: response as? HTTPURLResponse, error: error)
            }
        }
        task?.delegate = self
        task?.resume()
        lock.unlock()
    }

    func cancel() {
        finish(.failure(URLError(.cancelled)))
    }

    private func finish(_ result: Result<AzureHTTPResponse, Error>) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        let pending = task, stream = streamSession
        task = nil; streamSession = nil
        retry?.cancel(); retry = nil
        timeout?.cancel(); timeout = nil
        lock.unlock()
        pending?.cancel(); stream?.invalidateAndCancel()
        completion(result)
    }

    private func received(data: Data, response: HTTPURLResponse?, error: Error?) {
        lock.lock(); let stopped = completed; lock.unlock()
        guard !stopped else { return }
        if let error {
            lock.lock()
            let resend = !resent && !completed && onData == nil && (error as? URLError)?.code == .networkConnectionLost
                && deadline.timeIntervalSinceNow > 1
            if resend { resent = true }
            lock.unlock()
            if resend { start() } else { finish(.failure(error)) }
            return
        }
        guard let response else { finish(.failure(AzureServiceError.invalidResponse)); return }
        let result = AzureHTTPResponse(data: data, response: response, attempts: attempt)
        if (200..<300).contains(response.statusCode) { finish(.success(result)); return }
        let code = Self.errorCode(from: data)
        if code?.lowercased().contains("content_filter") == true {
            finish(.failure(AzureServiceError.contentFiltered)); return
        }
        if [400, 401, 403].contains(response.statusCode), Self.isTenantMismatch(data) {
            finish(.failure(AzureServiceError.tenantMismatch)); return
        }
        let delay = Self.retryDelay(response)
        if [429, 500, 502, 503, 504].contains(response.statusCode), attempt < maxAttempts,
           delay < deadline.timeIntervalSinceNow {
            let work = DispatchWorkItem { self.start() }
            lock.lock()
            if !completed { retry = work; DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: work) }
            lock.unlock()
            return
        }
        finish(.failure(AzureServiceError.http(status: response.statusCode, code: code.map { String($0.prefix(100)) },
            requestID: result.requestID, retryAfter: response.statusCode == 429 ? delay : nil)))
    }

    /// Speech may wrap the model's JSON error in a plain-text gateway message.
    /// Retain only the code; response messages can contain submitted private data.
    private static func errorCode(from data: Data) -> String? {
        func parse(_ data: Data) -> String? {
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let error = object["error"] as? [String: Any],
                  let code = error["code"] as? String, !code.isEmpty, code.count <= 100,
                  code.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-").contains($0) }) else { return nil }
            return code
        }
        if let code = parse(data) { return code }
        guard data.count <= 65_536,
              let text = String(data: data, encoding: .utf8),
              text.hasPrefix("MAI service returned an error:"),
              let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start <= end else { return nil }
        return parse(Data(text[start...end].utf8))
    }

    /// Reported as HTTP 400 with a sentence as its code. The message names both tenants, so only the verdict is kept.
    private static func isTenantMismatch(_ data: Data) -> Bool {
        guard data.count <= 65_536, let text = String(data: data, encoding: .utf8)?.lowercased() else { return false }
        return text.contains("does not match resource tenant") || text.contains("tenant provided in token does not match")
    }

    private static func retryDelay(_ response: HTTPURLResponse) -> TimeInterval {
        if let ms = response.value(forHTTPHeaderField: "retry-after-ms"), let value = Double(ms), value.isFinite { return max(0, value / 1000) }
        if let raw = response.value(forHTTPHeaderField: "Retry-After") {
            if let value = Double(raw), value.isFinite { return max(0, value) }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: raw) { return max(0, date.timeIntervalSinceNow) }
        }
        return 1
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response as? HTTPURLResponse
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // API credentials/audio must not follow redirects to another route.
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); let stopped = completed; lock.unlock()
        guard !stopped else { return }
        if let response, (200..<300).contains(response.statusCode) { onData?(data) }
        else { buffer.append(data) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        received(data: buffer, response: response, error: error)
    }
}
