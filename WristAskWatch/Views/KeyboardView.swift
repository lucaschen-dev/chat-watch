import SwiftUI
import WatchKit
import WristAskCore

/// A nine-key pinyin pad drawn by the app.
///
/// Apple Watch SE has no system keyboard: its text input offers dictation and
/// handwriting only. This is the alternative for typing Chinese with keys. Each
/// key stands for three or four letters, as on a phone's nine-key pinyin
/// keyboard, so the keys can be large; the row above them offers the characters
/// to choose from. It is optional: the keyboard button opens the system input
/// unless this is turned on in settings.
struct KeyboardView: View {
    /// What has been typed. The caller keeps it, so closing the pad by
    /// accident loses nothing.
    @Binding var draft: String
    let onSend: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    /// Keys pressed but not yet turned into characters, as digits 2 to 9.
    @State private var keys = ""
    @State private var composition = NineKeyComposition.empty
    @State private var active: PadKey?
    @State private var repeatTask: Task<Void, Never>?

    private var canSend: Bool { !(draft.isEmpty && keys.isEmpty) }

    /// The pinyin being typed, as the best candidate reads it. Keys that the
    /// candidate does not cover yet show as dots.
    private var composing: String {
        guard !keys.isEmpty else { return "" }
        guard let first = composition.candidates.first else { return keys }
        return composition.reading + String(repeating: "·", count: max(0, keys.count - first.consumed))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 4) {
                CandidateStrip(
                    candidates: composition.candidates, isComposing: !keys.isEmpty,
                    choose: choose, insert: insertPunctuation
                )
                GeometryReader { proxy in
                    pad(in: proxy.size)
                }
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
            .watchPaper()
            .ignoresSafeArea(edges: .bottom)
            .toolbar {
                // The text sits beside the clock, where a sheet would put its close
                // button; closing is a key on the pad instead. That leaves every
                // row below for candidates and keys.
                ToolbarItem(placement: .cancellationAction) {
                    TypedLine(text: draft, composing: composing)
                        .frame(width: TypedLine.width)
                }
            }
        }
        .onDisappear {
            repeatTask?.cancel()
            // Keys still being composed are kept as their best reading rather than dropped.
            settleComposition()
        }
        #if DEBUG
        // Scripted screenshots: `-keyboardPreview 5` shows the pad as it looks
        // part-way through a sentence, with a finger resting on that key.
        .task {
            if let pressed = UserDefaults.standard.string(forKey: "keyboardPreview") {
                draft = "明天"
                keys = PinyinEngine.nineKeys(for: "huixiayu")
                refresh()
                active = PadLayout.letterKeys.first { $0.identifier == "key-\(pressed)" }
            }
        }
        #endif
    }

    private func pad(in size: CGSize) -> some View {
        let slots = PadLayout.slots(in: size)
        return ZStack(alignment: .topLeading) {
            ForEach(slots) { slot in
                // Accessibility goes on before `position`, which would otherwise
                // stretch every key's element over the whole pad.
                PadKeyCap(key: slot.key, isActive: slot.key == active, canSend: canSend)
                    .frame(width: slot.frame.width, height: slot.frame.height)
                    .accessibilityElement()
                    .accessibilityLabel(slot.key.spokenName)
                    .accessibilityIdentifier(slot.key.identifier)
                    .accessibilityAddTraits(.isKeyboardKey)
                    .accessibilityAction { commit(slot.key) }
                    .position(x: slot.frame.midX, y: slot.frame.midY)
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        // One gesture for the whole pad: the key is chosen when the finger
        // lifts, so a touch that lands on a neighbour can be slid into place.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let key = PadLayout.key(at: value.location, in: slots)
                    guard key != active else { return }
                    active = key
                    pressChanged(to: key)
                }
                .onEnded { value in
                    let key = PadLayout.key(at: value.location, in: slots)
                    repeatTask?.cancel()
                    active = nil
                    // Delete already acted when it was pressed.
                    if let key, key != .delete { commit(key) }
                }
        )
    }

    // MARK: Typing

    private func pressChanged(to key: PadKey?) {
        repeatTask?.cancel()
        guard key == .delete else { return }
        deleteOne()
        repeatTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            while !Task.isCancelled, canSend {
                deleteOne()
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }
    }

    private func deleteOne() {
        if !keys.isEmpty {
            keys.removeLast()
            refresh()
        } else if !draft.isEmpty {
            draft.removeLast()
        } else {
            return
        }
        WKInterfaceDevice.current().play(.click)
    }

    private func commit(_ key: PadKey) {
        switch key {
        case .letters(let digit, _):
            guard keys.count < 60 else { return }
            keys.append(digit)
            refresh()
            WKInterfaceDevice.current().play(.click)
        case .punctuation:
            // With nothing being composed the row above already shows the marks;
            // otherwise take the best reading first, which brings them up.
            guard !keys.isEmpty else { return }
            settleComposition()
            WKInterfaceDevice.current().play(.click)
        case .delete:
            deleteOne()
        case .close:
            dismiss()
        case .send:
            settleComposition()
            let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { return }
            draft = ""
            dismiss()
            onSend(question)
        }
    }

    private func refresh() {
        composition = keys.isEmpty ? .empty : (PinyinInput.engine?.composition(forKeys: keys) ?? .empty)
    }

    private func choose(_ candidate: PinyinCandidate) {
        draft += candidate.text
        keys.removeFirst(min(candidate.consumed, keys.count))
        refresh()
        WKInterfaceDevice.current().play(.click)
    }

    /// Turns whatever is still being composed into text, best guess first.
    private func settleComposition() {
        var rounds = 0
        while !keys.isEmpty, rounds < 64, let first = composition.candidates.first {
            draft += first.text
            keys.removeFirst(min(max(first.consumed, 1), keys.count))
            refresh()
            rounds += 1
        }
        // Keys that read as nothing at all are dropped.
        keys = ""
        composition = .empty
    }

    private func insertPunctuation(_ mark: String) {
        draft += mark
        WKInterfaceDevice.current().play(.click)
    }
}

