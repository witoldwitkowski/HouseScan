import Testing
import Foundation
@testable import HouseScanCore

@Suite("Unit conversion and formatting")
struct UnitsTests {
    let fmt = DimensionFormatter.standard

    @Test("Feet and inches round to the nearest eighth")
    func feetInches() {
        #expect(fmt.feetInches(Length.fromFeet(14) + Length.fromInches(4.125)) == "14′ 4⅛″")
        #expect(fmt.feetInches(Length.fromFeet(8)) == "8′ 0″")
        #expect(fmt.feetInches(Length.fromInches(6.5)) == "0′ 6½″")
        #expect(fmt.feetInches(Length.fromInches(11.99)) == "1′ 0″", "rounds up across the foot boundary")
        #expect(fmt.feetInches(Length.fromInches(23.9)) == "1′ 11⅞″")
    }

    @Test("A reading in metres displays in both systems")
    func dualDisplay() {
        let value = 4.372
        let text = fmt.both(value)
        #expect(text.contains("4.372 m"))
        #expect(text.contains("14′ 4⅛″"))
        #expect(fmt.centimetres(value) == "437.2 cm")
    }

    @Test("Signed deltas read as a correction report")
    func signedDeltas() {
        #expect(fmt.signedInches(Length.fromInches(1.375)) == "+1⅜″")
        #expect(fmt.signedInches(-Length.fromInches(0.125)) == "-0⅛″")
        #expect(fmt.signedInches(0) == "+0″")
    }

    @Test("Round trips through imperial and metric preserve the metre value")
    func roundTrip() {
        for metres in [0.0254, 1.0, 2.4384, 8.5, 0.1143] {
            #expect(abs(Length.fromInches(Length.inches(metres)) - metres) < 1e-12)
            #expect(abs(Length.fromFeet(Length.feet(metres)) - metres) < 1e-12)
            #expect(abs(Length.fromCentimetres(Length.centimetres(metres)) - metres) < 1e-12)
        }
    }

    @Test("Fraction glyphs reduce to the simplest form")
    func fractions() {
        #expect(DimensionFormatter.fractionGlyph(numerator: 4, denominator: 8) == "½")
        #expect(DimensionFormatter.fractionGlyph(numerator: 2, denominator: 8) == "¼")
        #expect(DimensionFormatter.fractionGlyph(numerator: 6, denominator: 8) == "¾")
    }

    @Test("Area shows square feet and square metres")
    func area() {
        let text = fmt.area(squareMetres: 20.0)
        #expect(text.contains("215.3 sq ft"))
        #expect(text.contains("20.00 m²"))
    }
}

@Suite("Geometry primitives")
struct GeometryTests {
    @Test("Segment closest point clamps to the segment")
    func closestPoint() {
        let s = Segment2(a: Point2(0, 0), b: Point2(10, 0))
        #expect(s.closestPoint(to: Point2(5, 3)) == Point2(5, 0))
        #expect(s.closestPoint(to: Point2(-4, 1)) == Point2(0, 0))
        #expect(s.closestPoint(to: Point2(14, 1)) == Point2(10, 0))
    }

    @Test("Perpendicular walls report a right angle")
    func angles() {
        let a = Segment2(a: Point2(0, 0), b: Point2(5, 0))
        let b = Segment2(a: Point2(5, 0), b: Point2(5, 4))
        #expect(abs(a.lineAngle(to: b) - .pi / 2) < 1e-12)
        // Direction is ignored for line angles.
        let bFlipped = Segment2(a: Point2(5, 4), b: Point2(5, 0))
        #expect(abs(a.lineAngle(to: bFlipped) - .pi / 2) < 1e-12)
    }

    @Test("Line intersection finds the corner, and nil when parallel")
    func intersection() {
        let a = Segment2(a: Point2(0, 0), b: Point2(5, 0))
        let b = Segment2(a: Point2(5, 1), b: Point2(5, 4))
        let x = a.lineIntersection(with: b)
        #expect(x == Point2(5, 0))
        let parallel = Segment2(a: Point2(0, 2), b: Point2(5, 2))
        #expect(a.lineIntersection(with: parallel) == nil)
    }

    @Test("Polygon area, centroid and containment")
    func polygons() {
        let square = [Point2(0, 0), Point2(4, 0), Point2(4, 3), Point2(0, 3)]
        #expect(abs(Polygon2.area(square) - 12) < 1e-12)
        let c = Polygon2.centroid(square)
        #expect(abs(c.x - 2) < 1e-12 && abs(c.y - 1.5) < 1e-12)
        #expect(Polygon2.contains(square, Point2(2, 1)))
        #expect(!Polygon2.contains(square, Point2(5, 1)))
        #expect(abs(Polygon2.perimeter(square) - 14) < 1e-12)
    }

    @Test("Winding is normalised to counter-clockwise")
    func winding() {
        let clockwise = [Point2(0, 0), Point2(0, 3), Point2(4, 3), Point2(4, 0)]
        #expect(Polygon2.signedArea(clockwise) < 0)
        #expect(Polygon2.signedArea(Polygon2.counterClockwise(clockwise)) > 0)
    }
}
