import SwiftUI

@main
struct ReaderApp: App {
    @NSApplicationDelegateAdaptor(ReaderDelegate.self) var delegate

    var body: some Scene {
        Window("PDF 资料识别", id: "reader") {
            ReaderWindow()
                .environment(\.locale, Locale(identifier: "zh_CN"))
        }
        .defaultSize(width: 1080, height: 730)
        .windowResizability(.contentMinSize)
        .defaultPosition(.center)
    }
}

final class ReaderDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct ReaderWindow: View {
    @StateObject private var model = ReaderModel()

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "text.viewfinder").font(.system(size: 25, weight: .medium))
                    .frame(width: 46, height: 46).foregroundStyle(.white)
                    .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text("PDF 资料识别").font(.title2.bold())
                    Text(model.filename.isEmpty ? "本机识别，按需交给 PC 复核" : model.filename)
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                Spacer()
                if model.reader != nil { Button("清空", action: model.clear) }
                Button(model.reader == nil ? "选择 PDF…" : "更换 PDF…", action: model.pick)
                    .keyboardShortcut("o").controlSize(.large)
                    .buttonStyle(.borderedProminent)
            }.disabled(model.busy)
            rules
            HStack(spacing: 16) {
                resultTable
                Inspector(model: model).frame(width: 348)
            }
            Divider()
            HStack(spacing: 12) {
                if model.busy {
                    ProgressView(value: Double(model.completed), total: Double(model.total)).frame(width: 110)
                }
                Text(model.message).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if model.busy {
                    Button("停止", action: model.cancel).keyboardShortcut(.cancelAction)
                } else {
                    let pending = model.visible.filter { $0.pending && $0.pc == nil && $0.error == nil }
                    Button("批量复核待核对项（\(pending.count)）…") { model.prepare(pending) }
                        .disabled(pending.isEmpty)
                        .help("只选取当前列表中尚未发给 PC 的待核对项，发送前可以查看范围")
                    Button(model.scanTitle, action: model.scanOrMatch)
                        .buttonStyle(.borderedProminent).controlSize(.large).disabled(!model.canRun)
                }
            }.frame(minHeight: 32)
        }
        .padding(22)
        .frame(minWidth: 1000, minHeight: 685)
        .onChange(of: model.rules) { old, _ in model.rematch(previous: old) }
        .onChange(of: model.onlyPending) { model.selectVisible() }
        .onChange(of: model.ruleFilter) { model.selectVisible() }
        .alert("操作提示", isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("知道了") { model.failure = nil }
        } message: { Text(model.failure ?? "") }
        .sheet(item: $model.request) { request in
            ReviewSheet(request: request) { selection in
                model.request = nil
                model.send(selection)
            }
        }
    }

    private var rules: some View {
        VStack(spacing: 9) {
            HStack {
                Text("匹配规则").font(.headline)
                Text("每行一条正则表达式").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Menu("常用规则") {
                    Button("资料编号") { model.rules.append(.documentID()) }
                    Button("拍摄时间") { model.rules.append(.time()) }
                }.fixedSize()
                Button { model.rules.append(Rule(name: "规则 \(model.rules.count + 1)", pattern: "")) } label: {
                    Label("添加规则", systemImage: "plus")
                }
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 7) {
                        ForEach($model.rules) { $rule in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 10) {
                                    Toggle("启用", isOn: $rule.enabled).labelsHidden()
                                    TextField("名称", text: $rule.name).frame(width: 132)
                                    Picker("区域", selection: $rule.region) {
                                        ForEach(Region.allCases, id: \.self) { Text($0.rawValue) }
                                    }.labelsHidden().frame(width: 100)
                                    TextField("输入正则表达式", text: $rule.pattern)
                                        .font(.system(.body, design: .monospaced))
                                        .autocorrectionDisabled()
                                    Button {
                                        let id = rule.id
                                        model.rules.removeAll { $0.id == id }
                                    } label: { Image(systemName: "minus.circle") }
                                        .buttonStyle(.plain).foregroundStyle(.secondary)
                                        .disabled(model.rules.count == 1).help("删除规则")
                                }
                                if let problem = rule.problem { Text(problem).font(.caption).foregroundStyle(.red).padding(.leading, 28) }
                            }.id(rule.id)
                        }
                    }.padding(.horizontal, 4).padding(.vertical, 3)
                }
                .frame(height: model.rules.count == 1 ? 52 : 102)
                .onChange(of: model.rules.count) { old, count in
                    if count > old { scroll.scrollTo(model.rules.last?.id, anchor: .bottom) }
                }
            }
        }
        .padding(14)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .disabled(model.busy)
    }

    private var resultTable: some View {
        VStack(spacing: 10) {
            HStack {
                Text("识别结果").font(.headline)
                Text("\(model.rows.count) 项 · \(model.pendingCount) 待核对")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Picker("筛选规则", selection: $model.ruleFilter) {
                    Text("全部规则").tag(nil as UUID?)
                    ForEach(model.enabled) { rule in Text(rule.name).tag(Optional(rule.id)) }
                }.labelsHidden().frame(width: 116)
                Toggle("只看待核对", isOn: $model.onlyPending)
            }
            Table(model.visible, selection: $model.selection) {
                TableColumn("页码") { row in Text("\(row.id.page)").monospacedDigit() }.width(42)
                TableColumn("规则", value: \.name).width(min: 60, ideal: 85, max: 140)
                TableColumn("匹配内容") { row in
                    Text(row.value.isEmpty ? "—" : row.value).monospacedDigit().lineLimit(1).help(row.value)
                }
                TableColumn("状态") { row in
                    Text(row.status).foregroundStyle(row.pending ? Color.orange : Color.secondary)
                }.width(84)
            }
            .overlay {
                if model.visible.isEmpty {
                    VStack(spacing: 9) {
                        Image(systemName: "doc.text.magnifyingglass").font(.largeTitle)
                        Text(model.reader == nil ? "选择要识别的 PDF" :
                             model.rows.isEmpty ? "等待本机识别结果" : "没有符合筛选条件的结果")
                    }.foregroundStyle(.secondary).allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }
}

private struct Inspector: View {
    @ObservedObject var model: ReaderModel
    @State private var zoom = false
    @State private var draft = ""
    @State private var fullPage = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let row = model.selected {
                HStack {
                    Text("第 \(row.id.page) 页 · \(row.region.rawValue)").font(.headline)
                    Spacer()
                    Button { fullPage = false; zoom = true } label: { Label("放大", systemImage: "arrow.up.left.and.arrow.down.right") }
                }
                RegionPreview(reader: model.reader, row: row)
                    .onTapGesture { fullPage = false; zoom = true }
                    .sheet(isPresented: $zoom) {
                        VStack {
                            RegionPreview(reader: model.reader, row: row, fullPage: fullPage)
                            HStack {
                                if row.region == .header { Toggle("查看整页", isOn: $fullPage) }
                                Spacer()
                                Button("关闭") { zoom = false }.keyboardShortcut(.cancelAction)
                            }
                        }.padding().frame(width: 820, height: 600)
                    }
                if let error = row.error { Text(error).foregroundStyle(.red) }
                HStack {
                    Text("本机").foregroundStyle(.secondary)
                    Text(row.local.isEmpty ? "未匹配" : row.local).textSelection(.enabled).lineLimit(2)
                    Spacer()
                    if let lowest = row.hits.map(\.line.confidence).min() {
                        Text("\(Int(lowest * 100))%").foregroundStyle(.secondary).help("匹配行的最低识别置信度")
                    }
                }
                HStack {
                    Text("PC").foregroundStyle(.secondary)
                    Text(row.pc.map { $0.isEmpty ? "未匹配" : $0 } ?? "未发送")
                        .textSelection(.enabled).lineLimit(2)
                    Spacer()
                    Button("交给 PC 复核…") { model.prepare([row]) }.disabled(model.busy || row.error != nil)
                }
                Divider()
                HStack {
                    TextField("核对后填写或修正", text: $draft)
                    if let pc = row.pc, !pc.isEmpty {
                        Button("用 PC 值") { draft = pc }
                    }
                }.disabled(model.busy)
                HStack {
                    if row.confirmed != nil { Button("撤销确认") { model.confirm(row, value: nil) } }
                    else { Button("确认无值") { model.markAbsent(row) } }
                    Spacer()
                    Button("确认此项") { model.confirm(row, value: draft) }
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.disabled(model.busy)
            } else {
                Text("原图核对").font(.headline)
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "rectangle.dashed.badge.record").font(.largeTitle)
                    Text("选择左侧结果查看原图")
                    Text("未经确认，图片不会发送到 PC。").font(.callout)
                }.frame(maxWidth: .infinity).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(14).frame(maxHeight: .infinity)
        .background(.blue.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
        .onChange(of: model.selected?.id, initial: true) { draft = model.selected?.value ?? "" }
        .onChange(of: model.selected?.value) { draft = model.selected?.value ?? "" }
    }
}

private struct RegionPreview: View {
    let reader: PageReader?
    let row: ResultRow
    var fullPage = false
    private var area: RegionID { RegionID(page: row.id.page, region: fullPage ? .full : row.region) }
    private func position(_ box: CGRect) -> CGRect {
        guard fullPage && row.region == .header else { return box }
        let crop = Region.header.area
        return CGRect(x: crop.minX + box.minX * crop.width, y: crop.minY + box.minY * crop.height,
                      width: box.width * crop.width, height: box.height * crop.height)
    }
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .overlay {
                        GeometryReader { proxy in
                            ForEach(row.hits.indices, id: \.self) { index in
                                if let location = row.hits[index].line.box {
                                    let box = position(location)
                                    let w = proxy.size.width, h = proxy.size.height
                                    Rectangle().stroke(.orange, lineWidth: 2)
                                        .frame(width: box.width * w + 6, height: box.height * h + 6)
                                        .position(x: box.midX * w, y: box.midY * h)
                                }
                            }
                        }
                    }
            } else if row.error == nil { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: area) {
            image = nil
            let result = try? await reader?.preview(area)
            if !Task.isCancelled { image = result }
        }
    }
}