/// How the keyboard button behaves. Off by default: the button opens the
/// system's text input, and the app's own pad is something to opt into.
enum InputPreference {
    static let usePinyinKeyboard = "usePinyinKeyboard"
}

/// The lexicon, opened once. Opening only maps the file, so it is cheap.
enum PinyinInput {
    static let engine: PinyinEngine? = Bundle.main.url(forResource: "pinyin", withExtension: "lex")
        .flatMap { try? PinyinEngine(contentsOf: $0) }
}

// MARK: - Keys

enum PadKey: Hashable {
    /// One of the eight letter keys: its digit, and the letters it stands for.
    case letters(digit: Character, label: String)
    case punctuation
    case delete
    case close
    case send

    var identifier: String {
        switch self {
        case .letters(let digit, _): "key-\(digit)"
        case .punctuation: "key-punctuation"
        case .delete: "key-delete"
        case .close: "keyboardClose"
        case .send: "key-send"
        }
    }

    var spokenName: Text {
        switch self {
        case .letters(_, let label): Text(verbatim: label)
        case .punctuation: Text("Punctuation")
        case .delete: Text("Delete")
        case .close: Text("Close Keyboard")
        case .send: Text("Send")
        }
    }
}

struct PadSlot: Identifiable {
    let key: PadKey
    let frame: CGRect
    var id: PadKey { key }
}

/// Where every key sits. Drawing and touch handling both read from here, so
/// what is seen and what is hit cannot drift apart.
///
///     标点  ABC   DEF   删除
///     GHI   JKL   MNO   关闭
///     PQRS  TUV   WXYZ  发送
enum PadLayout {
    static let letterKeys: [PadKey] = [
        .letters(digit: "2", label: "ABC"), .letters(digit: "3", label: "DEF"),
        .letters(digit: "4", label: "GHI"), .letters(digit: "5", label: "JKL"), .letters(digit: "6", label: "MNO"),
        .letters(digit: "7", label: "PQRS"), .letters(digit: "8", label: "TUV"), .letters(digit: "9", label: "WXYZ"),
    ]

    private static let rows: [[PadKey]] = [
        [.punctuation, letterKeys[0], letterKeys[1], .delete],
        [letterKeys[2], letterKeys[3], letterKeys[4], .close],
        [letterKeys[5], letterKeys[6], letterKeys[7], .send],
    ]

    private static let gap: CGFloat = 3
    /// Keeps the bottom row clear of the display's rounded corners.
    private static let cornerInset: CGFloat = 4

    static func slots(in size: CGSize) -> [PadSlot] {
        let rowHeight = (size.height - gap * 2) / 3
        // The column of delete, close and send is a little narrower than the letters.
        let sideWidth = (size.width - gap * 3) * 0.21
        let keyWidth = (size.width - gap * 3 - sideWidth) / 3
        var slots: [PadSlot] = []
        for (rowIndex, row) in rows.enumerated() {
            let inset = rowIndex == rows.count - 1 ? cornerInset : 0
            var x: CGFloat = 0
            for (column, key) in row.enumerated() {
                var width = column == 3 ? sideWidth : keyWidth
                var left = x
                if column == 0 { left += inset; width -= inset }
                if column == 3 { width -= inset }
                slots.append(PadSlot(
                    key: key,
                    frame: CGRect(x: left, y: CGFloat(rowIndex) * (rowHeight + gap), width: width, height: rowHeight)
                ))
                x += (column == 3 ? sideWidth : keyWidth) + gap
            }
        }
        return slots
    }

