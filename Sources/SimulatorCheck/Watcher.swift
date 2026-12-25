import Foundation
import Atem
import Simulation

/// A controller connection that keeps every state message it gets of the titles below, for checks to wait on.
final class Watcher {
	enum PrgI: Title { static let title = Message.Title(string: "PrgI") }
	enum PrvI: Title { static let title = Message.Title(string: "PrvI") }
	enum TrPs: Title { static let title = Message.Title(string: "TrPs") }
	enum TrSS: Title { static let title = Message.Title(string: "TrSS") }
	enum TMxP: Title { static let title = Message.Title(string: "TMxP") }
	enum FtbS: Title { static let title = Message.Title(string: "FtbS") }
	enum DskS: Title { static let title = Message.Title(string: "DskS") }
	enum DskP: Title { static let title = Message.Title(string: "DskP") }
	enum SSBP: Title { static let title = Message.Title(string: "SSBP") }
	enum SSSB: Title { static let title = Message.Title(string: "SSSB") }
	enum MPSp: Title { static let title = Message.Title(string: "MPSp") }
	enum VidM: Title { static let title = Message.Title(string: "VidM") }
	enum FMPP: Title { static let title = Message.Title(string: "FMPP") }
	enum FAIP: Title { static let title = Message.Title(string: "FAIP") }
	enum Time: Title { static let title = Message.Title(string: "Time") }
	enum TCCc: Title { static let title = Message.Title(string: "TCCc") }
	enum DCPV: Title { static let title = Message.Title(string: "DCPV") }
	enum DSTV: Title { static let title = Message.Title(string: "DSTV") }
	enum KKFP: Title { static let title = Message.Title(string: "KKFP") }
	enum KeFS: Title { static let title = Message.Title(string: "KeFS") }
	enum KeDV: Title { static let title = Message.Title(string: "KeDV") }
	enum InPr: Title { static let title = Message.Title(string: "InPr") }
	enum MPrp: Title { static let title = Message.Title(string: "MPrp") }
	enum MRPr: Title { static let title = Message.Title(string: "MRPr") }
	enum MRcS: Title { static let title = Message.Title(string: "MRcS") }
	enum RTMS: Title { static let title = Message.Title(string: "RTMS") }
	enum RTMR: Title { static let title = Message.Title(string: "RTMR") }
	enum RTMD: Title { static let title = Message.Title(string: "RTMD") }
	enum StRS: Title { static let title = Message.Title(string: "StRS") }
	enum SRST: Title { static let title = Message.Title(string: "SRST") }
	enum STAB: Title { static let title = Message.Title(string: "STAB") }
	enum FMLv: Title { static let title = Message.Title(string: "FMLv") }
	enum FDLv: Title { static let title = Message.Title(string: "FDLv") }
	enum FASP: Title { static let title = Message.Title(string: "FASP") }
	enum FASD: Title { static let title = Message.Title(string: "FASD") }
	enum FMTl: Title { static let title = Message.Title(string: "FMTl") }
	enum MPfe: Title { static let title = Message.Title(string: "MPfe") }
	enum CCdP: Title { static let title = Message.Title(string: "CCdP") }
	enum MPCS: Title { static let title = Message.Title(string: "MPCS") }
	enum RCPS: Title { static let title = Message.Title(string: "RCPS") }
	enum TlIn: Title { static let title = Message.Title(string: "TlIn") }
	enum TlSr: Title { static let title = Message.Title(string: "TlSr") }
	enum KACC: Title { static let title = Message.Title(string: "KACC") }
	// Commands the checks send.
	enum CACC: Title { static let title = Message.Title(string: "CACC") }
	enum CTMx: Title { static let title = Message.Title(string: "CTMx") }
	enum CSBP: Title { static let title = Message.Title(string: "CSBP") }
	enum CSSB: Title { static let title = Message.Title(string: "CSSB") }
	enum CKTp: Title { static let title = Message.Title(string: "CKTp") }
	enum CKDV: Title { static let title = Message.Title(string: "CKDV") }
	enum CKMs: Title { static let title = Message.Title(string: "CKMs") }
	enum CDsM: Title { static let title = Message.Title(string: "CDsM") }
	enum CMPS: Title { static let title = Message.Title(string: "CMPS") }
	enum CVdM: Title { static let title = Message.Title(string: "CVdM") }
	enum CMPP: Title { static let title = Message.Title(string: "CMPP") }
	enum CFIP: Title { static let title = Message.Title(string: "CFIP") }
	enum TiRq: Title { static let title = Message.Title(string: "TiRq") }
	enum CTCC: Title { static let title = Message.Title(string: "CTCC") }
	enum DCPC: Title { static let title = Message.Title(string: "DCPC") }
	enum DCSC: Title { static let title = Message.Title(string: "DCSC") }
	enum DSTR: Title { static let title = Message.Title(string: "DSTR") }
	enum SFKF: Title { static let title = Message.Title(string: "SFKF") }
	enum RFlK: Title { static let title = Message.Title(string: "RFlK") }
	enum RFKF: Title { static let title = Message.Title(string: "RFKF") }
	enum FCut: Title { static let title = Message.Title(string: "FCut") }
	enum RInL: Title { static let title = Message.Title(string: "RInL") }
	enum SMPS: Title { static let title = Message.Title(string: "SMPS") }
	enum CLMP: Title { static let title = Message.Title(string: "CLMP") }
	enum CFSP: Title { static let title = Message.Title(string: "CFSP") }
	enum RICE: Title { static let title = Message.Title(string: "RICE") }
	enum SRsv: Title { static let title = Message.Title(string: "SRsv") }
	enum SRcl: Title { static let title = Message.Title(string: "SRcl") }
	enum CTTp: Title { static let title = Message.Title(string: "CTTp") }
	enum FTSD: Title { static let title = Message.Title(string: "FTSD") }
	enum FTFD: Title { static let title = Message.Title(string: "FTFD") }
	enum FTDa: Title { static let title = Message.Title(string: "FTDa") }
	enum CPvI: Title { static let title = Message.Title(string: "CPvI") }
	enum DCut: Title { static let title = Message.Title(string: "DCut") }
	enum CTWp: Title { static let title = Message.Title(string: "CTWp") }
	enum TWpP: Title { static let title = Message.Title(string: "TWpP") }
	enum CTSt: Title { static let title = Message.Title(string: "CTSt") }
	enum DAut: Title { static let title = Message.Title(string: "DAut") }
	enum FtbC: Title { static let title = Message.Title(string: "FtbC") }
	enum FtbA: Title { static let title = Message.Title(string: "FtbA") }
	enum DDsA: Title { static let title = Message.Title(string: "DDsA") }
	enum CInL: Title { static let title = Message.Title(string: "CInL") }
	enum MSRc: Title { static let title = Message.Title(string: "MSRc") }
	enum MSlp: Title { static let title = Message.Title(string: "MSlp") }
	enum MAct: Title { static let title = Message.Title(string: "MAct") }
	enum CMPr: Title { static let title = Message.Title(string: "CMPr") }
	enum RcTM: Title { static let title = Message.Title(string: "RcTM") }
	enum StrR: Title { static let title = Message.Title(string: "StrR") }
	enum SFLN: Title { static let title = Message.Title(string: "SFLN") }
	enum Capt: Title { static let title = Message.Title(string: "Capt") }
	enum CSTL: Title { static let title = Message.Title(string: "CSTL") }
	enum CCmd: Title { static let title = Message.Title(string: "CCmd") }
	enum SMPC: Title { static let title = Message.Title(string: "SMPC") }
	enum AROC: Title { static let title = Message.Title(string: "AROC") }
	enum AROR: Title { static let title = Message.Title(string: "AROR") }
	enum AROP: Title { static let title = Message.Title(string: "AROP") }
	enum SMPA: Title { static let title = Message.Title(string: "SMPA") }
	enum CMPA: Title { static let title = Message.Title(string: "CMPA") }
	enum InMp: Title { static let title = Message.Title(string: "InMp") }
	enum MPAS: Title { static let title = Message.Title(string: "MPAS") }
	enum MPSS: Title { static let title = Message.Title(string: "MPSS") }
	enum CLdP: Title { static let title = Message.Title(string: "CLdP") }
	enum LdPr: Title { static let title = Message.Title(string: "LdPr") }
	enum FMMT: Title { static let title = Message.Title(string: "FMMT") }
	enum TlMe: Title { static let title = Message.Title(string: "TlMe") }
	enum CKfT: Title { static let title = Message.Title(string: "CKfT") }
	enum KBfT: Title { static let title = Message.Title(string: "KBfT") }
	enum KeBP: Title { static let title = Message.Title(string: "KeBP") }
	enum FEna: Title { static let title = Message.Title(string: "FEna") }
	enum CFAO: Title { static let title = Message.Title(string: "CFAO") }
	enum FMAO: Title { static let title = Message.Title(string: "FMAO") }
	enum CFEP: Title { static let title = Message.Title(string: "CFEP") }
	enum FIEP: Title { static let title = Message.Title(string: "FIEP") }
	enum auSE: Title { static let title = Message.Title(string: "auSE") }
	enum CXSS: Title { static let title = Message.Title(string: "CXSS") }
	enum CXCP: Title { static let title = Message.Title(string: "CXCP") }
	enum RXSS: Title { static let title = Message.Title(string: "RXSS") }
	enum RXCP: Title { static let title = Message.Title(string: "RXCP") }
	enum CPgI: Title { static let title = Message.Title(string: "CPgI") }
	enum auSS: Title { static let title = Message.Title(string: "auSS") }
	enum FTDE: Title { static let title = Message.Title(string: "FTDE") }
	enum SCPS: Title { static let title = Message.Title(string: "SCPS") }

