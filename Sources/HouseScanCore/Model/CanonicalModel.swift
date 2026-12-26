import Foundation

// MARK: - Identifiers

/// A stable, typed identifier. Phantom-typed so a wall ID can never be passed where a room ID belongs.
public struct ID<T>: Hashable, Codable, Sendable, CustomStringConvertible {
    public let raw: UUID
    public init(_ raw: UUID = UUID()) { self.raw = raw }
    public var description: String { raw.uuidString }

    public init(from decoder: any Decoder) throws {
        raw = try decoder.singleValueContainer().decode(UUID.self)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }
    /// Short form used in LLM payloads and SVG ids, e.g. `w-3f2a1b9c`.
    public func shortToken(prefix: String) -> String {
        "\(prefix)-\(raw.uuidString.lowercased().prefix(8))"
    }
}

public typealias WallID = ID<Wall>
public typealias RoomID = ID<Room>
public typealias LevelID = ID<Level>
public typealias OpeningID = ID<Opening>
public typealias MeasurementID = ID<Measurement>
public typealias FurnitureID = ID<FurnitureItem>
public typealias PhotoID = ID<RoomPhoto>

// MARK: - Project

public struct Project: Codable, Sendable, Identifiable {
    public var id: ID<Project>
    public var name: String
    public var createdAt: Date
    public var modifiedAt: Date
    public var settings: ProjectSettings
    public var levels: [Level]
    public var links: [InterRoomLink]
    /// Stairs and double-height spaces linking the levels.
    public var verticalConnections: [VerticalConnection]
    public var ledger: CostLedger
    /// Set once the user confirms their meter's reference-edge setting (one-time prompt).
    public var referenceEdgeConfirmed: Bool
    /// True for the built-in demonstration house.
    ///
    /// The app opens this when nothing has been surveyed yet, so the first screen shows what
    /// a finished survey looks like rather than an empty page. It is marked so the interface
    /// can say so plainly: figures that came from a fixture must never be mistaken for
    /// measurements of someone's actual house.
    public var isSample: Bool

    public init(
        id: HouseScanCore.ID<Project> = HouseScanCore.ID(),
        name: String,
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        settings: ProjectSettings = ProjectSettings(),
        levels: [Level] = [],
        links: [InterRoomLink] = [],
        verticalConnections: [VerticalConnection] = [],
        ledger: CostLedger = CostLedger(),
        referenceEdgeConfirmed: Bool = false,
        isSample: Bool = false
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.settings = settings
        self.levels = levels
        self.links = links
        self.verticalConnections = verticalConnections
        self.ledger = ledger
        self.referenceEdgeConfirmed = referenceEdgeConfirmed
        self.isSample = isSample
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(HouseScanCore.ID<Project>.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        modifiedAt = try c.decode(Date.self, forKey: .modifiedAt)
        settings = try c.decode(ProjectSettings.self, forKey: .settings)
        levels = try c.decode([Level].self, forKey: .levels)
        links = try c.decodeIfPresent([InterRoomLink].self, forKey: .links) ?? []
        verticalConnections = try c.decodeIfPresent(
            [VerticalConnection].self, forKey: .verticalConnections
        ) ?? []
        ledger = try c.decodeIfPresent(CostLedger.self, forKey: .ledger) ?? CostLedger()
        referenceEdgeConfirmed = try c.decodeIfPresent(Bool.self, forKey: .referenceEdgeConfirmed) ?? false
        isSample = try c.decodeIfPresent(Bool.self, forKey: .isSample) ?? false
    }

    public var allRooms: [Room] { levels.flatMap(\.rooms) }

    public func level(id: LevelID) -> Level? { levels.first { $0.id == id } }

    public func room(id: RoomID) -> Room? {
        for level in levels { if let r = level.rooms.first(where: { $0.id == id }) { return r } }
        return nil
    }

    public func levelContaining(roomID: RoomID) -> Level? {
        levels.first { $0.rooms.contains { $0.id == roomID } }
    }

    /// Every room that shares a wall or doorway with the given room.
    public func neighbours(of roomID: RoomID) -> [Room] {
        let ids = links.compactMap { link -> RoomID? in
            if link.roomA == roomID { return link.roomB }
            if link.roomB == roomID { return link.roomA }
            return nil
        }
        return Array(Set(ids)).compactMap { room(id: $0) }
    }

    public mutating func updateRoom(_ room: Room) {
        for li in levels.indices {
            if let ri = levels[li].rooms.firstIndex(where: { $0.id == room.id }) {
                levels[li].rooms[ri] = room
                modifiedAt = Date()
                return
            }
        }
    }
}

// MARK: - Settings

public enum UnitDisplay: String, Codable, Sendable, CaseIterable {
    case both, imperial, metric
    public var label: String {
        switch self {
        case .both: "Both (ft-in and cm)"
        case .imperial: "Feet and inches"
        case .metric: "Metric"
        }
    }
}

/// Which edge of the laser meter the reading is measured from.
public enum ReferenceEdge: String, Codable, Sendable, CaseIterable {
    /// Readings are from the back of the housing: the default on the Bosch DLR130K.
    case back
    /// Readings are from the front (tip) of the housing.
    case front

