import Foundation

/// A multi-level synthetic house used by the whole non-device test suite.
///
/// RoomPlan needs a LiDAR device, so every piece of logic that would normally sit behind a
/// scan is exercised against this instead. The fixture carries two versions of the same
/// house:
///
/// - `truth`: the exact house, as if measured perfectly.
/// - `captured`: the same house with the kind of errors a real scan produces — one to three
///   inches on wall lengths, a slightly skewed room, and a couple of walls nudged out of
///   square.
///
/// A correction run that is working should take `captured` plus laser readings taken from
/// `truth` and land back on `truth` to within an eighth of an inch.
public enum SyntheticHouse {

    // MARK: - Room specifications

    /// A room laid out by its wall centreline corners.
    public struct RoomSpec: Sendable {
        public var name: String
        public var category: RoomCategory
        /// Wall centreline corners, counter-clockwise.
        public var corners: [Point2]
        public var ceilingHeight: Double
        public var wallThickness: Double
        public var openings: [OpeningSpec]
        public var furniture: [FurnitureSpec]
        /// A sloped or cathedral ceiling. Nil means flat at `ceilingHeight`.
        public var ceiling: CeilingSurface?
        /// The floor is open to the level below: a stairwell, or a double-height void.
        public var floorIsOpen: Bool
        /// This room is the upper void of a double-height space.
        public var isOpenToBelow: Bool

        public init(
            name: String,
            category: RoomCategory,
            corners: [Point2],
            ceilingHeight: Double = 2.4384,
            wallThickness: Double = 0.1143,
            openings: [OpeningSpec] = [],
            furniture: [FurnitureSpec] = [],
            ceiling: CeilingSurface? = nil,
            floorIsOpen: Bool = false,
            isOpenToBelow: Bool = false
        ) {
            self.name = name
            self.category = category
            self.corners = corners
            self.ceilingHeight = ceilingHeight
            self.wallThickness = wallThickness
            self.openings = openings
            self.furniture = furniture
            self.ceiling = ceiling
            self.floorIsOpen = floorIsOpen
            self.isOpenToBelow = isOpenToBelow
        }

        /// The tallest the walls need to be, which under a cathedral ceiling is the ridge.
        public var maximumWallHeight: Double {
            ceiling?.peakHeight ?? ceilingHeight
        }
    }

    public struct OpeningSpec: Sendable {
        public var kind: OpeningKind
        /// Index of the wall, counting from the first corner.
        public var wallIndex: Int
        /// Fraction along the wall where the opening is centred.
        public var position: Double
        public var width: Double
        public var height: Double
        public var sill: Double

        public init(
            kind: OpeningKind, wallIndex: Int, position: Double,
            width: Double, height: Double, sill: Double = 0
        ) {
            self.kind = kind
            self.wallIndex = wallIndex
            self.position = position
            self.width = width
            self.height = height
            self.sill = sill
        }
    }

    public struct FurnitureSpec: Sendable {
        public var category: String
        public var position: Point2
        public var dimensions: Point3
        public var rotation: Double

        public init(category: String, position: Point2, dimensions: Point3, rotation: Double = 0) {
            self.category = category
            self.position = position
            self.dimensions = dimensions
            self.rotation = rotation
        }
    }

    public struct LevelSpec: Sendable {
        public var name: String
        public var elevation: Double
        public var storyIndex: Int
        public var rooms: [RoomSpec]

        public init(name: String, elevation: Double, storyIndex: Int, rooms: [RoomSpec]) {
            self.name = name
            self.elevation = elevation
            self.storyIndex = storyIndex
            self.rooms = rooms
        }
    }

    // MARK: - The house

