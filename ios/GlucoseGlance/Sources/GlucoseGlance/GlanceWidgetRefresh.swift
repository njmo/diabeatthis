import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct GlanceWidgetRefresh {
    public struct Response {
        public let status: Int
        public let data: Data
        public init(status: Int,data: Data) { self.status=status;self.data=data }
    }
    public typealias Requester = (URLRequest) async throws -> Response
    /// The extension never accepts an admission URL or APNs topic from preferences.
    public static let productionProject = "diabeatthis-e634c"
    public static let admissionURL = admissionURL(project: productionProject)!
    public static func admissionURL(project: String) -> URL? {
        guard project.range(of: "^[a-z][a-z0-9-]{4,28}[a-z0-9]$", options: .regularExpression) != nil else { return nil }
        return URL(string: "https://europe-west1-\(project).cloudfunctions.net/checkAppleGlucoseWidgetV1")
    }
    /// The build selects one Firebase project in all app/extension Info.plists.
    /// Never select a destination from account settings or a push payload.
    public static func configuredProject(bundle: Bundle = .main) -> String? {
        guard let project = bundle.object(forInfoDictionaryKey: "GlanceFirebaseProjectId") as? String,
              admissionURL(project: project) != nil else { return nil }
        return project
    }
    private let project: String
    private let request: Requester
    private let nowMs: () -> Int64

    public init(request: @escaping Requester, project: String = GlanceWidgetRefresh.productionProject,
                nowMs: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.request=request;self.nowMs=nowMs;self.project=project
    }

    private enum Admission { case allowed, denied, unavailable }
    private func admission(_ credential: GlanceWidgetCredentials) async -> Admission {
        guard credential.project == project, let endpoint = Self.admissionURL(project: project) else { return .denied }
        var check=URLRequest(url:endpoint,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:5)
        check.httpMethod="POST"
        check.setValue("Bearer " + credential.grant,forHTTPHeaderField:"Authorization")
        do {
            let response=try await request(check)
            if response.status==403 { return .denied }
            guard response.status==200,response.data.count<=128,
                  let json=try JSONSerialization.jsonObject(with:response.data) as? [String:Bool],
                  json==["allowed":true] else { return .unavailable }
            return .allowed
        } catch { return .unavailable }
    }

    /// Check membership before and after one read-only GET. Revocation between
    /// the last check and publication cannot be prevented by remote systems;
    /// the shared local generation is fenced on every write.
    public func run(credential: GlanceWidgetCredentials, stillCurrent: @escaping () -> Bool,
                    publish: (GlanceSnapshot) throws -> Bool, onDenied: () throws -> Void) async {
        let started=DispatchTime.now().uptimeNanoseconds
        func allowed() -> Bool { !Task.isCancelled && DispatchTime.now().uptimeNanoseconds - started < 23_000_000_000 && credential.valid(nowMs:nowMs()) && stillCurrent() }
        guard credential.project == project, allowed(),let source=credential.nightscoutRequest() else { return }
        let first=await admission(credential)
        guard allowed() else { return }
        if first == .denied { try? onDenied();return }
        guard first == .allowed else { return }
        do {
            let response=try await request(source)
            guard allowed(), response.status==200,
                  let reading=GlanceSnapshot.fromNightscout(response.data,nowMs:nowMs()) else { return }
            let second=await admission(credential)
            guard allowed() else { return }
            if second == .denied { try? onDenied();return }
            guard second == .allowed else { return }
            _ = try publish(reading)
        } catch { /* Keep original freshness on transient failure; no diagnostics with URLs. */ }
    }
}

#if os(iOS) || os(watchOS) || os(macOS)
private final class NoGlanceRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

public extension GlanceWidgetRefresh {
    static func ephemeralRequest(_ request: URLRequest) async throws -> Response {
        let configuration=URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest=request.timeoutInterval
        configuration.timeoutIntervalForResource=request.timeoutInterval
        configuration.httpShouldSetCookies=false
        configuration.urlCache=nil
        let session=URLSession(configuration:configuration,delegate:NoGlanceRedirects(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (bytes,response)=try await session.bytes(for:request)
        guard let http=response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var result=Data()
        let limit=request.httpMethod=="POST" ? 128 : 262_144
        for try await byte in bytes {
            guard result.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            result.append(byte)
        }
        return Response(status:http.statusCode,data:result)
    }
}
#endif