    public var label: String {
        switch self {
        case .back: "Back edge (default)"
        case .front: "Front edge"
        }
    }
}

/// Whether a project may send photographs away to have its rooms named.
public enum PhotoNamingConsent: String, Codable, Sendable {
    case notAsked, allowed, declined

    public var isAllowed: Bool { self == .allowed }
}

public struct ProjectSettings: Codable, Sendable {
    public var unitDisplay: UnitDisplay
    public var referenceEdge: ReferenceEdge
    /// Distance between the meter's two reference edges (housing length). Used when the
    /// edge in use differs from the edge the target geometry implies.
    public var meterBodyLength: Double
    public var models: TaskModelSelection
    public var budgetUSD: Double?
    /// Longest edge, in pixels, that photos are downscaled to before being sent to an LLM.
    public var photoDownscaleMaxDimension: Int
    /// Vision OCR confidence below which the app falls back to the vision LLM.
    public var ocrConfidenceThreshold: Double
    /// Whether photographs taken during a scan may be sent away to suggest room names.
    ///
    /// Asked once, per project, and never assumed: these are pictures of the inside of
    /// someone's house, and the rest of the app works entirely offline. Declining costs
    /// only the suggestion — naming by hand is unaffected.
    public var photoNaming: PhotoNamingConsent
    /// How well this particular house was built.
    ///
    /// Not a measurement setting: it describes the building, and it is the floor under every
    /// tolerance the app reports. A 1950s lath-and-plaster house and last year's extension
    /// deserve different numbers, and no instrument can tell them apart.
    public var construction: ConstructionErrorModel
    /// Whether a scan keeps photographs to lay on the walls. They never leave the device.
    public var photographsSurfaces: Bool
    /// The accuracy the user is aiming for, in metres. Walls wider than this are listed as
    /// needing work — unless the building itself is the limit, in which case they are not.
    public var accuracyTarget: Double

    public init(
        unitDisplay: UnitDisplay = .both,
        referenceEdge: ReferenceEdge = .back,
        meterBodyLength: Double = 0.145,
        models: TaskModelSelection = TaskModelSelection(),
        budgetUSD: Double? = nil,
        photoDownscaleMaxDimension: Int = 1024,
        ocrConfidenceThreshold: Double = 0.65,
        photoNaming: PhotoNamingConsent = .notAsked,
        construction: ConstructionErrorModel = .typical,
        accuracyTarget: Double = Length.fromInches(1),
        photographsSurfaces: Bool = true
    ) {
        self.unitDisplay = unitDisplay
        self.referenceEdge = referenceEdge
        self.meterBodyLength = meterBodyLength
        self.models = models
        self.budgetUSD = budgetUSD
        self.photoDownscaleMaxDimension = photoDownscaleMaxDimension
        self.ocrConfidenceThreshold = ocrConfidenceThreshold
        self.photoNaming = photoNaming
        self.construction = construction
        self.accuracyTarget = accuracyTarget
        self.photographsSurfaces = photographsSurfaces
    }

