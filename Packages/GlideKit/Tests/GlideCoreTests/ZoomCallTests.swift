import Testing
@testable import GlideCore

/// The labels have the shape of Zoom 7.1.9's, with made-up people.
@Suite struct ZoomCallTests {
    private func shown(_ labels: [String], complete: Bool = true, me: String = "Dana Fox") -> String? {
        var zoom = ZoomCall(me: me)
        zoom.read(labels, complete: complete, at: 3)
        return zoom.turns.last.flatMap { $0.speaker.isEmpty ? nil : $0.speaker }
    }

    @Test func theMarkedTileIsWhoIsTalking() {
        let tiles = ["Zoom Meeting", "Ana Ruiz, Computer audio unmuted, Video off", "Lee, Ben, Computer audio unmuted, Video on, active speaker", "Mute my audio"]
        #expect(shown(tiles) == "Lee, Ben")
        #expect(shown(tiles, complete: false) == "Lee, Ben")
        #expect(shown(["Ana Ruiz (Host), Telephone unmuted, Active speaker"]) == "Ana Ruiz")
        #expect(shown(["Talking: Ana Ruiz (she/her)", "Stop share"]) == "Ana Ruiz")
        #expect(shown(["Talking: "]) == nil)
    }

    @Test func theUserIsNeverSomeoneElse() {
        #expect(shown(["dana fox, Computer audio unmuted, Video on, active speaker", "Ana Ruiz, Computer audio unmuted, Video on"]) == nil)
        // The participants list gives the name the user has in Zoom.
        #expect(shown(["DF, Computer audio unmuted, Video on, active speaker", "DF (Host, me)", "Ana Ruiz (she/her)"]) == nil)
        #expect(shown(["Talking: You"]) == nil)
    }

    /// Zoom marks nobody in a call of two.
    @Test func whoElseIsThereWhenNobodyIsMarked() {
        let me = "Dana Fox, Computer audio unmuted, Video on", ana = "Ana Ruiz, Computer audio unmuted, Video off", ben = "Ben Lee, Computer audio unmuted, Video off"
        #expect(shown([ana]) == "Ana Ruiz")
        #expect(shown([me, ana, "Open participants panel, 2 participants"]) == "Ana Ruiz")
        #expect(shown([ana, ben]) == nil)
        #expect(shown([ana], complete: false) == nil)
        // Sound that isn't from the call, as she is muted.
        #expect(shown(["Ana Ruiz, Computer audio muted, Video off"]) == nil)
        // The only one of three who isn't muted, unless someone isn't on screen.
        let muted = "Ben Lee, Computer audio muted, Video off"
        #expect(shown([ana, muted, "Participants (3)"]) == "Ana Ruiz")
        #expect(shown([ana, muted, "Participants (4)"]) == nil)
        #expect(shown([ana + ", Pinned"]) == nil)
        #expect(shown([ana + ", Pinned", "Participants (2)"]) == "Ana Ruiz")
    }

    @Test func readingsJoinIntoStretchesAheadOfTheMark() {
        var zoom = ZoomCall(me: "Dana Fox")
        for second in 1...10 {
            zoom.read([second < 6 ? "Talking: Ana" : "Talking: Ben"], complete: true, at: Double(second))
        }
        zoom.read([], complete: true, at: 30)
        #expect(zoom.turns.map(\.speaker) == ["Ana", "Ben", ""])
        #expect(zoom.turns.map { ($0.start * 10).rounded() / 10 } == [0, 3.8, 25.8])
        #expect(zoom.turns.map { ($0.end * 10).rounded() / 10 } == [3.8, 8.8, 28.8])
    }
}
