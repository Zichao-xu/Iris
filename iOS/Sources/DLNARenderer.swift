import Foundation
import Network

private final class DeviceXML: NSObject, XMLParserDelegate {
    var playbackState = ""
    var name = "", service = "", control = "", transport = ""
    private var value = ""
    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String:String]) {
        value = ""
        if element == "service" { service = ""; control = "" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { value += string }
    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch element {
        case "CurrentTransportState": playbackState = text
        case "friendlyName" where name.isEmpty: name = text
        case "serviceType": service = text
        case "controlURL": control = text
        case "service" where service.hasPrefix("urn:schemas-upnp-org:service:AVTransport:"): transport = control
        default: break
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct DLNARenderer {
    let name: String
    let peer: IPv4Address
    let local: String
    private let control: URL
    private static let service = "urn:schemas-upnp-org:service:AVTransport:1"
    private static let http: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    // A directed SSDP request works without subscribing to multicast groups.
    static func find(_ input: String) async throws -> Self {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let direct = text.hasPrefix("http://") ? URL(string: text) : nil
        let host = direct?.host ?? text
        guard let peer = IPv4Address(host), peer.debugDescription == host else { throw URLError(.badURL) }
        let ip = peer.rawValue
        var allowed = ip[0] == 10 || (ip[0] == 172 && (16...31).contains(ip[1])) ||
            (ip[0] == 192 && ip[1] == 168) || (ip[0] == 169 && ip[1] == 254)
        #if targetEnvironment(simulator)
        allowed = allowed || peer == .loopback
        #endif
        guard allowed else { throw URLError(.badURL) }
        let description: URL
        let udp = NWConnection(host: .ipv4(peer), port: 1900, using: .udp)
        udp.start(queue: .global())
        defer { udp.cancel() }
        let deadline = ContinuousClock.now + .seconds(5)
        while udp.state != .ready {
            try Task.checkCancellation()
            if ContinuousClock.now >= deadline { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard case let .hostPort(.ipv4(address), _) = udp.currentPath?.localEndpoint else { throw URLError(.notConnectedToInternet) }
        let local = address.debugDescription.components(separatedBy: "%")[0]
        if let direct { description = direct }
        else {
            let query = "M-SEARCH * HTTP/1.1\r\nHOST: \(host):1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
            let timeout = Task { try await Task.sleep(for: .seconds(5)); udp.cancel() }
            defer { timeout.cancel() }
            let response: Data = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    udp.send(content: Data(query.utf8), completion: .idempotent)
                    udp.receiveMessage { bytes, _, _, _ in
                        if let bytes { continuation.resume(returning: bytes) }
                        else { continuation.resume(throwing: URLError(.cannotFindHost)) }
                    }
                }
            } onCancel: { udp.cancel() }
            let lines = String(decoding: response, as: UTF8.self).components(separatedBy: "\r\n")
            guard let line = lines.first(where: { $0.lowercased().hasPrefix("location:") }),
                  let url = URL(string: line.dropFirst(9).trimmingCharacters(in: .whitespaces)) else { throw URLError(.badServerResponse) }
            description = url
        }
        func matches(_ url: URL) -> Bool {
            url.scheme == "http" && url.host == host && url.user == nil && url.password == nil
        }
        guard matches(description) else { throw URLError(.badURL) }
        let (data, result) = try await http.data(from: description)
        guard (result as? HTTPURLResponse)?.statusCode == 200, data.count <= 1 << 20 else { throw URLError(.badServerResponse) }
        let xml = DeviceXML()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = xml
        guard parser.parse(), !xml.transport.isEmpty,
              let url = URL(string: xml.transport, relativeTo: description)?.absoluteURL, matches(url)
        else { throw URLError(.unsupportedURL) }
        return Self(name: xml.name.isEmpty ? host : xml.name, peer: peer, local: local, control: url)
    }

    func ended() async throws -> Bool {
        let data = try await command("GetTransportInfo")
        let xml = DeviceXML()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = xml
        return parser.parse() && ["STOPPED", "NO_MEDIA_PRESENT"].contains(xml.playbackState)
    }

    @discardableResult func command(_ action: String, _ arguments: String = "") async throws -> Data {
        var request = URLRequest(url: control)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(Self.service)#\(action)\"", forHTTPHeaderField: "SOAPAction")
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body><u:\(action) xmlns:u="\(Self.service)"><InstanceID>0</InstanceID>\(arguments)</u:\(action)></s:Body>
        </s:Envelope>
        """.utf8)
        let (data, response) = try await Self.http.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              String(decoding: data, as: UTF8.self).contains(action + "Response") else { throw URLError(.badServerResponse) }
        return data
    }
}