    /// Older saved projects have neither field.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        unitDisplay = try c.decodeIfPresent(UnitDisplay.self, forKey: .unitDisplay) ?? .both
        referenceEdge = try c.decodeIfPresent(ReferenceEdge.self, forKey: .referenceEdge) ?? .back
        meterBodyLength = try c.decodeIfPresent(Double.self, forKey: .meterBodyLength) ?? 0.145
        models = try c.decodeIfPresent(TaskModelSelection.self, forKey: .models)
            ?? TaskModelSelection()
        budgetUSD = try c.decodeIfPresent(Double.self, forKey: .budgetUSD)
        photoNaming = try c.decodeIfPresent(PhotoNamingConsent.self, forKey: .photoNaming) ?? .notAsked
        photoDownscaleMaxDimension = try c.decodeIfPresent(
            Int.self, forKey: .photoDownscaleMaxDimension) ?? 1024
        ocrConfidenceThreshold = try c.decodeIfPresent(
            Double.self, forKey: .ocrConfidenceThreshold) ?? 0.65
        construction = try c.decodeIfPresent(
            ConstructionErrorModel.self, forKey: .construction) ?? .typical
        accuracyTarget = try c.decodeIfPresent(Double.self, forKey: .accuracyTarget)
            ?? Length.fromInches(1)
        photographsSurfaces = try c.decodeIfPresent(
            Bool.self, forKey: .photographsSurfaces) ?? true
    }
}

// MARK: - Level

public struct Level: Codable, Sendable, Identifiable {
    public var id: LevelID
    public var name: String
    /// Floor elevation above the project datum, metres.
    public var elevation: Double
    public var defaultCeilingHeight: Double
    public var rooms: [Room]
    /// RoomPlan's `story` index this level came from, when known.
    public var storyIndex: Int?
    /// Identifier of the saved `ARWorldMap` for this level, if one has been stored.
    public var worldMapFilename: String?
    /// The maps saved from each visit, newest last. A later visit relocalises against one
    /// so its rooms land in the same coordinates. Optional so older projects still open.
    public var worldMaps: [SavedWorldMap]?

    public init(
        id: LevelID = ID(),
        name: String,
        elevation: Double = 0,
        defaultCeilingHeight: Double = 2.4384, // 8 ft
        rooms: [Room] = [],
        storyIndex: Int? = nil,
        worldMapFilename: String? = nil
    ) {
        self.id = id
        self.name = name
        self.elevation = elevation
        self.defaultCeilingHeight = defaultCeilingHeight
        self.rooms = rooms
        self.storyIndex = storyIndex
        self.worldMapFilename = worldMapFilename
    }

    public func wall(id: WallID) -> Wall? {
        for room in rooms { if let w = room.walls.first(where: { $0.id == id }) { return w } }
        return nil
    }

    public func roomContaining(wallID: WallID) -> Room? {
        rooms.first { $0.walls.contains { $0.id == wallID } }
    }
}

// MARK: - Room

/// Room category, mirroring `CapturedRoom.Section.Label` plus the extras a whole house needs.
public enum RoomCategory: String, Codable, Sendable, CaseIterable {
    case livingRoom, bedroom, bathroom, kitchen, diningRoom
    case hallway, closet, garage, basement, laundry, office, stairwell
    case unidentified

    public var displayName: String {
        switch self {
        case .livingRoom: "Living Room"
        case .bedroom: "Bedroom"
        case .bathroom: "Bathroom"
        case .kitchen: "Kitchen"
        case .diningRoom: "Dining Room"
        case .hallway: "Hallway"
        case .closet: "Closet"
        case .garage: "Garage"
        case .basement: "Basement"
        case .laundry: "Laundry"
        case .office: "Office"
        case .stairwell: "Stairwell"
        case .unidentified: "Room"
        }
    }
}