    /// The key closest to the touch, so the gaps between keys still count.
    static func key(at point: CGPoint, in slots: [PadSlot]) -> PadKey? {
        var best: (key: PadKey, distance: CGFloat)?
        for slot in slots {
            let dx = max(slot.frame.minX - point.x, 0, point.x - slot.frame.maxX)
            let dy = max(slot.frame.minY - point.y, 0, point.y - slot.frame.maxY)
            let distance = (dx * dx + dy * dy).squareRoot()
            if best == nil || distance < best!.distance {
                best = (slot.key, distance)
            }
        }
        guard let best, best.distance <= 24 else { return nil }
        return best.key
    }
}

// MARK: - Drawing

private struct PadKeyCap: View {
    private var palette = WatchPalette()
    let key: PadKey
    let isActive: Bool
    let canSend: Bool

    var body: some View {
        ZStack {
            shape.fill(fill)
            shape.strokeBorder(palette.rule, lineWidth: 0.75)
            label
        }
        .opacity(key == .send && !canSend ? 0.4 : 1)
        .scaleEffect(isActive ? 0.95 : 1)
        .animation(.easeOut(duration: 0.08), value: isActive)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
    }

    private var isLetters: Bool {
        if case .letters = key { return true }
        return false
    }

    private var fill: Color {
        if key == .send || isActive { return palette.ink }
        return isLetters ? palette.paper : palette.wash
    }

    private var ink: Color {
        key == .send || isActive ? palette.paper : palette.ink
    }

    @ViewBuilder private var label: some View {
        switch key {
        case .letters(_, let label):
            Text(label)
                .font(.system(size: 15, weight: .medium))
                .tracking(label.count > 3 ? 0 : 1)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 2)
                .foregroundStyle(ink)
        case .punctuation:
            Text(verbatim: "，。？")
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(ink)
        case .delete:
            Image(systemName: "delete.left")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ink)
        case .close:
            Image(systemName: "chevron.down")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(ink)
        case .send:
            Image(systemName: "arrow.up")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(ink)
        }
    }
}

/// The row above the keys: characters to choose from while pinyin is being
/// typed, and Chinese punctuation the rest of the time.
private struct CandidateStrip: View {
    private var palette = WatchPalette()
    let candidates: [PinyinCandidate]
    let isComposing: Bool
    let choose: (PinyinCandidate) -> Void
    let insert: (String) -> Void

    static let height: CGFloat = 30
    private static let marks = ["，", "。", "？", "！", "、", "："]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 3) {
                if isComposing {
                    ForEach(Array(candidates.enumerated()), id: \.offset) { index, candidate in
                        Button {
                            choose(candidate)
                        } label: {
                            chip(candidate.text, leading: index == 0)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("candidate-\(index)")
                    }
                } else {
                    ForEach(Self.marks, id: \.self) { mark in
                        Button {
                            insert(mark)
                        } label: {
                            chip(mark, leading: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("mark-\(mark)")
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .frame(height: Self.height)
        // A new set of candidates starts from the left again.
        .id(isComposing ? candidates.first?.text ?? "none" : "marks")
    }

    private func chip(_ text: String, leading: Bool) -> some View {
        Text(text)
            .font(.system(size: 17, weight: leading ? .semibold : .regular))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(minWidth: 30, minHeight: Self.height - 2)
            .foregroundStyle(leading ? palette.paper : palette.ink)
            .background(leading ? palette.ink : palette.wash, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
    }
}

/// What has been typed so far: text, then the pinyin still being composed, then
/// a caret. It sits beside the clock, so it is short and keeps its end in view.
private struct TypedLine: View {
    private var palette = WatchPalette()
    let text: String
    let composing: String

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The room left of the clock. The larger watches have rounder corners,
    /// which push both this and the clock further in; any wider than this and
    /// the system drops the clock to make room.
    static var width: CGFloat {
        let screen = WKInterfaceDevice.current().screenBounds.width
        return screen - (screen > 165 ? 88 : 72)
    }

    var body: some View {
        HStack(spacing: 1) {
            if text.isEmpty, composing.isEmpty {
                caret
                Text("Pinyin Input")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                    .padding(.leading, 3)
            } else {
                // One text, so that a long line is cut at its start as a whole.
                (Text(text) + Text(composing).foregroundColor(palette.muted).underline())
                    .font(.system(size: 15))
                    .lineLimit(1)
                    .truncationMode(.head)
                caret
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(palette.ink)
        .padding(.horizontal, 8)
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel(text.isEmpty && composing.isEmpty ? Text("No Text Entered") : Text(verbatim: text + composing))
        .accessibilityIdentifier("typedText")
    }

    private var caret: some View {
        TimelineView(.periodic(from: .now, by: 0.55)) { context in
            let on = Int(context.date.timeIntervalSinceReferenceDate / 0.55).isMultiple(of: 2)
            Capsule()
                .fill(palette.ink)
                .frame(width: 2, height: 15)
                .opacity(isLuminanceReduced || reduceMotion || on ? 1 : 0.15)
        }
    }
}
