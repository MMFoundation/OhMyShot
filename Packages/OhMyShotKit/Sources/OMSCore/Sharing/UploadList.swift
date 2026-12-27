import Foundation

/// Read each saved destination or record independently, keeping the caller's date decoding strategy.
/// A damaged array or an unknown entry requires preserving the original before replacing it.
struct UploadList<Item: Decodable> {
    let items: [Item]
    let needsBackup: Bool

    init(_ data: Data, decoder: JSONDecoder) {
        let entries = try? decoder.decode([Entry].self, from: data)
        items = entries?.compactMap(\.item) ?? []
        needsBackup = entries?.count != items.count
    }

    private struct Entry: Decodable {
        let item: Item?

        init(from decoder: Decoder) {
            item = try? Item(from: decoder)
        }
    }
}