public struct Room: Codable, Sendable, Identifiable {
    public var id: RoomID
    public var name: String
    public var category: RoomCategory
    public var walls: [Wall]
    public var openings: [Opening]
    public var furniture: [FurnitureItem]
    public var photos: [RoomPhoto]
    public var measurements: [Measurement]
    public var reviews: [RoomReview]
    public var inventoryNotes: [InventoryNote]
    /// Relative path, inside the project package, of the immutable raw capture JSON.
    public var rawCaptureFilename: String?
    /// Relative path of the raw USDZ exported by RoomPlan, when captured.
    public var rawUSDZFilename: String?
    public var scannedAt: Date?
    /// How this room was placed relative to the rest of the level.
    public var placement: RoomPlacement
    /// The shape of the ceiling. Flat unless a reading or the user says otherwise.
    ///
    /// Filled in from the scan when the walls' tops show the slope (`CeilingReader`).
    /// RoomPlan reports some walls under a ridge as tall rectangles, and then it has to be
    /// measured or entered.
    public var ceiling: CeilingSurface?
    /// `true` when the floor is open to the level below, as in a stairwell or the lower part
    /// of a double-height space. Such a room gets no floor slab in the exports.
    public var floorIsOpen: Bool
    /// `true` when this room is the upper void of a double-height space whose floor belongs
    /// to the level below. It contributes walls but no floor and no separate area.
    public var isOpenToBelow: Bool
    /// Which AR coordinate frame the room was captured in. Rooms sharing one are already
    /// lined up with each other and must move together. Nil for rooms kept before this
    /// was recorded.
    public var captureFrameID: UUID?
    /// Where the floor was in that frame, metres. ARKit's zero is wherever the phone was
    /// when the session began — roughly chest height — not the floor.
    public var captureFloorHeight: Double?
    /// The floor's outline as RoomPlan drew it, in the level's plan. Empty when the capture
    /// had none; nil when the capture has not been read for it.
    public var scannedOutline: [Point2]?
    /// Set once walls the scanner drew along their visible face have been moved to the middle
    /// of the wall. Nil for rooms kept before the difference was known.
    public var wallsCentred: Bool?
    /// Photographs with known camera positions, for laying on the room's surfaces.
    public var surfaceFrames: [SurfaceFrame]?

    public init(
        id: RoomID = ID(),
        name: String,
        category: RoomCategory = .unidentified,
        walls: [Wall] = [],
        openings: [Opening] = [],
        furniture: [FurnitureItem] = [],
        photos: [RoomPhoto] = [],
        measurements: [Measurement] = [],
        reviews: [RoomReview] = [],
        inventoryNotes: [InventoryNote] = [],
        rawCaptureFilename: String? = nil,
        rawUSDZFilename: String? = nil,
        scannedAt: Date? = nil,
        placement: RoomPlacement = .init(),
        ceiling: CeilingSurface? = nil,
        floorIsOpen: Bool = false,
        isOpenToBelow: Bool = false
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.walls = walls
        self.openings = openings
        self.furniture = furniture
        self.photos = photos
        self.measurements = measurements
        self.reviews = reviews
        self.inventoryNotes = inventoryNotes
        self.rawCaptureFilename = rawCaptureFilename
        self.rawUSDZFilename = rawUSDZFilename
        self.scannedAt = scannedAt
        self.placement = placement
        self.ceiling = ceiling
        self.floorIsOpen = floorIsOpen
        self.isOpenToBelow = isOpenToBelow
    }

    public func wall(id: WallID) -> Wall? { walls.first { $0.id == id } }
    public func opening(id: OpeningID) -> Opening? { openings.first { $0.id == id } }

    public func openings(onWall wallID: WallID) -> [Opening] {
        openings.filter { $0.hostWallID == wallID }
    }

