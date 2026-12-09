import Foundation

/// A named point in the model that a laser reading can run between.
public enum FeatureRef: Codable, Sendable, Hashable {
    case wallStart(WallID)
    case wallEnd(WallID)
    case wallMidpoint(WallID)
    case openingCentre(OpeningID)
    case openingEdge(OpeningID, atStart: Bool)
    /// A corner of the room's floor outline, by index.
    case roomCorner(RoomID, index: Int)

    public var wallID: WallID? {
        switch self {
        case .wallStart(let w), .wallEnd(let w), .wallMidpoint(let w): w
        default: nil
        }
    }

    public var openingID: OpeningID? {
        switch self {
        case .openingCentre(let o), .openingEdge(let o, _): o
        default: nil
        }
    }
}

public enum OpeningDimension: String, Codable, Sendable {
    case width, height, sill
}

/// What a laser reading is measuring.
public enum MeasurementTarget: Codable, Sendable, Hashable {
    /// Inside-corner to inside-corner along one wall.
    case wallLength(WallID)
    /// A corner-to-corner diagonal, used to pin down the room's squareness.
    case diagonal(from: FeatureRef, to: FeatureRef)
    case ceilingHeight(RoomID)
    /// Height straight up to the highest point of a sloped or cathedral ceiling.
    case ridgeHeight(RoomID)
    /// Height to the ceiling at a named point, for working out a slope.
    case ceilingHeightAt(RoomID, FeatureRef)
    /// Thickness of a wall, normally read at a door jamb.
    case wallThickness(WallID, atOpening: OpeningID?)
    case openingDimension(OpeningID, OpeningDimension)
    /// Anything else, between two named features.
    case pointToPoint(from: FeatureRef, to: FeatureRef)

    /// Identifies *what* is being measured, so two readings of the same thing can be
    /// recognised as such.
    ///
    /// Distinct from the solver's `scalarKey`, which deliberately groups only the scalars it
    /// handles before the position solve and lumps everything else together.
    public var identityKey: String {
        switch self {
        case .wallLength(let w): "wallLength/\(w)"
        case .diagonal(let a, let b): "diagonal/\(min("\(a)", "\(b)"))/\(max("\(a)", "\(b)"))"
        case .ceilingHeight(let r): "ceiling/\(r)"
        case .ridgeHeight(let r): "ridge/\(r)"
        case .ceilingHeightAt(let r, let f): "ceilingAt/\(r)/\(f)"
        case .wallThickness(let w, let side): "thickness/\(w)/\(side)"
        case .openingDimension(let o, let d): "opening/\(o)/\(d.rawValue)"
        case .pointToPoint(let a, let b): "point/\(min("\(a)", "\(b)"))/\(max("\(a)", "\(b)"))"
        }
    }

    public var primaryWallID: WallID? {
        switch self {
        case .wallLength(let w): w
        case .wallThickness(let w, _): w
        case .diagonal(let a, let b), .pointToPoint(let a, let b): a.wallID ?? b.wallID
        case .ceilingHeightAt(_, let f): f.wallID
        default: nil
        }
    }

    public var primaryOpeningID: OpeningID? {
        switch self {
        case .openingDimension(let o, _): o
        case .wallThickness(_, let o): o
        case .diagonal(let a, let b), .pointToPoint(let a, let b): a.openingID ?? b.openingID
        default: nil
        }
    }

    /// Short machine-readable kind, used in LLM payloads.
    public var kindToken: String {
        switch self {
        case .wallLength: "wall_length"
        case .diagonal: "diagonal"
        case .ceilingHeight: "ceiling_height"
        case .ridgeHeight: "ridge_height"
        case .ceilingHeightAt: "ceiling_height_at"
        case .wallThickness: "wall_thickness"
        case .openingDimension: "opening_dimension"
        case .pointToPoint: "point_to_point"
        }
    }
}

public enum MeasurementStatus: String, Codable, Sendable, CaseIterable {
    /// A task exists but no reading has been taken.
    case pending
    /// A reading exists and has been confirmed by the user, but not yet solved into the model.
    case taken
    /// The reading took part in the most recent correction solve.
    case applied
    /// Excluded by the user, or flagged as a likely mis-measurement.
    case rejected
}

