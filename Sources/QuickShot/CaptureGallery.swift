import AppKit
import ClipboardCore
import QuickShotCore
import SwiftUI
import UniformTypeIdentifiers

struct CaptureGallery: View {
    @Environment(ClipboardModel.self) private var model
    let newCollection: (LibraryEntry?) -> Void
    @State private var kind: CaptureKind?
    @State private var order = Order.created
    @State private var reversed = false
    @State private var tileWidth = 180.0
    @State private var importing = false

    enum Order: String, CaseIterable {
        case created = "Date created", modified = "Date modified", name = "Name", size = "Size"

        func precedes(_ a: CaptureItem, _ b: CaptureItem) -> Bool {
            switch self {
            case .created where a.created != b.created: return a.created > b.created
            case .modified where a.modified != b.modified: return a.modified > b.modified
            case .size where a.byteCount != b.byteCount: return a.byteCount > b.byteCount
            default: return a.id.localizedStandardCompare(b.id) == .orderedAscending
            }
        }
    }

    private var visible: [CaptureItem] {
        model.entries.compactMap { entry in
            guard case .capture(let item) = entry, kind == nil || item.kind == kind else { return nil }
            return item
        }.sorted { reversed ? order.precedes($1, $0) : order.precedes($0, $1) }
    }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack {
                SearchField(text: $model.searchText)
                Button("Import…", systemImage: "square.and.arrow.down") { importing = true }
                    .help("Import images from Downloads, iCloud Drive, or another folder")
            }
            .padding(.trailing)
            HStack {
                Picker("Media", selection: $kind) {
                    Text("All").tag(nil as CaptureKind?)
                    Text("Images").tag(Optional(CaptureKind.image))
                    Text("Videos").tag(Optional(CaptureKind.video))
                }
                .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 230)
                Spacer()
                Picker("Sort by", selection: $order) {
                    ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize()
                Button("Reverse order", systemImage: reversed ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down.circle") { reversed.toggle() }
                    .labelStyle(.iconOnly)
            }
            .padding([.horizontal, .bottom])
            Divider()
            let items = visible
            if items.isEmpty {
                EmptyLibraryHint(text: model.searchText.isEmpty && kind == nil ? "Capture a screenshot or import images from your phone." : "No matching captures.")
            } else {
                GeometryReader { viewport in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 12)], spacing: 16) {
                            ForEach(items) { item in
                                let entry = LibraryEntry.capture(item)
                                Button {
                                    model.selection = entry.id
                                } label: {
                                    VStack(alignment: .leading) {
                                        ThumbnailView(item: item).aspectRatio(1.6, contentMode: .fit)
                                            .overlay(alignment: .bottomLeading) {
                                                if item.isOnClipboard { OnClipboardChip().padding(5) }
                                            }
                                        Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    }
                                    .padding(6)
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(model.selection == entry.id ? Color.accentColor : .clear, lineWidth: 2))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(item.url.lastPathComponent)
                                .simultaneousGesture(TapGesture(count: 2).onEnded { CaptureActions.open(item) })
                                .accessibilityAddTraits(model.selection == entry.id ? .isSelected : [])
                                .contextMenu {
                                    Button("Open") { CaptureActions.open(item) }
                                    EntryActions(entry: entry, newCollection: newCollection)
                                }
                                .onDrag { DragPayload.provider(for: entry, store: model.store) }
                            }
                        }.padding()
                    }.frame(width: viewport.size.width, height: viewport.size.height)
                }
            }
            Divider()
            if let entry = model.selectedEntry {
                HStack {
                    EntryActions(entry: entry, newCollection: newCollection, labels: .copyOnly, inDetail: true)
                }.padding(.horizontal).padding(.top, 6)
            }
            if let problem = model.problem {
                Banner(tone: .error, text: problem, onDismiss: { model.problem = nil })
            } else if let receipt = model.receipt {
                Banner(tone: .info, text: receipt, onDismiss: { model.dismissReceipt() })
            }
            HStack {
                Text("\(items.count) \(items.count == 1 ? "capture" : "captures")")
                Spacer()
                Image(systemName: "photo")
                Slider(value: $tileWidth, in: 120...280).accessibilityLabel("Thumbnail size").frame(width: 110)
            }.padding(10)
        }
        .onChange(of: kind) { model.selection = nil }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.png, .jpeg, .heic, .tiff, .gif], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): model.importImages(urls)
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure(let error): model.problem = error.localizedDescription
            }
        }
    }
}