    /// The room's floor outline, taken from the corrected wall centrelines in order.
    ///
    /// Joining nearest wall ends goes astray in a room with many corners and gaps, and the
    /// loop then crosses itself or leaves out a closet. The scanner's own outline is used
    /// instead when it does, judged on the walls as scanned so that a correction of an inch
    /// cannot switch the room from one to the other.
    public var floorOutline: [Point2] {
        let loop = WallLoop.outline(of: walls)
        guard let scannedOutline, scannedOutline.count >= 3 else { return loop }
        let area = Polygon2.area(scannedOutline)
        let asScanned = Polygon2.area(WallLoop.outline(of: walls.map(\.raw.segment)))
        return Polygon2.isSimple(loop) && abs(asScanned - area) < 0.04 * area
            ? loop : scannedOutline
    }

    /// Between the inside faces of the walls, as a floor is measured.
    public var floorAreaSquareMetres: Double { Polygon2.area(insideFloorOutline) }

    /// The ceiling, falling back to a flat one at the scanned wall height.
    public var ceilingSurface: CeilingSurface {
        ceiling ?? .flat(height: scannedWallHeight)
    }

    /// Average of the corrected wall heights, as the scan reports them.
    public var scannedWallHeight: Double {
        guard !walls.isEmpty else { return 0 }
        return walls.map(\.current.height).reduce(0, +) / Double(walls.count)
    }

    /// The height to quote for the room as a whole: the eaves when the ceiling slopes.
    public var ceilingHeight: Double { ceilingSurface.eaveHeight }

    /// The highest point of the ceiling. Equal to `ceilingHeight` in a flat room.
    public var peakCeilingHeight: Double { ceilingSurface.peakHeight }

    public var hasCathedralCeiling: Bool { ceilingSurface.isCathedral }

    /// Enclosed volume, following the ceiling rather than assuming a box.
    public var volumeCubicMetres: Double {
        let outline = insideFloorOutline
        guard outline.count >= 3 else { return 0 }
        return Polygon2.area(outline) * ceilingSurface.averageHeight(over: outline)
    }

    /// Whether this room gets a floor slab in the exports.
    public var hasFloorSlab: Bool { !floorIsOpen && !isOpenToBelow }

    public var hasUnappliedMeasurements: Bool {
        measurements.contains { $0.status == .taken }
    }
}

public enum PlacementMethod: String, Codable, Sendable {
    /// Scanned in the same continuous AR session as its neighbour.
    case continuousSession
    /// Placed by relocalizing against a saved `ARWorldMap`.
    case worldMapRelocalization
    /// Placed by hand, matching a shared doorway or wall.
    case manualAlignment
    /// First room on the level: it defines the level's coordinate frame.
    case origin
}

public struct RoomPlacement: Codable, Sendable {
    public var method: PlacementMethod
    /// Rotation about the vertical axis applied to the raw capture, radians.
    public var rotation: Double
    /// Translation applied to the raw capture, metres, in the level frame.
    public var translation: Point2
    public var confident: Bool

    public init(
        method: PlacementMethod = .origin,
        rotation: Double = 0,
        translation: Point2 = .zero,
        confident: Bool = true
    ) {
        self.method = method
        self.rotation = rotation
        self.translation = translation
        self.confident = confident
    }
}

// MARK: - Wall

/// The geometry of a wall that corrections can change.
public struct WallGeometry: Hashable, Codable, Sendable {
    /// Start of the wall centreline, in the level frame.
    public var start: Point2
    /// End of the wall centreline.
    public var end: Point2
    public var height: Double
    public var thickness: Double

    public init(start: Point2, end: Point2, height: Double, thickness: Double = 0.1143) {
        self.start = start
        self.end = end
        self.height = height
        self.thickness = thickness
    }