public enum MeasurementAuthor: String, Codable, Sendable {
    case llm, user
}

/// The units the meter's screen was showing.
public enum MeterUnit: String, Codable, Sendable, CaseIterable {
    case metres, feet, inches, feetAndInches

    public func toMetres(_ value: Double) -> Double {
        switch self {
        case .metres: value
        case .feet, .feetAndInches: Length.fromFeet(value)
        case .inches: Length.fromInches(value)
        }
    }
}

/// A single laser reading, from the task that asked for it through to the value used.
public struct Measurement: Codable, Sendable, Identifiable {
    public var id: MeasurementID
    public var target: MeasurementTarget
    /// Plain-language instruction shown to the user, e.g.
    /// "North wall, inside corner to inside corner, at about waist height."
    public var instruction: String
    public var status: MeasurementStatus
    public var createdBy: MeasurementAuthor
    public var createdAt: Date
    /// Priority from the LLM task list; lower sorts first.
    public var priority: Int

    /// Relative path of the photo of the meter's screen.
    public var photoFilename: String?
    /// Raw text that recognition returned.
    public var ocrText: String?
    /// Value parsed from the photo, in metres, before the user confirmed it.
    public var ocrValue: Double?
    public var ocrConfidence: Double?
    /// Which recognizer produced `ocrValue`.
    public var ocrSource: OCRSource?
    /// The units read off the screen.
    public var ocrUnit: MeterUnit?

    /// The value the user accepted, in metres. This is what the solver uses.
    public var confirmedValue: Double?
    /// The reference-edge setting in force when the reading was taken.
    public var referenceEdgeAtCapture: ReferenceEdge?
    /// Correction already folded into `confirmedValue` for the reference edge, metres.
    public var referenceEdgeOffsetApplied: Double

    /// Residual from the last solve: measured minus modelled, metres.
    public var residual: Double?
    /// Set when the solver judged this reading inconsistent with the others.
    public var conflictNote: String?
    public var userNote: String?

    public init(
        id: MeasurementID = ID(),
        target: MeasurementTarget,
        instruction: String,
        status: MeasurementStatus = .pending,
        createdBy: MeasurementAuthor = .user,
        createdAt: Date = Date(),
        priority: Int = 100,
        photoFilename: String? = nil,
        ocrText: String? = nil,
        ocrValue: Double? = nil,
        ocrConfidence: Double? = nil,
        ocrSource: OCRSource? = nil,
        ocrUnit: MeterUnit? = nil,
        confirmedValue: Double? = nil,
        referenceEdgeAtCapture: ReferenceEdge? = nil,
        referenceEdgeOffsetApplied: Double = 0,
        residual: Double? = nil,
        conflictNote: String? = nil,
        userNote: String? = nil
    ) {
        self.id = id
        self.target = target
        self.instruction = instruction
        self.status = status
        self.createdBy = createdBy
        self.createdAt = createdAt
        self.priority = priority
        self.photoFilename = photoFilename
        self.ocrText = ocrText
        self.ocrValue = ocrValue
        self.ocrConfidence = ocrConfidence
        self.ocrSource = ocrSource
        self.ocrUnit = ocrUnit
        self.confirmedValue = confirmedValue
        self.referenceEdgeAtCapture = referenceEdgeAtCapture
        self.referenceEdgeOffsetApplied = referenceEdgeOffsetApplied
        self.residual = residual
        self.conflictNote = conflictNote
        self.userNote = userNote
    }

    /// Readings the solver should use: confirmed, and not rejected.
    public var isUsable: Bool {
        confirmedValue != nil && status != .rejected && status != .pending
    }
}

public enum OCRSource: String, Codable, Sendable {
    /// On-device `Vision` text recognition. Always costs $0.
    case onDeviceVision
    /// A vision model via OpenRouter.
    case visionLLM
    /// Typed in by hand.
    case manual
}
