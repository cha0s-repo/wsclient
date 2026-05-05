import Foundation

struct WSSession: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var url: String
    var lastUsed: Date
}
