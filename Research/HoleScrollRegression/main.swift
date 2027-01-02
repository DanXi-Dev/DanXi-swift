import SwiftUI
import UIKit
import DanXiUI

extension Bundle { static let module = Bundle.main }
struct Floor: Identifiable, Sendable { let id: Int }
struct ScrollDriver: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let probe = UIView()
        Task { @MainActor [weak probe] in
            if ProcessInfo.processInfo.arguments.contains("--touch") { return }
            try? await Task.sleep(for: .seconds(2))
            func find(_ view: UIView) -> UIScrollView? {
                if let scroll = view as? UIScrollView { return scroll }
                return view.subviews.lazy.compactMap(find).first
            }
            guard let window = probe?.window, let scroll = find(window) else { print("NO_SCROLL_VIEW"); return }
            var readings: [[String: Double]] = []
            for cycle in 0..<8 {
                let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                // Exercise scroll layout across the end boundary without network or user data.
                for delta in [-120.0, 60.0, 0.0] {
                    scroll.setContentOffset(CGPoint(x:0,y:end+delta),animated:true)
                    try? await Task.sleep(for: .milliseconds(450))
                    readings.append(["cycle":Double(cycle),"delta":delta,"height":scroll.contentSize.height,"offset":scroll.contentOffset.y])
                }
            }
            let url = URL.documentsDirectory.appendingPathComponent("driver.json")
            try? JSONSerialization.data(withJSONObject:readings).write(to:url)
            print("SCROLL_DRIVER_COMPLETE")
        }
        return probe
    }
    func updateUIView(_ uiView:UIView,context:Context) {}
}
struct ScrollSample: Equatable { let offset: CGFloat; let height: CGFloat; let viewport: CGFloat }
struct FixtureStack<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        if CommandLine.arguments.contains("--tall") {
            // Reproduce a first post many screens taller than the typical reply.
            VStack(spacing: 8) {
                LazyVStack(spacing: 8) {
                    Text("Long first post").frame(height: 9200)
                }
                LazyVStack(spacing: 8, content: content)
            }
        } else if ProcessInfo.processInfo.arguments.contains("--eager") {
            VStack(spacing: 8, content: content)
        } else if ProcessInfo.processInfo.arguments.contains("--targets") {
            LazyVStack(spacing: 8, content: content).scrollTargetLayout()
        } else {
            LazyVStack(spacing: 8, content: content)
        }
    }
}
struct HoleFixture: View {
    @State private var bottomRequest = 0
    @State private var floors = (0..<47).map(Floor.init)
    @State private var samples: [[String: Double]] = []
    @State private var began = false
    @State private var ended = false
    @State private var endChecks = 0
    @State private var completedScrolls = 0
    @State private var sizeChanges = 0
    private var replies: [Floor] {
        CommandLine.arguments.contains("--tall") ? Array(floors.dropFirst()) : floors
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                HoleScrollView(bottomRequest: bottomRequest) {
                    FixtureStack {
                        Group {
                            AsyncCollection(replies, endReached: ended, showsEndDivider: true, endRefreshAction: {
                                endChecks += 1
                                print("END_CHECK: \(endChecks)")
                                try await Task.sleep(for: .milliseconds(150))
                            }, action: { try await Task.sleep(for: .milliseconds(1500)); ended = true; print("END_CONFIRMED") }) { floor in
                                VStack(alignment: .leading, spacing: 8) {
                                    if floor.id == 0 { Text("日常").font(.caption) }
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("示例回复 \(floor.id + 1)").font(.subheadline.bold()).foregroundStyle(.blue)
                                        CustomMarkdown(.init(String(repeating: "这是一条用于测试滚动的示例回复。", count: floor.id % 7 + 1) + "\n\n> 引用回复 **包含 Markdown**\n\n最后一行内容。"))
                                        Text("\(floor.id + 1)F").font(.footnote).foregroundStyle(.secondary)
                                            .accessibilityIdentifier("floor-\(floor.id + 1)")
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal,12).padding(.vertical,6)
                                    .background(.gray.opacity(0.15),in:RoundedRectangle(cornerRadius:10))
                                }
                                .id(floor.id)
                            }.padding(.vertical,1.8)
                        }.transformEffect(.identity)
                    }.padding(.horizontal,18).padding(.top,30).padding(.bottom,16)
                }
                .onScrollGeometryChange(for: ScrollSample.self) { geometry in
                    ScrollSample(offset: geometry.contentOffset.y, height: geometry.contentSize.height, viewport: geometry.containerSize.height)
                } action: { old, new in
                    if began {
                        samples.append(["t":ProcessInfo.processInfo.systemUptime,"y":new.offset,"h":new.height,"viewport":new.viewport])
                        if abs(old.height-new.height)>0.5 {
                            sizeChanges += 1
                            print("HEIGHT_CHANGE: \(old.height) -> \(new.height), offset \(old.offset) -> \(new.offset)")
                        }
                    }
                }
                .onScrollPhaseChange { old, new in
                    print("PHASE: \(old) -> \(new)")
                    if new == .idle, began {
                        completedScrolls += 1
                        let url = URL.documentsDirectory.appendingPathComponent("scroll.json")
                        try? JSONSerialization.data(withJSONObject:samples).write(to:url)
                        print("SCROLL_SAVED: samples=\(samples.count) heightChanges=\(sizeChanges)")
                    }
                }
                .task {
                    guard !CommandLine.arguments.contains("--jump") else { return }
                    try? await Task.sleep(for:.milliseconds(300))
                    for _ in 0..<8 {
                        reader.scrollTo(46,anchor:.bottom)
                        try? await Task.sleep(for:.milliseconds(300))
                    }
                    try? await Task.sleep(for:.seconds(1))
                    began = true
                    print("END_BOUNDARY_TEST_READY")
                }
            }
            .toolbar {
                if CommandLine.arguments.contains("--jump") {
                    Button("Jump") {
                        floors = (0..<2000).map(Floor.init)
                        ended = true
                        bottomRequest += 1
                    }
                }
            }
            .background(ScrollDriver())
            .navigationTitle("洞底滚动验证")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge:.bottom) {
                Text("滚动阶段 \(completedScrolls) · 高度变化 \(sizeChanges) · 检查 \(endChecks)").font(.caption).padding(8).frame(maxWidth:.infinity).background(.regularMaterial)
            }
        }.preferredColorScheme(.dark)
    }
}
@MainActor final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name:"Fixture",sessionRole:session.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}
@MainActor final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window:UIWindow?
    func scene(_ scene:UIScene,willConnectTo session:UISceneSession,options:UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        window = UIWindow(windowScene:scene)
        window?.rootViewController = UIHostingController(rootView:HoleFixture())
        window?.makeKeyAndVisible()
    }
}
UIApplicationMain(CommandLine.argc,CommandLine.unsafeArgv,nil,NSStringFromClass(AppDelegate.self))
