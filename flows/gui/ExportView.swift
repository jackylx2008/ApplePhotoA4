import SwiftUI
import Photos

struct ExportView: View {
    @ObservedObject var model: ExportModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 22, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text("照片转 PDF").font(.title2.bold())
                    Text("按拍摄时间从早到晚，合并为一个文件").foregroundStyle(.secondary)
                }
                Spacer()
                access
            }
            .padding(.bottom, 24)
            HStack(spacing: 24) {
                controls.frame(width: 360)
                PaperPreview(image: model.thumbnail, takenAt: model.batch?.assets.firstObject?.creationDate)
            }
            .padding(.bottom, 24)
            Divider()
            HStack(spacing: 12) {
                status
                Spacer(minLength: 0)
                actions
            }
            .frame(minHeight: 42)
            .padding(.top, 16)
        }
        .padding(26)
        .frame(width: 686)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccess()
        }
    }

    @ViewBuilder private var access: some View {
        switch model.status {
        case .authorized:
            Label("系统照片图库", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
        case .limited:
            Button("仅可访问部分照片", action: model.settings).buttonStyle(.link)
        case .denied, .restricted:
            Label("未获得照片权限", systemImage: "lock.fill").foregroundStyle(.orange)
        default:
            Label("系统照片图库", systemImage: "photo.stack").foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("拍摄时间").font(.headline)
                Spacer()
                Picker("精度", selection: $model.range.wholeDays) {
                    Text("按天").tag(true)
                    Text("按分钟").tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 152)
            }
            HStack {
                Button("今天") { select(1) }
                Button("昨天") { select(1, ending: Calendar.current.date(byAdding: .day, value: -1, to: Date())!) }
                Button("近 7 天") { select(7) }
                Button("近 30 天") { select(30) }
            }
            .buttonStyle(.bordered)
            VStack(spacing: 13) {
                dateRow("开始", $model.range.start)
                dateRow("结束", $model.range.end)
            }
            .padding(14)
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            Text(model.range.wholeDays ? "按本机时区筛选，包含开始和结束当天。" : "按本机时区筛选，包含结束时间所在的整分钟。")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            Toggle("允许从 iCloud 下载照片", isOn: $model.allowCloud)
                .toggleStyle(.switch).controlSize(.small)
        }.disabled(model.busy)
    }

    private func select(_ days: Int, ending: Date = Date()) {
        var selection = TimeRange.recent(days, ending: ending)
        selection.wholeDays = model.range.wholeDays
        model.range = selection
    }

    private func dateRow(_ label: String, _ value: Binding<Date>) -> some View {
        HStack {
            Text(label)
            Spacer()
            DatePicker(label, selection: value,
                       displayedComponents: model.range.wholeDays ? [.date] : [.date, .hourAndMinute])
                .labelsHidden().datePickerStyle(.field).fixedSize()
            CalendarButton(label: label, date: value)
        }
    }

    @ViewBuilder private var status: some View {
        if model.exporting {
            VStack(alignment: .leading, spacing: 6) {
                Text("正在导出  \(model.completed) / \(model.count) 页").monospacedDigit()
                ProgressView(value: Double(model.completed), total: Double(model.count))
            }
        } else if model.denied {
            Text("请在系统设置中允许 ApplePhotoA4 访问照片。")
        } else if let file = model.saved {
            Label(model.message, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            Button("打开 PDF") { NSWorkspace.shared.open(file) }.buttonStyle(.link)
            Button("在 Finder 中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }.buttonStyle(.link)
        } else {
            if model.reading { ProgressView().controlSize(.small) }
            Text(model.message.isEmpty ? "选择时间范围后，点击「读取照片」。" : model.message)
                .foregroundStyle(model.problem ? Color.red : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var actions: some View {
        if model.exporting {
            Button("取消导出", action: model.cancel)
        } else if model.denied {
            Button("打开照片权限设置", action: model.settings).buttonStyle(.borderedProminent)
        } else {
            if model.count > 0 {
                Button("重新读取") { Task { await model.read() } }
            }
            Button(model.count > 0 ? "导出 PDF…" : "读取照片") {
                Task {
                    if model.count > 0 { await model.save() }
                    else { await model.read() }
                }
            }
            .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            .disabled(model.busy)
        }
    }
}

private struct CalendarButton: View {
    let label: String
    @Binding var date: Date
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "calendar").foregroundStyle(.blue).font(.title3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("选择\(label)日期")
        .popover(isPresented: $shown) {
            DatePicker(label, selection: $date, displayedComponents: .date)
                .labelsHidden().datePickerStyle(.graphical).padding()
                .onChange(of: date) { shown = false }
        }
    }
}

private struct PaperPreview: View {
    let image: NSImage?
    let takenAt: Date?
    private let scale = 147 / A4PDF.paper.width

    var body: some View {
        let frame = A4PDF.photoFrame(image?.size ?? CGSize(width: 3, height: 4))
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: frame.width * scale, height: frame.height * scale).clipped()
                } else {
                    Canvas { context, size in
                        let w = size.width, h = size.height
                        context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                            Gradient(colors: [Color(red: 0.49, green: 0.76, blue: 1), .white]),
                            startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
                        context.fill(Path(ellipseIn: CGRect(x: w*0.65, y: h*0.17, width: 22, height: 22)),
                                     with: .color(Color(red: 1, green: 0.89, blue: 0.58)))
                        for (i, level) in [0.47, 0.62, 0.79].enumerated() {
                            var hill = Path()
                            hill.move(to: CGPoint(x: 0, y: h))
                            for x in 0...Int(w) {
                                let t = CGFloat(x) / w
                                let y = level + 0.12 * sin(t * 4.8 + CGFloat(i) * 2.6 - 2.8)
                                hill.addLine(to: CGPoint(x: CGFloat(x), y: y*h))
                            }
                            hill.addLine(to: CGPoint(x: w, y: h))
                            context.fill(hill, with: .color([Color.cyan.opacity(0.52), .teal, .indigo][i]))
                        }
                    }.frame(width: frame.width * scale, height: frame.height * scale)
                }
                Text(takenAt.map(A4PDF.timestamp) ?? "2026-01-01 12:34:56")
                    .font(.system(size: 7, weight: .medium)).monospacedDigit().foregroundStyle(.black)
                    .frame(height: A4PDF.captionHeight * scale)
            }
            .frame(width: 147, height: A4PDF.paper.height * scale, alignment: .top)
            .background(Rectangle().fill(.white).shadow(color: .black.opacity(0.13), radius: 6, y: 3))
            Text(image == nil ? "A4 纵向 · 布局示意" : "A4 纵向 · 首页预览")
                .font(.headline).padding(.top, 16)
            Text("贴顶铺满纸宽，长图上下居中裁切")
                .foregroundStyle(.secondary).font(.callout).padding(.top, 5)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .background(.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
    }
}
