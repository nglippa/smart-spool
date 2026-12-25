import Foundation

public enum PrinterState: String, Sendable, Codable {
    case idle, busy, printing, paused, finished, stopped, error, attention, ready, unknown

    public var title: String {
        switch self {
        case .idle: "Idle"
        case .busy: "Busy"
        case .printing: "Printing"
        case .paused: "Paused"
        case .finished: "Finished"
        case .stopped: "Stopped"
        case .error: "Error"
        case .attention: "Needs attention"
        case .ready: "Ready"
        case .unknown: "Unknown"
        }
    }
}

public struct PrinterStatus: Sendable, Equatable {
    public var state: PrinterState
    public var jobID: Int?
    /// 0 to 1.
    public var progress: Double?
    public var timeRemaining: Int?
    public var timePrinting: Int?
    public var fileName: String?
    /// The printer's own estimate of the filament the file needs, when it reports one.
    public var estimatedGrams: Double?
    public var layer: Int?

    public init(
        state: PrinterState, jobID: Int? = nil, progress: Double? = nil, timeRemaining: Int? = nil,
        timePrinting: Int? = nil, fileName: String? = nil, estimatedGrams: Double? = nil, layer: Int? = nil
    ) {
        self.state = state
        self.jobID = jobID
        self.progress = progress
        self.timeRemaining = timeRemaining
        self.timePrinting = timePrinting
        self.fileName = fileName
        self.estimatedGrams = estimatedGrams
        self.layer = layer
    }
}

/// Reading a printer. No implementation can control one.
public protocol PrinterClient: Sendable {
    /// Used to test a connection.
    func info() async throws -> PrinterInfo
    func status() async throws -> PrinterStatus
}

extension Printer {
    public func client(secret: String) throws -> any PrinterClient {
        switch connection {
        case .prusaLink: try PrusaLinkClient(printer: self, secret: secret)
        case .flashforge: try FlashforgeClient(printer: self, secret: secret)
        }
    }
}

public struct PrinterInfo: Sendable, Equatable {
    public var firmware: String?
    public var model: String?
    public var serial: String?
    public var apiVersion: String?

    public init(firmware: String? = nil, model: String? = nil, serial: String? = nil, apiVersion: String? = nil) {
        self.firmware = firmware
        self.model = model
        self.serial = serial
        self.apiVersion = apiVersion
    }
}

public enum PrinterError: LocalizedError, Equatable {
    case invalidAddress
    case missingSecret
    case unreachable
    case unauthorized
    case notPrusaLink
    case unsupportedFirmware
    case badResponse(Int)
    case keychain(Int32)
    case missingSerialNumber
    case missingCheckCode
    case wrongSerialOrCheckCode
    case lanModeOff
    case notFlashforge

    public var errorDescription: String? {
        switch self {
        case .missingSerialNumber:
            "Enter the printer's serial number, including the SN at the start."
        case .missingCheckCode:
            "Enter the Printer ID shown on the printer's LAN Only screen."
        case .wrongSerialOrCheckCode:
            "The printer rejected the serial number or Printer ID. Compare both with the printer's screen; the serial number starts with SN."
        case .lanModeOff:
            "Turn on LAN-only mode on the printer, then try again."
        case .notFlashforge:
            "That address answered, but not like a Flashforge Adventurer 5M. Check the address."
        case .invalidAddress:
            "Enter the printer's address, such as 192.168.1.50 or printer.local."
        case .missingSecret:
            "Enter the password or API key shown on the printer."
        case .unreachable:
            "The printer did not answer. Check that it is switched on, on the same network, and that the address is right."
        case .unauthorized:
            "The printer rejected the password or API key. Check it on the printer's screen under Settings, Network, PrusaLink."
        case .notPrusaLink:
            "That address answered, but not like a PrusaLink printer. Check the address."
        case .unsupportedFirmware:
            "This printer's PrusaLink is too old for SmartSpool. Update the printer's firmware."
        case .badResponse(let code):
            "The printer sent an unexpected reply (code \(code)). Try again in a moment."
        case .keychain(let status):
            "The password could not be saved or read in the macOS Keychain (error \(status))."
        }
    }
}
