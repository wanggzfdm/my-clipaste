import Foundation

nonisolated private final class AIRedirectBlockingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // 拒绝跨站或降级重定向，防止自定义 API Key 头与正文泄露。
        completionHandler(nil)
    }
}

extension AIExecutionService {
    nonisolated private static let maximumResponseByteCount = 4 * 1024 * 1024
    nonisolated private static let redirectBlockingDelegate = AIRedirectBlockingDelegate()
    nonisolated private static let secureSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(
            configuration: configuration,
            delegate: redirectBlockingDelegate,
            delegateQueue: nil
        )
    }()

    nonisolated func performRawRequest(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await Self.secureSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AIExecutionError.invalidResponse
        }
        guard data.count <= Self.maximumResponseByteCount else {
            throw AIExecutionError.requestFailed(httpResponse.statusCode, "Response body exceeded size limit.")
        }
        return (data, httpResponse)
    }

    func perform(_ request: URLRequest) async throws -> Data {
        let (data, httpResponse) = try await performRawRequest(request)

        guard (200...299).contains(httpResponse.statusCode) else {
            let rawMessage = String(data: data, encoding: .utf8) ?? "Unknown Error"
            let message = rawMessage.count > 500 ? String(rawMessage.prefix(500)) + "…" : rawMessage
            throw AIExecutionError.requestFailed(httpResponse.statusCode, message)
        }

        return data
    }

    func withTimeout<T: Sendable>(
        seconds: UInt64,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw AIExecutionError.requestTimedOut
            }

            guard let value = try await group.next() else {
                throw AIExecutionError.requestTimedOut
            }

            group.cancelAll()
            return value
        }
    }
}
