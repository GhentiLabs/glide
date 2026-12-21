import CoreGraphics
import Testing
@testable import Overlay

@Suite struct PermissionGuideTests {
    let screen = CGRect(x: 0, y: 80, width: 1512, height: 870)
    let size = PermissionGuide.Permission.accessibility.size

    @Test @MainActor func theBarSitsUnderTheListWithoutCoveringIt() {
        let settings = CGRect(x: 300, y: 320, width: 720, height: 560)
        let bar = CGRect(origin: PermissionGuide.origin(under: settings, size: size, in: screen), size: size)
        #expect(!bar.intersects(settings) && bar.minX > settings.minX + 215 && bar.maxX <= settings.maxX)
    }

    @Test @MainActor func theBarStaysOnScreen() {
        for settings in [CGRect(x: 300, y: 80, width: 720, height: 870), CGRect(x: -400, y: 100, width: 720, height: 600), CGRect(x: 1300, y: 500, width: 720, height: 400)] {
            #expect(screen.contains(CGRect(origin: PermissionGuide.origin(under: settings, size: size, in: screen), size: size)))
        }
    }
}
