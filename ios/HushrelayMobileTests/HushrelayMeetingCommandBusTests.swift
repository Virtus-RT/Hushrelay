import Foundation
import XCTest
@testable import Hushrelay

/// A Live Activity button can run before the controller registers; its command must not be dropped.
final class HushrelayMeetingCommandBusTests: XCTestCase {
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [HushrelayMeetingCommand] = []
        func add(_ c: HushrelayMeetingCommand) { lock.lock(); items.append(c); lock.unlock() }
        var all: [HushrelayMeetingCommand] { lock.lock(); defer { lock.unlock() }; return items }
    }

    func testCommandBeforeRegistrationIsReplayedOnRegister() async {
        let bus = HushrelayMeetingCommandBus()
        let seen = Seen()
        await bus.dispatch(.bookmark)
        await bus.register { seen.add($0) }
        XCTAssertEqual(seen.all, [.bookmark])
    }

    func testCommandAfterRegistrationGoesStraightToHandler() async {
        let bus = HushrelayMeetingCommandBus()
        let seen = Seen()
        await bus.register { seen.add($0) }
        await bus.dispatch(.pause)
        XCTAssertEqual(seen.all, [.pause])
    }
}