    /// Three levels, seven rooms, shared walls between neighbours, and one room that is
    /// deliberately out of square.
    public static var specification: [LevelSpec] {
        let t = 0.1143    // 4.5" interior stud wall
        let ext = 0.2032  // 8" exterior wall

        // --- First floor -----------------------------------------------------------
        // Living room and kitchen share the wall at x = 5.0.
        // The hallway runs along the top of both at y = 4.0.
        let living = RoomSpec(
            name: "Living Room",
            category: .livingRoom,
            corners: [Point2(0, 0), Point2(5.0, 0), Point2(5.0, 4.0), Point2(0, 4.0)],
            ceilingHeight: 2.4384,
            wallThickness: ext,
            openings: [
                OpeningSpec(kind: .window, wallIndex: 0, position: 0.3, width: 1.2, height: 1.4, sill: 0.9),
                OpeningSpec(kind: .window, wallIndex: 0, position: 0.7, width: 1.2, height: 1.4, sill: 0.9),
                OpeningSpec(kind: .door, wallIndex: 1, position: 0.5, width: 0.813, height: 2.032),
                OpeningSpec(kind: .door, wallIndex: 2, position: 0.25, width: 0.914, height: 2.032),
            ],
            furniture: [
                FurnitureSpec(category: "sofa", position: Point2(2.5, 0.9), dimensions: Point3(2.1, 0.85, 0.9)),
                FurnitureSpec(category: "television", position: Point2(2.5, 3.6), dimensions: Point3(1.3, 0.75, 0.08)),
                FurnitureSpec(category: "table", position: Point2(2.5, 2.0), dimensions: Point3(1.1, 0.45, 0.6)),
            ]
        )

        let kitchen = RoomSpec(
            name: "Kitchen",
            category: .kitchen,
            corners: [Point2(5.0, 0), Point2(8.5, 0), Point2(8.5, 4.0), Point2(5.0, 4.0)],
            ceilingHeight: 2.4384,
            wallThickness: t,
            openings: [
                OpeningSpec(kind: .window, wallIndex: 1, position: 0.5, width: 1.0, height: 1.1, sill: 1.1),
                OpeningSpec(kind: .door, wallIndex: 2, position: 0.6, width: 0.813, height: 2.032),
                // The shared door back into the living room, seen from the kitchen side.
                OpeningSpec(kind: .door, wallIndex: 3, position: 0.5, width: 0.813, height: 2.032),
            ],
            furniture: [
                FurnitureSpec(category: "refrigerator", position: Point2(8.1, 0.6), dimensions: Point3(0.9, 1.8, 0.75)),
                FurnitureSpec(category: "stove", position: Point2(8.1, 2.0), dimensions: Point3(0.76, 0.95, 0.65)),
                FurnitureSpec(category: "sink", position: Point2(6.5, 0.3), dimensions: Point3(0.8, 0.2, 0.5)),
                FurnitureSpec(category: "dishwasher", position: Point2(7.2, 0.3), dimensions: Point3(0.6, 0.85, 0.6)),
            ]
        )

        let hallway = RoomSpec(
            name: "Hallway",
            category: .hallway,
            corners: [Point2(0, 4.0), Point2(8.5, 4.0), Point2(8.5, 5.5), Point2(0, 5.5)],
            ceilingHeight: 2.4384,
            wallThickness: t,
            openings: [
                OpeningSpec(kind: .door, wallIndex: 0, position: 0.147, width: 0.914, height: 2.032),
                OpeningSpec(kind: .door, wallIndex: 0, position: 0.76, width: 0.813, height: 2.032),
                OpeningSpec(kind: .door, wallIndex: 2, position: 0.18, width: 0.762, height: 2.032),
                OpeningSpec(kind: .opening, wallIndex: 3, position: 0.5, width: 1.0, height: 2.1),
            ]
        )

        // The bathroom is deliberately out of square: the north wall is about 2° off, which
        // is the sort of thing an old house actually does and a scan happily reproduces.
        let bathroom = RoomSpec(
            name: "Bathroom",
            category: .bathroom,
            corners: [
                Point2(0.9, 5.5), Point2(3.3, 5.5),
                Point2(3.38, 8.0), Point2(0.86, 7.92),
            ],
            ceilingHeight: 2.4384,
            wallThickness: t,
            openings: [
                OpeningSpec(kind: .door, wallIndex: 0, position: 0.25, width: 0.762, height: 2.032),
                OpeningSpec(kind: .window, wallIndex: 2, position: 0.5, width: 0.6, height: 0.6, sill: 1.5),
            ],
            furniture: [
                FurnitureSpec(category: "toilet", position: Point2(3.0, 7.6), dimensions: Point3(0.4, 0.75, 0.65)),
                FurnitureSpec(category: "bathtub", position: Point2(1.6, 7.4), dimensions: Point3(1.7, 0.55, 0.75)),
                FurnitureSpec(category: "sink", position: Point2(1.2, 5.9), dimensions: Point3(0.6, 0.2, 0.45)),
            ]
        )

        // --- Second floor ----------------------------------------------------------
        let bedroom = RoomSpec(
            name: "Primary Bedroom",
            category: .bedroom,
            corners: [Point2(0, 0), Point2(4.2, 0), Point2(4.2, 4.5), Point2(0, 4.5)],
            ceilingHeight: 2.3368, // 7'8"
            wallThickness: ext,
            openings: [
                OpeningSpec(kind: .window, wallIndex: 0, position: 0.5, width: 1.5, height: 1.4, sill: 0.85),
                OpeningSpec(kind: .door, wallIndex: 1, position: 0.8, width: 0.813, height: 2.032),
                OpeningSpec(kind: .door, wallIndex: 3, position: 0.3, width: 0.610, height: 2.032),
            ],
            furniture: [
                FurnitureSpec(category: "bed", position: Point2(2.1, 1.3), dimensions: Point3(1.6, 0.6, 2.0)),
                FurnitureSpec(category: "storage", position: Point2(3.8, 3.8), dimensions: Point3(0.9, 1.9, 0.6)),
            ]
        )

        let office = RoomSpec(
            name: "Office",
            category: .office,
            corners: [Point2(4.2, 0), Point2(7.4, 0), Point2(7.4, 4.5), Point2(4.2, 4.5)],
            ceilingHeight: 2.3368,
            wallThickness: t,
            openings: [
                OpeningSpec(kind: .window, wallIndex: 1, position: 0.5, width: 1.1, height: 1.3, sill: 0.9),
                OpeningSpec(kind: .door, wallIndex: 3, position: 0.8, width: 0.813, height: 2.032),
            ],
            furniture: [
                FurnitureSpec(category: "table", position: Point2(5.8, 0.7), dimensions: Point3(1.5, 0.74, 0.7)),
                FurnitureSpec(category: "chair", position: Point2(5.8, 1.5), dimensions: Point3(0.6, 1.0, 0.6)),
            ]
        )

        // --- Basement --------------------------------------------------------------
        let basement = RoomSpec(
            name: "Basement",
            category: .basement,
            corners: [Point2(0, 0), Point2(8.5, 0), Point2(8.5, 5.5), Point2(0, 5.5)],
            ceilingHeight: 2.1336, // 7'0"
            wallThickness: 0.254,  // 10" poured foundation
            openings: [
                OpeningSpec(kind: .window, wallIndex: 0, position: 0.2, width: 0.8, height: 0.4, sill: 1.8),
                OpeningSpec(kind: .door, wallIndex: 3, position: 0.5, width: 0.813, height: 2.032),
            ],
            furniture: [
                FurnitureSpec(category: "washerDryer", position: Point2(0.8, 0.8), dimensions: Point3(1.4, 1.0, 0.7)),
                FurnitureSpec(category: "stairs", position: Point2(7.5, 4.6), dimensions: Point3(1.0, 2.1, 3.0)),
            ]
        )

        // --- The awkward parts of a real house ---------------------------------------
        //
        // A plan from an assessor's office is never a grid of rectangles: rooms have
        // insets and re-entrant corners, bays are chamfered at 45 degrees, and a great room
        // runs up through two storeys. Each of those is in the fixture, because each one
        // breaks something different.

        // An L-shaped great room under a 20 ft cathedral ceiling, open to the second floor.
        // Six corners, one of them re-entrant, which is what a naive outline walk gets wrong.
        let greatRoomCorners = [
            Point2(8.5, 0), Point2(14.0, 0), Point2(14.0, 6.0),
            Point2(11.5, 6.0), Point2(11.5, 3.5), Point2(8.5, 3.5),
        ]
        let greatRoom = RoomSpec(
            name: "Great Room",
            category: .livingRoom,
            corners: greatRoomCorners,
            ceilingHeight: 2.4384,
            wallThickness: ext,
            openings: [
                OpeningSpec(kind: .window, wallIndex: 0, position: 0.35, width: 1.8, height: 1.5, sill: 0.8),
                OpeningSpec(kind: .window, wallIndex: 1, position: 0.3, width: 1.2, height: 1.4, sill: 0.9),
                // A tall gable window, up where the ceiling climbs.
                OpeningSpec(kind: .window, wallIndex: 1, position: 0.7, width: 1.2, height: 2.4, sill: 3.6),
                OpeningSpec(kind: .opening, wallIndex: 5, position: 0.5, width: 2.4, height: 2.3),
            ],
            furniture: [
                FurnitureSpec(category: "sofa", position: Point2(12.0, 1.4), dimensions: Point3(2.4, 0.85, 1.0)),
                // Against the east wall, so its depth runs along x and its width along y.
                FurnitureSpec(category: "fireplace", position: Point2(13.7, 3.0), dimensions: Point3(0.4, 1.2, 1.6)),
            ],
            // 8 ft at the eaves climbing to 20 ft at the ridge: the ceiling the user asked
            // about. The ridge runs along the long axis of the rectangular part.
            ceiling: .gabled(
                ridgeHeight: Length.fromFeet(20),
                eaveHeight: Length.fromFeet(8),
                ridge: Segment2(a: Point2(8.5, 3.0), b: Point2(14.0, 3.0)),
                halfSpan: 3.0
            )
        )

        // A sun room filling the great room's notch, with a 45-degree chamfered corner —
        // the shape the assessor's plan shows on its bay.
        let sunRoom = RoomSpec(
            name: "Sun Room",
            category: .unidentified,
            corners: [
                Point2(8.5, 3.5), Point2(11.5, 3.5), Point2(11.5, 5.2),
                Point2(10.7, 6.0), Point2(8.5, 6.0),
            ],
            ceilingHeight: 2.4384,
            wallThickness: ext,
            openings: [
                OpeningSpec(kind: .window, wallIndex: 1, position: 0.5, width: 1.0, height: 1.3, sill: 0.9),
                // A window in the chamfer itself.
                OpeningSpec(kind: .window, wallIndex: 2, position: 0.5, width: 0.8, height: 1.3, sill: 0.9),
                OpeningSpec(kind: .door, wallIndex: 4, position: 0.5, width: 0.813, height: 2.032),
            ],
            // A lean-to roof over the sun room: low at the house, high at the glass.
            ceiling: .shed(
                lowHeight: 2.4384, highHeight: 3.3528,
                lowEdge: Segment2(a: Point2(8.5, 3.5), b: Point2(11.5, 3.5))
            )
        )

        // The stairwell, in the same place on both floors.
        let stairFootprint = [
            Point2(5.5, 5.5), Point2(7.3, 5.5), Point2(7.3, 8.3), Point2(5.5, 8.3),
        ]
        let stairwell = RoomSpec(
            name: "Stairwell",
            category: .stairwell,
            corners: stairFootprint,
            ceilingHeight: Length.fromFeet(17),  // open the whole way up to the floor above
            wallThickness: t,
            openings: [
                OpeningSpec(kind: .opening, wallIndex: 0, position: 0.5, width: 1.1, height: 2.1),
            ],
            furniture: [
                FurnitureSpec(category: "stairs", position: Point2(6.4, 6.9), dimensions: Point3(1.1, 2.9, 2.6)),
            ]
        )

        let stairLanding = RoomSpec(
            name: "Stair Landing",
            category: .stairwell,
            corners: stairFootprint,
            ceilingHeight: 2.3368,
            wallThickness: t,
            openings: [
                OpeningSpec(kind: .opening, wallIndex: 0, position: 0.5, width: 1.1, height: 2.1),
            ],
            // The floor is open where the stair comes up.
            floorIsOpen: true
        )

        // The upper half of the great room: walls, no floor, under the same cathedral ridge.
        let greatRoomVoid = RoomSpec(
            name: "Great Room Upper",
            category: .livingRoom,
            corners: greatRoomCorners,
            ceilingHeight: Length.fromFeet(12),
            wallThickness: ext,
            openings: [],
            ceiling: .gabled(
                ridgeHeight: Length.fromFeet(20) - 2.7432,
                eaveHeight: Length.fromFeet(8) - 2.7432 + 2.4384,
                ridge: Segment2(a: Point2(8.5, 3.0), b: Point2(14.0, 3.0)),
                halfSpan: 3.0
            ),
            isOpenToBelow: true
        )

        return [
            LevelSpec(name: "Basement", elevation: -2.4384, storyIndex: -1, rooms: [basement]),
            LevelSpec(
                name: "First Floor", elevation: 0, storyIndex: 0,
                rooms: [living, kitchen, hallway, bathroom, greatRoom, sunRoom, stairwell]
            ),
            LevelSpec(
                name: "Second Floor", elevation: 2.7432, storyIndex: 1,
                rooms: [bedroom, office, stairLanding, greatRoomVoid]
            ),
        ]
    }