	private let lock = NSLock()
	private var received = [String: [[UInt8]]]()
	private var controller: Controller!

	init() throws {
		controller = try Controller(forSwitcherAt: "127.0.0.1") { [self] switcher in
			record(PrgI.self, switcher); record(PrvI.self, switcher); record(TlIn.self, switcher); record(TlSr.self, switcher); record(TrPs.self, switcher); record(TrSS.self, switcher)
			record(TMxP.self, switcher); record(FtbS.self, switcher); record(DskS.self, switcher); record(DskP.self, switcher); record(SSBP.self, switcher); record(SSSB.self, switcher); record(MPSp.self, switcher); record(VidM.self, switcher); record(FMPP.self, switcher); record(FAIP.self, switcher); record(Time.self, switcher); record(TCCc.self, switcher); record(DCPV.self, switcher); record(DSTV.self, switcher); record(KKFP.self, switcher); record(KeFS.self, switcher); record(KeDV.self, switcher); record(InPr.self, switcher)
			record(MPrp.self, switcher); record(MRPr.self, switcher); record(MRcS.self, switcher)
			record(RTMS.self, switcher); record(RTMR.self, switcher); record(RTMD.self, switcher)
			record(StRS.self, switcher); record(SRST.self, switcher); record(STAB.self, switcher)
			record(MPAS.self, switcher); record(InMp.self, switcher); record(AROP.self, switcher)
			record(FI2P.self, switcher); 			record(vsDp.self, switcher); record(vscR.self, switcher); record(vspg.self, switcher); record(InVs.self, switcher)
			record(RIMs.self, switcher); record(RILo.self, switcher); record(RIMd.self, switcher); record(RSDs.self, switcher); record(RSis.self, switcher); record(RSpr.self, switcher)
			record(FMLv.self, switcher); record(FDLv.self, switcher); record(FASP.self, switcher); record(FASD.self, switcher); record(FMTl.self, switcher); record(MPfe.self, switcher); record(CCdP.self, switcher); record(MPCS.self, switcher); record(RCPS.self, switcher)
			record(KBfT.self, switcher); record(KeBP.self, switcher); record(FEna.self, switcher); record(FMAO.self, switcher); record(FIEP.self, switcher); record(auSE.self, switcher); record(auSS.self, switcher); record(FTDE.self, switcher)
			record(RXSS.self, switcher); record(RXCP.self, switcher); record(KACC.self, switcher)
			record(LdPr.self, switcher); record(TWpP.self, switcher); record(FMMT.self, switcher); record(TlMe.self, switcher)
		}
	}

