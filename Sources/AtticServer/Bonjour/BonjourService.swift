import Foundation

/// What the server announces as `_attic._tcp` so the apps find it without an address:
/// an instance named after the server, pointing at its own `.local` name and HTTPS port.
struct BonjourService: Equatable, Sendable {
    static let serviceType = DNSMessage.Name(["_attic", "_tcp", "local"])
    static let allServices = DNSMessage.Name(["_services", "_dns-sd", "_udp", "local"])

    /// "Smith Family Attic (intersect)": the host in it keeps two servers of the same name apart.
    var instance: String
    /// `intersect.local`, which the NAS or Mac already announces.
    var host: String
    var port: UInt16
    /// `key=value` strings: the server's ID, name and home address.
    var txt: [String]
    /// When nothing else announces the host name (it fell back to attic.local), the server
    /// answers for it too, with the address on the interface a question came in on.
    var answersForHost = false

    var instanceName: DNSMessage.Name { DNSMessage.Name([DNSMessage.label(self.instance)] + Self.serviceType.labels) }
    var hostName: DNSMessage.Name { DNSMessage.Name(dotted: self.host) }

    // RFC 6762 §10: two minutes for records naming a host, 75 minutes for the rest.
    static let hostTTL: UInt32 = 120
    static let otherTTL: UInt32 = 4500

    func records(address: [UInt8]?, ttl: UInt32? = nil) -> (ptr: DNSMessage.Record, srv: DNSMessage.Record, txt: DNSMessage.Record, a: DNSMessage.Record?) {
        let ptr = DNSMessage.Record(name: Self.serviceType, data: .ptr(self.instanceName), ttl: ttl ?? Self.otherTTL, isUnique: false)
        let srv = DNSMessage.Record(name: self.instanceName, data: .srv(port: self.port, target: self.hostName), ttl: ttl ?? Self.hostTTL, isUnique: true)
        let txt = DNSMessage.Record(name: self.instanceName, data: .txt(self.txt), ttl: ttl ?? Self.otherTTL, isUnique: true)
        let a = (self.answersForHost ? address : nil).map {
            DNSMessage.Record(name: self.hostName, data: .a($0), ttl: ttl ?? Self.hostTTL, isUnique: true)
        }
        return (ptr, srv, txt, a)
    }

    /// The unsolicited response sent when the service starts or changes; with a TTL of 0 it
    /// is the goodbye that tells caches to drop the records.
    func announcement(address: [UInt8]?, goodbye: Bool = false) -> [UInt8] {
        let records = self.records(address: address, ttl: goodbye ? 0 : nil)
        return DNSMessage.response(answers: [records.ptr, records.srv, records.txt] + [records.a].compactMap(\.self))
    }

    /// The answers to a query's questions, or nil when none of them are about this service.
    /// `address` is this server's address on the network the query came from.
    func response(to query: DNSMessage.Query, address: [UInt8]?, isLegacyUnicast: Bool = false) -> [UInt8]? {
        guard !query.isResponse else { return nil }
        let records = self.records(address: address)
        let all = [records.ptr, records.srv, records.txt] + [records.a].compactMap(\.self)
        var answers: [DNSMessage.Record] = []
        for question in query.questions {
            for record in all where record.answers(question) && !answers.contains(record) {
                answers.append(record)
            }
            // Service type enumeration (RFC 6763 §9).
            if question.name.matches(Self.allServices),
               question.type == DNSMessage.RecordType.ptr.rawValue || question.type == DNSMessage.RecordType.any.rawValue {
                let record = DNSMessage.Record(name: Self.allServices, data: .ptr(Self.serviceType), ttl: Self.otherTTL, isUnique: false)
                if !answers.contains(record) { answers.append(record) }
            }
        }
        guard !answers.isEmpty else { return nil }

        // What the asker will need next, so it needn't ask again (RFC 6763 §12).
        var additionals: [DNSMessage.Record] = []
        if answers.contains(records.ptr) { additionals += [records.srv, records.txt] }
        if answers.contains(records.srv) || additionals.contains(records.srv), let a = records.a { additionals.append(a) }
        additionals = additionals.filter { !answers.contains($0) }

        guard isLegacyUnicast else { return DNSMessage.response(answers: answers, additionals: additionals) }
        // A one-shot resolver isn't an mDNS cache: echo the question, keep TTLs short and
        // leave off the cache-flush bit (RFC 6762 §6.7).
        func legacy(_ record: DNSMessage.Record) -> DNSMessage.Record {
            var record = record
            record.ttl = min(record.ttl, 10)
            record.isUnique = false
            return record
        }
        return DNSMessage.response(
            id: query.id,
            questions: query.questions,
            answers: answers.map(legacy),
            additionals: additionals.map(legacy),
        )
    }
}
