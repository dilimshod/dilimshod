import simd
import SwiftUI

struct GalleryView: View {
    @EnvironmentObject private var library: ScanLibrary
    @State private var capture: ScanItem.Kind?

    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                if library.items.isEmpty {
                    VStack(spacing: 12) {
                        Image("Logo").resizable().scaledToFit().frame(width: 120, height: 120)
                        Text("Сканов пока нет").font(.title3.weight(.semibold))
                        Text("Выберите режим внизу: LiDAR — быстро и с цветом, Фото — детальная модель предмета, Комната — план с размерами.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding(.top, 80).padding(.horizontal, 32)
                } else {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(library.items) { item in
                            NavigationLink(value: item.id) { ScanCard(item: item) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("3D Скан")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Image("Logo").resizable().scaledToFit().frame(width: 34, height: 34)
                        .accessibilityLabel("Логотип 3D Скан")
                }
            }
            .navigationDestination(for: String.self) { id in ScanDetailView(id: id) }
            .refreshable { library.reload() }
            .safeAreaInset(edge: .bottom) { captureBar }
        }
        .fullScreenCover(item: $capture) { kind in
            Group {
                switch kind {
                case .lidar: LidarCaptureScreen()
                case .photo: PhotoCaptureView(library: library)
                case .room: RoomCaptureScreen()
                }
            }
            .environmentObject(library)
        }
    }

    private var captureBar: some View {
        HStack(spacing: 10) {
            ForEach(ScanItem.Kind.allCases) { k in
                Button { capture = k } label: {
                    VStack(spacing: 4) {
                        Image(systemName: k.icon).font(.title2)
                        Text(k.title).font(.footnote.weight(.semibold))
                        Text(k.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 92)
                    .padding(.vertical, 6)
                    .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
        .background(.bar)
    }
}

struct ScanCard: View {
    let item: ScanItem
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color(white: 0.13)
                if let img = UIImage(contentsOfFile: item.thumbnailURL.path) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Image(systemName: item.kind.icon).font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .frame(height: 130)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topLeading) {
                Label(item.kind.title, systemImage: item.kind.icon)
                    .font(.caption2.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule()).padding(6)
            }
            Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(item.created.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
        }
    }
}
