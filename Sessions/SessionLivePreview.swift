import AppKit

// Tentative selection only. Preview and pinned mode share the board's cards.
final class SessionLivePreview {
    let cards: [SessionCard]
    var visible = false
    var latest = false
    var projectPicker: SessionProjectPicker?
    var keys: [SessionID?] = []
    // Accepted picks survive hover and filtering, but never a dismissed preview.
    var candidate: SessionID?
    var lastPick: Int?
    var staged: [SessionID?]?
    var cursor = 0
    var originalCursor: Int?
    var pendingMoves: [SessionCommand.Direction] = []
    weak var table: NSTableView?

    init(cards: [SessionCard]) { self.cards = cards }

    func move(_ direction: SessionCommand.Direction) {
        guard let next = direction.destination(from: cursor) else { return }
        cursor = next
        for (i, card) in cards.enumerated() { card.highlight(i == cursor) }
    }

    func reset() {
        visible = false
        latest = false
        projectPicker = nil
        keys = []
        staged = nil
        candidate = nil
        lastPick = nil
        cursor = 0
        originalCursor = nil
        pendingMoves.removeAll()
        table = nil
    }
}