    public var segment: Segment2 { Segment2(a: start, b: end) }
    public var length: Double { start.distance(to: end) }
    public var direction: Point2 { (end - start).normalized }
    public var midpoint: Point2 { (start + end) * 0.5 }
    /// Outward/inward normal of the wall plane.
    public var normal: Point2 { direction.perpendicular }
}

public struct Wall: Codable, Sendable, Identifiable {
    public var id: WallID
    /// Straight from the capture, never modified. Corrections are always re-runnable from this.
    public var raw: WallGeometry
    /// Result of the most recent correction solve, when one has been run.
    public var corrected: WallGeometry?
    /// RoomPlan's confidence in this surface.
    public var captureConfidence: CaptureConfidence
    /// Which edges RoomPlan considered fully observed; incomplete edges are weighted lower.
    public var incompleteEdges: Set<WallEdge>
    /// Human-facing compass-ish name, e.g. "North wall". Derived at import, editable.
    public var label: String
    /// Identifier of the surface in the raw capture, for tracing back.
    public var sourceIdentifier: UUID?

    public init(
        id: WallID = ID(),
        raw: WallGeometry,
        corrected: WallGeometry? = nil,
        captureConfidence: CaptureConfidence = .medium,
        incompleteEdges: Set<WallEdge> = [],
        label: String = "",
        sourceIdentifier: UUID? = nil
    ) {
        self.id = id
        self.raw = raw
        self.corrected = corrected
        self.captureConfidence = captureConfidence
        self.incompleteEdges = incompleteEdges
        self.label = label
        self.sourceIdentifier = sourceIdentifier
    }

    /// The geometry every export and view should use.
    public var current: WallGeometry { corrected ?? raw }

    /// Signed change in length produced by the correction.
    public var lengthDelta: Double? {
        guard let corrected else { return nil }
        return corrected.length - raw.length
    }

    public var isCorrected: Bool { corrected != nil }
}

public enum CaptureConfidence: String, Codable, Sendable, CaseIterable {
    case high, medium, low
    /// Relative trust placed in raw capture geometry by the solver.
    public var weightScale: Double {
        switch self {
        case .high: 1.0
        case .medium: 0.5
        case .low: 0.2
        }
    }
}

public enum WallEdge: String, Codable, Sendable, CaseIterable {
    case top, right, bottom, left
}

// MARK: - Openings

public enum OpeningKind: String, Codable, Sendable, CaseIterable {
    case door, window, opening

    public var displayName: String {
        switch self {
        case .door: "Door"
        case .window: "Window"
        case .opening: "Opening"
        }
    }
}

public struct Opening: Codable, Sendable, Identifiable {
    public var id: OpeningID
    public var kind: OpeningKind
    public var hostWallID: WallID
    /// Distance from the host wall's start to the centre of the opening, along the wall.
    public var offsetFromWallStart: Double
    public var width: Double
    public var height: Double
    /// Height of the bottom of the opening above the floor. 0 for most doors.
    public var sill: Double
    public var isOpen: Bool
    /// `true` when the opening was added or confirmed by the user rather than the capture.
    public var userConfirmed: Bool
    public var captureConfidence: CaptureConfidence
    public var sourceIdentifier: UUID?
    /// Which way a door swings, for the floor plan. Nil for windows and openings.
    public var swing: DoorSwing?

    public init(
        id: OpeningID = ID(),
        kind: OpeningKind,
        hostWallID: WallID,
        offsetFromWallStart: Double,
        width: Double,
        height: Double,
        sill: Double = 0,
        isOpen: Bool = false,
        userConfirmed: Bool = false,
        captureConfidence: CaptureConfidence = .medium,
        sourceIdentifier: UUID? = nil,
        swing: DoorSwing? = nil
    ) {
        self.id = id
        self.kind = kind
        self.hostWallID = hostWallID
        self.offsetFromWallStart = offsetFromWallStart
        self.width = width
        self.height = height
        self.sill = sill
        self.isOpen = isOpen
        self.userConfirmed = userConfirmed
        self.captureConfidence = captureConfidence
        self.sourceIdentifier = sourceIdentifier
        self.swing = swing
    }