    // MARK: - Deliberate capture errors

    /// A reproducible error pattern applied to the truth to make the "captured" house.
    ///
    /// Each entry moves one corner of one room by a given amount, producing wall-length
    /// errors in the one-to-three-inch band that this app exists to remove.
    public struct CaptureError: Sendable {
        public var roomName: String
        public var cornerIndex: Int
        public var displacement: Point2
        public var note: String

        public init(roomName: String, cornerIndex: Int, displacement: Point2, note: String) {
            self.roomName = roomName
            self.cornerIndex = cornerIndex
            self.displacement = displacement
            self.note = note
        }
    }

    public static var captureErrors: [CaptureError] {
        let inch = Length.metresPerInch
        return [
            // First floor: living room reads long on the south wall and short on the east.
            CaptureError(roomName: "Living Room", cornerIndex: 1,
                         displacement: Point2(2.0 * inch, -0.8 * inch),
                         note: "Living room south-east corner out by about 2 inches"),
            CaptureError(roomName: "Living Room", cornerIndex: 3,
                         displacement: Point2(-1.1 * inch, 1.4 * inch),
                         note: "Living room north-west corner out by about 1.5 inches"),
            // Kitchen: the far wall reads short, the classic cabinet-occlusion error.
            CaptureError(roomName: "Kitchen", cornerIndex: 1,
                         displacement: Point2(-2.6 * inch, 0.5 * inch),
                         note: "Kitchen east wall short by about 2.6 inches behind the units"),
            CaptureError(roomName: "Kitchen", cornerIndex: 2,
                         displacement: Point2(-2.2 * inch, -1.0 * inch),
                         note: "Kitchen north-east corner out by about 2.4 inches"),
            // Hallway: a long narrow space drifts along its length.
            CaptureError(roomName: "Hallway", cornerIndex: 1,
                         displacement: Point2(2.9 * inch, 0.6 * inch),
                         note: "Hallway reads 2.9 inches long"),
            CaptureError(roomName: "Hallway", cornerIndex: 2,
                         displacement: Point2(2.4 * inch, -1.2 * inch),
                         note: "Hallway north-east corner out by about 2.7 inches"),
            // Bathroom: the already-skewed room gets its skew exaggerated.
            CaptureError(roomName: "Bathroom", cornerIndex: 2,
                         displacement: Point2(1.8 * inch, 1.9 * inch),
                         note: "Bathroom skew exaggerated by about 2.6 inches"),
            CaptureError(roomName: "Bathroom", cornerIndex: 3,
                         displacement: Point2(-1.3 * inch, 1.1 * inch),
                         note: "Bathroom north-west corner out by about 1.7 inches"),
            // Second floor.
            CaptureError(roomName: "Primary Bedroom", cornerIndex: 2,
                         displacement: Point2(-1.9 * inch, 2.3 * inch),
                         note: "Bedroom north-east corner out by about 3 inches"),
            CaptureError(roomName: "Office", cornerIndex: 1,
                         displacement: Point2(1.5 * inch, -0.9 * inch),
                         note: "Office east wall reads 1.5 inches long"),
            // The L-shaped great room: the re-entrant corner is where scans drift most.
            CaptureError(roomName: "Great Room", cornerIndex: 2,
                         displacement: Point2(2.3 * inch, -1.6 * inch),
                         note: "Great Room far corner out by about 2.8 inches"),
            CaptureError(roomName: "Great Room", cornerIndex: 4,
                         displacement: Point2(-1.4 * inch, 2.1 * inch),
                         note: "Great Room re-entrant corner out by about 2.5 inches"),
            // The chamfered bay: an angled wall, which squaring-up logic can ruin.
            CaptureError(roomName: "Sun Room", cornerIndex: 2,
                         displacement: Point2(1.7 * inch, 1.2 * inch),
                         note: "Sun Room chamfer start out by about 2 inches"),
            CaptureError(roomName: "Sun Room", cornerIndex: 3,
                         displacement: Point2(-2.1 * inch, 0.9 * inch),
                         note: "Sun Room chamfer end out by about 2.3 inches"),
            // The stairwell, a tall narrow shaft that scans badly.
            CaptureError(roomName: "Stairwell", cornerIndex: 1,
                         displacement: Point2(1.9 * inch, -0.7 * inch),
                         note: "Stairwell reads 1.9 inches wide"),
            CaptureError(roomName: "Stair Landing", cornerIndex: 2,
                         displacement: Point2(-1.5 * inch, 1.8 * inch),
                         note: "Stair landing corner out by about 2.3 inches"),
            // Basement.
            CaptureError(roomName: "Basement", cornerIndex: 2,
                         displacement: Point2(-2.8 * inch, 1.6 * inch),
                         note: "Basement north-east corner out by about 3.2 inches"),
        ]
    }
}