private struct ReviewSheet: View {
    let request: ReviewRequest
    let onSend: (ReviewRequest) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<RegionID>

    init(request: ReviewRequest, onSend: @escaping (ReviewRequest) -> Void) {
        self.request = request
        self.onSend = onSend
        // 整页图片需逐项勾选，避免批量复核时意外发送整页。
        _selected = State(initialValue: Set(request.areas.filter { $0.region == .header }))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("交给 PC 复核？", systemImage: "desktopcomputer").font(.title2.bold())
            Text("仅发送勾选的图片区域。PC 返回的结果需手动确认。")
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(request.areas, id: \.self) { area in
                        Toggle(isOn: Binding(get: { selected.contains(area) }, set: { checked in
                            if checked { selected.insert(area) } else { selected.remove(area) }
                        })) {
                            HStack {
                                Text("第 \(area.page) 页")
                                Spacer()
                                Text(area.region == .full ? "整页图片（需勾选）" : "右上角截图")
                                    .foregroundStyle(area.region == .full ? Color.orange : Color.secondary)
                            }
                        }
                    }
                }.padding(12)
            }
            .frame(height: min(210, CGFloat(request.areas.count) * 32 + 22))
            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            Text("目标  \(request.config.base.absoluteString)").textSelection(.enabled)
            if request.config.base.scheme == "http" {
                Text("当前为 HTTP 连接，请确认地址属于你的可信局域网。").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("确认发送 \(selected.count) 张") {
                    let areas = request.areas.filter { selected.contains($0) }
                    onSend(ReviewRequest(areas: areas, config: request.config))
                }.buttonStyle(.borderedProminent).disabled(selected.isEmpty)
            }
        }.padding(24).frame(width: 454)
    }
}