    /// Offset expressed as a fraction of the host wall's length. Corrections preserve this.
    public func relativeOffset(wallLength: Double) -> Double {
        wallLength > 1e-9 ? offsetFromWallStart / wallLength : 0
    }
}

public struct DoorSwing: Codable, Sendable, Hashable {
    /// Hinge at the opening's start edge (`true`) or end edge (`false`), along the wall.
    public var hingeAtStart: Bool
    /// Opens towards the wall's normal direction (`true`) or against it.
    public var opensTowardsNormal: Bool
    public init(hingeAtStart: Bool = true, opensTowardsNormal: Bool = true) {
        self.hingeAtStart = hingeAtStart
        self.opensTowardsNormal = opensTowardsNormal
    }
}

// MARK: - Furniture

public struct FurnitureItem: Codable, Sendable, Identifiable {
    public var id: FurnitureID
    public var category: String
    /// Centre of the bounding box, in the level frame; `elevation` is above the floor.
    public var center: Point2
    public var elevation: Double
    /// Width (along the item's local X), height (up), depth (along local Z).
    public var dimensions: Point3
    /// Rotation about the vertical axis, radians.
    public var rotation: Double
    public var captureConfidence: CaptureConfidence
    public var sourceIdentifier: UUID?
    /// RoomPlan attributes, e.g. `["chairType": "diningChair"]`.
    public var attributes: [String: String]

    public init(
        id: FurnitureID = ID(),
        category: String,
        center: Point2,
        elevation: Double = 0,
        dimensions: Point3,
        rotation: Double = 0,
        captureConfidence: CaptureConfidence = .medium,
        sourceIdentifier: UUID? = nil,
        attributes: [String: String] = [:]
    ) {
        self.id = id
        self.category = category
        self.center = center
        self.elevation = elevation
        self.dimensions = dimensions
        self.rotation = rotation
        self.captureConfidence = captureConfidence
        self.sourceIdentifier = sourceIdentifier
        self.attributes = attributes
    }
}

// MARK: - Photos and inventory

public struct RoomPhoto: Codable, Sendable, Identifiable {
    public var id: PhotoID
    /// Relative path inside the project package.
    public var filename: String
    public var capturedAt: Date
    public var caption: String
    /// `true` once the photo has been included in an LLM inventory review.
    public var usedForInventory: Bool

    public init(
        id: PhotoID = ID(),
        filename: String,
        capturedAt: Date = Date(),
        caption: String = "",
        usedForInventory: Bool = false
    ) {
        self.id = id
        self.filename = filename
        self.capturedAt = capturedAt
        self.caption = caption
        self.usedForInventory = usedForInventory
    }
}

public struct InventoryNote: Codable, Sendable, Identifiable {
    public var id: UUID
    public var category: String
    public var description: String
    public var brandOrModel: String?
    public var approximateCount: Int
    /// `true` when written by the LLM; the user can edit any note freely.
    public var llmGenerated: Bool
    public var editedByUser: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        category: String,
        description: String,
        brandOrModel: String? = nil,
        approximateCount: Int = 1,
        llmGenerated: Bool = true,
        editedByUser: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.category = category
        self.description = description
        self.brandOrModel = brandOrModel
        self.approximateCount = approximateCount
        self.llmGenerated = llmGenerated
        self.editedByUser = editedByUser
        self.createdAt = createdAt
    }
}

// MARK: - Inter-room links

public enum LinkKind: String, Codable, Sendable {
    /// The two rooms are on opposite sides of one physical wall.
    case sharedWall
    /// A doorway connects the two rooms.
    case doorway
}

public struct InterRoomLink: Codable, Sendable, Identifiable {
    public var id: UUID
    public var kind: LinkKind
    public var roomA: RoomID
    public var roomB: RoomID
    public var wallA: WallID
    public var wallB: WallID
    /// Door on side A and side B, for doorway links.
    public var openingA: OpeningID?
    public var openingB: OpeningID?
    /// Measured thickness of the shared wall, when a jamb reading exists.
    public var measuredThickness: Double?
    public var createdByLLM: Bool