	private func record<T: Title>(_: T.Type, _ switcher: ControllerConnection) {
		switcher.when { [self] (message: Raw<T>) in
			lock.withLock { received[T.title.description, default: []].append(message.data) }
		}
	}

	func send<T: Title>(_: T.Type, _ data: [UInt8]) {
		controller.send(message: Raw<T>(data))
	}

	func uploadClipFrame(clip: UInt16, frame: UInt16, data: Data, uncompressedSize: UInt32) {
		controller.uploadClipFrame(clip: clip, frame: frame, data: data, uncompressedSize: uncompressedSize)
	}

	/// Every message of `title` received so far, oldest first.
	func messages(_ title: String) -> [[UInt8]] {
		lock.withLock { received[title] ?? [] }
	}

	/// The latest message of `title` whose first byte (mix effect, keyer …) is `index`.
	func latest(_ title: String, index: UInt8 = 0) -> [UInt8]? {
		messages(title).last { $0.first == index }
	}

	/// Polls until `condition` holds, failing the check after `seconds`.
	func wait(_ seconds: Double, _ what: @autoclosure () -> String, until condition: () -> Bool) {
		let deadline = Date() + seconds
		while !condition() {
			if Date() > deadline { check(false, what()) }
			Thread.sleep(forTimeInterval: 0.01)
		}
	}
}

