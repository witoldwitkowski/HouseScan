import SwiftUI
import HouseScanCore
import AVFoundation

/// Taking one reading: aim, photograph the meter's display, confirm the number.
///
/// The photograph is the record. The app reads the display for you, but it never discards
/// the picture and never applies a number you have not seen, because a mis-read digit that
/// slips into the model is far more expensive than one that is queried.
struct MeasureFlowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let measurement: HouseScanCore.Measurement
    let room: Room

    @State private var stage: Stage = .aim
    @State private var reading: LaserReading?
    @State private var manualEntry: String = ""
    @State private var capturedImage: CGImage?

    enum Stage { case aim, reading, confirm }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                instruction
                Divider()
                content
            }
            .navigationTitle("Measure")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if stage == .confirm {
                        Button("Save") { save() }
                            .disabled(confirmedValue == nil)
                    }
                }
            }
        }
    }

    /// What to point the laser at. Kept on screen the whole time, because it is the one
    /// thing that is easy to get wrong and impossible to check afterwards.
    private var instruction: some View {
        VStack(alignment: .leading, spacing: Theme.Space.snug) {
            Text(measurement.instruction)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Space.snug) {
                Image(systemName: "arrow.left.and.right")
                    .foregroundStyle(Theme.measured)
                Text("Measuring from the "
                     + (model.settings.referenceEdge == .back ? "back" : "front")
                     + " edge of the meter")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Space.section)
    }

    @ViewBuilder
    private var content: some View {
        switch stage {
        case .aim:
            VStack(spacing: Theme.Space.section) {
                EmptyState(
                    icon: "camera.viewfinder",
                    title: "Photograph the display",
                    message: "Take the reading on your laser meter, then photograph its "
                        + "screen. HouseScan reads the number and keeps the photo as the "
                        + "record."
                )
                VStack(spacing: Theme.Space.row) {
                    Button("Open camera", systemImage: "camera") { stage = .reading }
                        .buttonStyle(.glassProminent)
                    Button("Type the reading instead") { stage = .confirm }
                        .buttonStyle(.glass)
                }
                Spacer()
            }
            .padding(Theme.Space.section)

        case .reading:
            LaserDisplayCamera { image, parsed in
                capturedImage = image
                reading = parsed
                if let parsed { manualEntry = parsed.matchedText }
                stage = .confirm
            }

        case .confirm:
            confirmForm
        }
    }

    private var confirmForm: some View {
        Form {
            Section {
                if let reading {
                    HStack {
                        DimensionLabel(metres: reading.metres, style: .hero)
                        Spacer()
                        StatusChip(
                            text: reading.confidence > model.settings.ocrConfidenceThreshold
                                ? "read clearly" : "check this",
                            colour: reading.confidence > model.settings.ocrConfidenceThreshold
                                ? Theme.onTarget : Theme.needsWork
                        )
                    }
                    Explanation("Read from the photo as \"\(reading.matchedText)\". "
                                + "Change it below if that is not what the meter says.")
                }
                TextField("Reading, e.g. 3.657 or 12' 0\"", text: $manualEntry)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .font(.system(.title3, design: .monospaced))
            } header: {
                Text("The reading")
            }

            if let value = confirmedValue {
                Section("Effect") {
                    FactRow("Will be stored as", DimensionFormatter.standard.both(value))
                    if let expected = expectedValue {
                        FactRow(
                            "Differs from the scan by",
                            DimensionFormatter.standard.signedInches(value - expected),
                            colour: abs(value - expected) > Length.fromInches(4)
                                ? Theme.needsWork : nil
                        )
                        if abs(value - expected) > Length.fromInches(4) {
                            Explanation(
                                "That is a long way from what the scan shows. Check you "
                                + "aimed at the right target, that the meter is in the "
                                + "units you expect, and that the reference edge is right.",
                                tone: .attention
                            )
                        }
                    }
                }
            }
        }
    }

    private var confirmedValue: Double? {
        LaserReadingParser().parseLine(manualEntry)?.metres
    }

    /// What the uncorrected scan says this dimension is, for the sanity check above.
    private var expectedValue: Double? {
        guard case .wallLength(let wallID) = measurement.target,
              let wall = room.walls.first(where: { $0.id == wallID })
        else { return nil }
        return wall.current.length
    }

    private func save() {
        guard let value = confirmedValue else { return }
        var updated = measurement
        updated.confirmedValue = value
        updated.status = .taken
        updated.referenceEdgeAtCapture = model.settings.referenceEdge
        if let reading {
            updated.ocrText = reading.matchedText
            updated.ocrValue = reading.metres
            updated.ocrConfidence = reading.confidence
            updated.ocrUnit = reading.unit
            updated.ocrSource = .onDeviceVision
        }
        model.record(updated, inRoom: room.id)
        dismiss()
    }
}