    public init(
        id: UUID = UUID(),
        kind: LinkKind,
        roomA: RoomID,
        roomB: RoomID,
        wallA: WallID,
        wallB: WallID,
        openingA: OpeningID? = nil,
        openingB: OpeningID? = nil,
        measuredThickness: Double? = nil,
        createdByLLM: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.roomA = roomA
        self.roomB = roomB
        self.wallA = wallA
        self.wallB = wallB
        self.openingA = openingA
        self.openingB = openingB
        self.measuredThickness = measuredThickness
        self.createdByLLM = createdByLLM
    }
}

// MARK: - Vertical connections

public enum VerticalConnectionKind: String, Codable, Sendable, CaseIterable {
    /// A staircase between two levels.
    case stair
    /// A room open to the level below: the upper part of a double-height space.
    case openToBelow
    /// A hatch or a loft ladder.
    case hatch

    public var displayName: String {
        switch self {
        case .stair: "Stair"
        case .openToBelow: "Open to below"
        case .hatch: "Hatch"
        }
    }
}

/// Links two levels, so a stairwell is one thing in the model rather than two unrelated
/// rooms that happen to sit above each other.
///
/// Without this a staircase is invisible to the exports: the upper level gets a floor slab
/// across the opening, and the floor plans show no route between storeys.
public struct VerticalConnection: Codable, Sendable, Identifiable {
    public var id: UUID
    public var kind: VerticalConnectionKind
    /// The level the stair starts from.
    public var lowerLevel: LevelID
    public var upperLevel: LevelID
    /// The room on each level. For a stair these are the stairwell and the landing.
    public var lowerRoom: RoomID
    public var upperRoom: RoomID
    /// Number of risers, when known. Used to check the floor-to-floor height.
    public var riserCount: Int?
    public var note: String?

    public init(
        id: UUID = UUID(),
        kind: VerticalConnectionKind,
        lowerLevel: LevelID,
        upperLevel: LevelID,
        lowerRoom: RoomID,
        upperRoom: RoomID,
        riserCount: Int? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.lowerLevel = lowerLevel
        self.upperLevel = upperLevel
        self.lowerRoom = lowerRoom
        self.upperRoom = upperRoom
        self.riserCount = riserCount
        self.note = note
    }

    /// Floor-to-floor rise implied by the riser count, at a typical 7¾″ riser.
    public var impliedRise: Double? {
        riserCount.map { Double($0) * Length.fromInches(7.75) }
    }
}

extension Project {
    /// Connections involving a given level.
    public func verticalConnections(touching levelID: LevelID) -> [VerticalConnection] {
        verticalConnections.filter { $0.lowerLevel == levelID || $0.upperLevel == levelID }
    }

    /// Checks each staircase against the measured floor-to-floor height of its levels.
    ///
    /// A stair whose riser count does not match the gap between the storeys is a sign that
    /// one of the levels has the wrong elevation, which is otherwise easy to miss.
    public func stairConsistencyWarnings(tolerance: Double = Length.fromInches(3)) -> [String] {
        var warnings: [String] = []
        let fmt = DimensionFormatter.standard
        for connection in verticalConnections where connection.kind == .stair {
            guard let lower = level(id: connection.lowerLevel),
                  let upper = level(id: connection.upperLevel),
                  let implied = connection.impliedRise else { continue }
            let actual = upper.elevation - lower.elevation
            if abs(actual - implied) > tolerance {
                warnings.append("""
                The stair from \(lower.name) to \(upper.name) has \(connection.riserCount ?? 0) \
                risers, implying a rise of \(fmt.bothCompact(implied)), but the levels are \
                \(fmt.bothCompact(actual)) apart. Check the riser count or the level elevations.
                """)
            }
        }
        return warnings
    }
}
