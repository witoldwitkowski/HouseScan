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
    let level: Level
    var saved: (HouseScanCore.Measurement) -> Void = { _ in }

    @State private var showingHelp = false
    @State private var stage: Stage = .aim
    @State private var reading: LaserReading?
    @State private var manualEntry: String = ""
    @State private var capturedImage: CGImage?

    enum Stage { case aim, reading, confirm }

    var body: some View {
        NavigationStack {
            Group {
                if model.project.referenceEdgeConfirmed {
                    VStack(spacing: 0) {
                        instruction
                        Divider()
                        content
                    }
                } else {
                    // Asked here, by the first reading, and nowhere earlier: until someone
                    // has a meter in their hand the question means nothing to them.
                    ReferenceEdgeQuestion()
                }
            }
            .background(Theme.paper.ignoresSafeArea())
            .sheet(isPresented: $showingHelp) { HelpSheet(topic: .laser) }
            .navigationTitle(model.project.referenceEdgeConfirmed
                             ? measurement.shortTitle(in: room) : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if stage == .confirm {
                        Button("Save") { save() }
                            .disabled(confirmedValue == nil)
                    } else if model.project.referenceEdgeConfirmed {
                        Button("How to measure", systemImage: "questionmark") {
                            showingHelp = true
                        }
                    }
                }
            }
        }
        .tint(Theme.measured)
    }

    /// What to point the laser at. Kept on screen the whole time, because it is the one
    /// thing that is easy to get wrong and impossible to check afterwards.
    private var instruction: some View {
        VStack(alignment: .leading, spacing: Theme.Space.snug) {
            // Gives way to the camera and the keyboard, which need the room more.
            if stage == .aim {
                RoomSketch(room: room, target: measurement.target)
                    .frame(height: 210)
                    .clipShape(.rect(cornerRadius: Theme.Radius.card))
                    .padding(.bottom, Theme.Space.snug)
            }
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
            ScrollView {
                Text("Take the reading, then photograph the meter’s screen. HouseScan reads "
                     + "the number, and you check it before it is saved.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Space.section)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: Theme.Space.snug) {
                    Button { stage = .reading } label: {
                        Label("Photograph the screen", systemImage: "camera")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    Button { stage = .confirm } label: {
                        Text("Type the reading instead").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }
                .controlSize(.large)
                .padding(Theme.Space.section)
            }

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
                if confirmedValue == nil, !manualEntry.isEmpty {
                    // A greyed-out Save with no reason given is a dead end.
                    Explanation("That does not read as a length. Try 3.657, 3.657 m, "
                                + "12' 4 1/2\" or 148 in. It has to be between 2 inches and "
                                + "130 feet.", tone: .attention)
                }
            } header: {
                Text("The reading")
            }

            if let value = confirmedValue {
                Section("Compared with the scan") {
                    FactRow("Saved as", DimensionFormatter.standard.both(value))
                    if let expected = expectedValue {
                        FactRow(
                            "Difference",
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

    /// What the scan says this reading should come to, for the sanity check above.
    ///
    /// From the raw scan: the corrected model already contains the reading being replaced,
    /// and would agree with it however wrong it was.
    private var expectedValue: Double? {
        guard let level = model.project.level(id: level.id),
              let room = level.rooms.first(where: { $0.id == room.id }) else { return nil }
        return MeasurementPlanner.expected(for: measurement.target, room: room, on: level)
    }

    private func save() {
        guard let value = confirmedValue else { return }
        var updated = measurement
        updated.confirmedValue = value
        updated.status = .taken
        updated.referenceEdgeAtCapture = model.settings.referenceEdge
        // Fresh each time, so a retake never carries over what the last one said.
        updated.ocrText = nil
        updated.ocrValue = nil
        updated.ocrConfidence = nil
        updated.ocrUnit = nil
        updated.ocrSource = .manual
        updated.conflictNote = nil
        updated.photoFilename = nil
        if let capturedImage, !model.project.isSample,
           let jpeg = UIImage(cgImage: capturedImage).jpegData(compressionQuality: 0.6) {
            // The screen says the photograph is kept as the record. Now it is.
            let name = "captures/\(room.id.raw.uuidString)/reading-\(UUID().uuidString).jpg"
            if (try? model.store.write(jpeg, to: name, in: model.project)) != nil {
                updated.photoFilename = name
            }
        }
        if let reading {
            updated.ocrText = reading.matchedText
            updated.ocrValue = reading.metres
            updated.ocrConfidence = reading.confidence
            updated.ocrUnit = reading.unit
            updated.ocrSource = .onDeviceVision
        }
        // Before it is recorded, so the listener can still see how things stood.
        saved(updated)
        model.record(updated, inRoom: room.id)
        dismiss()
    }
}

