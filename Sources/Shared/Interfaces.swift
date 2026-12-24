import Foundation

@objc(VoyagerOneServiceProtocol)
protocol ServiceProtocol {
    func request(_ bytes: Data, reply: @escaping (Data) -> Void)
}

@objc(VoyagerOneDisplayProtocol)
protocol DisplayProtocol {
    // 0 = no external display, 1 = external display, -1 = unknown.
    func displays(reply: @escaping (Int) -> Void)
}
