import Foundation

/// Stores all relevant information to keep an ATEM connection alive.
///
/// Used internally by ``Controller`` and ``Switcher`` objects to decide how to interprete incoming packets and construct new outgoing packets.
public class ConnectionState { // TODO: Make this a struct?
	/// Received packet id's. Contains all the packets that should still be acknowledged
	var lastRead📦ID: UInt16? {
		didSet {
			if lastRead📦ID != nil { lastRead📦needsConfirmation = true }
		}
	}
	var lastRead📦needsConfirmation = false
	/// Packets that came in before an earlier one did, by number
	var unread📦s = [UInt16: Packet]()
	
	/// The id of the last packet that was sent from this connection
	var lastSent📦ID: UInt16 = 0
	
	/// List of packets that are ready to be sent, ordered by packet number.
	/// - Attention: adding packets to this list in the wrong order, may cause them never to be sent.
	private var packetOutBox = [SerialPacket]()
	
	// List of messages that should be sent
	private var messageOutBox = [UInt8]()
	private var messageOutBoxPages = [Int]()
	
	/// The id of the connection. At the initial connection phase this ID is temporarily set. After this phase a permanent ID is assigned.
	private(set) var id: UID

	init(id: UID) {
		self.id = id
	}
	
	/// Largest packet Blackmagic's software accepts, header included. It ignores a longer one, and with it everything after.
	static let largestPacket = 1420

	/// How far packet number `a` is past `b`: negative when it's older. Numbers have 15 bits and start again at 0.
	private static func distance(from b: UInt16, to a: UInt16) -> Int {
		let ahead = Int((a &- b) & 0x7fff)
		return ahead < 0x4000 ? ahead : ahead - 0x8000
	}

	/// Interprets data and returns the new messages it contains in sequential order
	func parse(_ packet: Packet) -> [ArraySlice<UInt8>] {
		// Drops only what the other side says it has: an acknowledgement can arrive twice, or late.
		if let acknowledgedID = packet.acknowledgement {
			packetOutBox.removeAll { Self.distance(from: acknowledgedID, to: $0.number) <= 0 }
		}
		// Packets with messages should have a number
		// So messages within unnumbered packets are discarded
		guard let packetID = packet.number else { return [] }
		if packet.isConnect {
			packetOutBox.removeAll()
			unread📦s.removeAll()
			lastRead📦ID = packetID
			return []
		}
		// The first packet of a connection has number 1.
		let lastRead = lastRead📦ID ?? 0
		let ahead = Self.distance(from: lastRead, to: packetID)
		guard ahead > 0 else {
			lastRead📦needsConfirmation = true
			return []
		}
		if packetID == 1 { id = packet.connectionUID }
		unread📦s[packetID] = packet
		var next = (lastRead + 1) & 0x7fff
		var messagesToReadNow = [ArraySlice<UInt8>]()
		while let packet = unread📦s.removeValue(forKey: next) {
			messagesToReadNow += packet.messages
			lastRead📦ID = next
			next = (next + 1) & 0x7fff
		}
		return messagesToReadNow
	}

	func send(message: [UInt8], asSeparatePackage needsSeparatepackage: Bool = false) {
		// Messages share a packet until it's full.
		let packetSize = messageOutBox.count - (messageOutBoxPages.last ?? 0)
		if needsSeparatepackage || (packetSize > 0 && headerLength + packetSize + message.count > Self.largestPacket) {
			messageOutBoxPages.append(messageOutBox.count)
		}
		messageOutBox.append(contentsOf: message)
	}

	/// Sends a message given as its 4-letter title and the bytes after it.
	public func send(title: String, data: [UInt8]) {
		send(message: UInt16(data.count + 8).bytes + [0, 0] + Array(title.utf8) + data)
	}

	/// Sends the specified message.
	///
	/// - Parameter message: A message that can be serialized
	/// - Parameter needsSeparatePackage: Indicates the need to create a new package when transmitting this message over the network
	///
	/// Messages are sent in packages. One packet can contain multiple messages. Only use this method when you explicitly need to send your messages in a new packet. Otherwise use
	public func send(_ message: SerializableMessage, asSeparatePackage needsSeparatePackage: Bool = false) {
		send(message: message.serialize(), asSeparatePackage: needsSeparatePackage)
	}
	
	/// Returns old packets that aren't acknowledged yet together with new packets
	func assembleOutgoingPackets() -> [SerialPacket] {
		let acknowledgementNumber: UInt16?
		if lastRead📦needsConfirmation {
			acknowledgementNumber = lastRead📦ID
			lastRead📦needsConfirmation = false
		} else {
			acknowledgementNumber = nil
		}
		var newPackets = [SerialPacket]()
		newPackets.reserveCapacity(messageOutBoxPages.count+1)
		var startIndex = 0
		for endIndex in messageOutBoxPages + [messageOutBox.endIndex] {
			lastSent📦ID = (lastSent📦ID + 1) % 0b1000_0000_0000_0000
			newPackets.append(SerialPacket(connectionUID: id, data: messageOutBox[startIndex..<endIndex], number: lastSent📦ID, acknowledgement: acknowledgementNumber))
			startIndex = endIndex
		}
		messageOutBox.removeAll(keepingCapacity: true)
		messageOutBoxPages.removeAll(keepingCapacity: true)
		let result = packetOutBox + newPackets
		for index in newPackets.indices {
			newPackets[index].makeRetransmission()
		}
		packetOutBox.append(contentsOf: newPackets)
		return result
	}

	static func id(firstBit: Bool) -> UID {
		let randomNumber = UInt32.random(in: 0 ..< UInt32(UInt16.max))
		let  firstByte = UInt8((randomNumber & 0x0700) >> 8)
		let secondByte = UInt8( randomNumber & 0x00FF)
		if firstBit {
			return [firstByte | 0b10000000, secondByte]
		} else {
			return [firstByte & 0b01111111, secondByte]
		}
	}
}
