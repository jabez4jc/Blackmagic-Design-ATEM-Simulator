#if canImport(dnssd)
import dnssd
#endif

/// Advertises the simulator on the local network the way ATEM switchers do, so apps that list switchers
/// (ATEM Software Control's "ATEM Switchers on Network", Swift-Atem's `AtemBrowser`) can discover it.
/// The advertisement lasts as long as this object.
///
/// Switchers register a Bonjour `_blackmagic._tcp` service on port 9910 with `class=AtemSwitcher` in the TXT record;
/// the other keys are the ones ATEM Software Control and Swift-Atem read.
public final class Advertisement {
#if canImport(dnssd)
	private var service: DNSServiceRef?

	/// - Parameter uniqueID: Distinguishes this switcher from others; keep it stable for the same model.
	public init(model: SwitcherModel, uniqueID: String) throws {
		let txt = Self.txtRecord([
			("txtvers", "1"),
			("class", "AtemSwitcher"),
			("name", model.name),
			("device name", "\(model.name) Simulator"),
			("protocol version", model.protocolVersion),
			("release version", model.firmware),
			("unique id", uniqueID),
		])
		let error = txt.withUnsafeBytes { bytes in
			DNSServiceRegister(&service, 0, 0, "\(model.name) Simulator", "_blackmagic._tcp", nil, nil,
			                   UInt16(9910).bigEndian, UInt16(bytes.count), bytes.baseAddress, nil, nil)
		}
		guard error == kDNSServiceErr_NoError else { throw AdvertisementError(code: error) }
	}

	deinit {
		DNSServiceRefDeallocate(service)
	}
#else
	// ponytail: no Bonjour off Apple platforms yet; ATEM Software Control connects by IP address. Windows has DnsServiceRegister.
	public init(model: SwitcherModel, uniqueID: String) throws { throw AdvertisementError(code: -1) }
#endif

	/// A DNS TXT record: each entry is a length byte followed by `key=value`.
	static func txtRecord(_ entries: [(String, String)]) -> [UInt8] {
		entries.flatMap { key, value -> [UInt8] in
			let entry = Array("\(key)=\(value)".utf8.prefix(255))
			return [UInt8(entry.count)] + entry
		}
	}

	/// A stable unique id for `model`: a 64-bit FNV-1a hash of the install's random id and the model name, in hex.
	public static func uniqueID(install: String, model: SwitcherModel) -> String {
		var hash: UInt64 = 0xcbf2_9ce4_8422_2325
		for byte in "\(install) \(model.name)".utf8 {
			hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
		}
		return String(hash, radix: 16)
	}
}

public struct AdvertisementError: Error, CustomStringConvertible {
	public let code: Int32
	public var description: String {
		code == -1 ? "Bonjour advertising isn't available on this platform" : "Bonjour advertising failed (DNSServiceErrorType \(code))"
	}
}
