import SwiftUI
import Photos
#if os(iOS)
import UIKit
#endif

@main
struct ShiguangApp: App {
    @StateObject private var library = Library()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Gallery().environmentObject(library).tint(.indigo)
                .task { await library.refresh() }
                .onChange(of: phase) { _, next in
                    if next == .active { Task { await library.refresh() } }
                    if next == .background { library.persist() }
                }
        }
    }
}

enum Scope: String, CaseIterable {
    case all = "全部", unseen = "未筛", screenshots = "截屏", favorites = "收藏"
}
struct Run: Identifiable {
    let id = UUID()
    let ids: [String]
}
struct Month: Identifiable {
    let id: String
    var photos: [Photo]
}

struct Gallery: View {
    @EnvironmentObject private var library: Library
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var scope = Scope.all
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var run: Run?
    @State private var review: Mark?

    var body: some View {
        Group {
            if !library.allowed { welcome }
            else if library.loading && library.snapshot.photos.isEmpty { ProgressView("正在读取图库") }
            else { gallery }
        }
        .animation(reduced ? nil : .easeInOut(duration: 0.18), value: selecting)
        .sheet(item: $review) { mark in Review(mark: mark) }
        #if os(iOS)
        .fullScreenCover(item: $run) { Deck(ids: $0.ids) }
        #else
        .sheet(item: $run) { Deck(ids: $0.ids) }
        #endif
        .onChange(of: library.status) { _, _ in
            selection.removeAll()
            selecting = false
            run = nil
            review = nil
        }
        .alert("整理提示", isPresented: Binding(get: { review == nil && library.message != nil },
                                             set: { if !$0 { library.message = nil } })) {
            Button("知道了") { library.message = nil }
        } message: { Text(library.message ?? "") }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            EmptyState(icon: "photo.stack", title: "拾光 · 整理照片",
                       detail: "请选择允许访问的照片。滑动只会标记，确认后才会修改图库。整理记录保存在本机。")
            if library.status == .notDetermined {
                Button("选择可访问的照片") { Task { await library.refresh(request: true) } }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                settings
            }
        }
    }
    @ViewBuilder private var settings: some View {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            Link("设置照片权限", destination: url).frame(minHeight: 44)
        }
        #else
        Text("请在系统设置中允许访问照片")
        #endif
    }

    private var filtered: [Photo] {
        let all = library.snapshot.photos
        switch scope {
        case .all: return all
        case .screenshots: return all.filter(\.screenshot)
        case .favorites: return all.filter(\.favorite)
        case .unseen: return all.filter { library.choices[$0.id] == nil }
        }
    }

    private func sections(_ items: [Photo]) -> [Month] {
        var result = [Month]()
        for photo in items {
            if result.last?.id != photo.month { result.append(Month(id: photo.month, photos: [])) }
            result[result.count - 1].photos.append(photo)
        }
        return result
    }

    private var gallery: some View {
        let items = filtered
        let groups = sections(items)
        return VStack(spacing: 0) {
            HStack(spacing: 16) {
                Text(selecting ? "已选 \(selection.count) 张" : "拾光").font(.system(size: 21, weight: .bold))
                if library.loading { ProgressView().controlSize(.small) }
                Spacer()
                if !selecting {
                    Button { run = Run(ids: items.map(\.id)) } label: { Label("开始筛图", systemImage: "rectangle.stack") }
                        .disabled(items.isEmpty)
                }
                Button(selecting ? "取消" : "多选") {
                    selection.removeAll()
                    selecting.toggle()
                }.frame(minHeight: 44)
            }.padding(.horizontal).padding(.top, 4)
            if library.status == .limited {
                HStack {
                    Text("仅显示已授权的照片")
                    Spacer()
                    settings
                }.font(.footnote).padding(.horizontal)
            }
            HStack(spacing: 0) {
                ForEach(Scope.allCases, id: \.self) { option in
                    Button {
                        scope = option
                        selection.removeAll()
                    } label: {
                        Text(option.rawValue).font(.subheadline.weight(.semibold))
                            .foregroundStyle(scope == option ? Color.indigo : .secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(alignment: .bottom) {
                                if scope == option { Capsule().fill(.indigo).frame(width: 24, height: 3) }
                            }
                    }.accessibilityAddTraits(scope == option ? .isSelected : [])
                }
            }.disabled(selecting)
            Divider()
            ScrollView {
                if items.isEmpty {
                    EmptyState(icon: "photo.on.rectangle", title: scope == .unseen ? "没有待筛照片" : "暂无照片",
                               detail: "试试其他分类，或下拉刷新图库。").padding(.top, 60)
                }
                LazyVStack(spacing: 0) {
                    ForEach(groups) { group in
                        HStack {
                            Text(group.id).font(.headline)
                            Text("\(group.photos.count) 张").foregroundStyle(.secondary).font(.footnote)
                            Spacer()
                            Button(selecting ? "全选本月" : "筛选本月") {
                                if selecting { selection.formUnion(group.photos.map(\.id)) }
                                else { run = Run(ids: group.photos.map(\.id)) }
                            }.font(.subheadline).frame(minHeight: 44)
                        }.padding(.horizontal)
                        LazyVGrid(columns: GridLayout.columns, spacing: 2) {
                            ForEach(group.photos) { photo in
                                Button {
                                    if selecting {
                                        if !selection.insert(photo.id).inserted { selection.remove(photo.id) }
                                    } else if let i = group.photos.firstIndex(where: { $0.id == photo.id }) {
                                        run = Run(ids: group.photos[i...].map(\.id))
                                    }
                                } label: {
                                    BadgedTile(photo: photo, mark: library.choices[photo.id],
                                               selected: selecting ? selection.contains(photo.id) : nil)
                                }.buttonStyle(.plain)
                                .accessibilityLabel(photo.date + " " + (library.choices[photo.id]?.rawValue ?? "未筛"))
                            }
                        }
                    }
                }
            }.scrollIndicators(.hidden).id(scope).refreshable { await library.refresh() }
            Divider()
            HStack {
                ForEach([Mark.collect, .discard], id: \.self) { mark in
                    let n = library.choices.marks.filter { $0.value == mark && library.snapshot.byID[$0.key] != nil }.count
                    Button {
                        if selecting {
                            let valid = selection.filter { library.snapshot.byID[$0] != nil }
                            library.choices.set(Array(valid), to: mark)
                            selecting = false
                            selection.removeAll()
                        }
                        review = mark
                    } label: {
                        Label(selecting ? "标为\(mark.rawValue)" : "\(mark.rawValue)  \(n)", systemImage: mark.icon)
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }.foregroundStyle(mark.ink).disabled(selecting && selection.isEmpty)
                }
            }.padding(.vertical, 4).background(.bar)
        }
    }
}
