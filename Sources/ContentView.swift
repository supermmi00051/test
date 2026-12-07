import SwiftUI
import PhotosUI

struct SampleLayerPreview: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        layer.frame = uiView.bounds
    }
}

struct ContentView: View {
    @StateObject private var monitor = SystemMonitor()
    @StateObject private var speed = SpeedEngine()
    @StateObject private var pip: PipHudController
    @State private var selectedItem: PhotosPickerItem? = nil

    init() {
        let m = SystemMonitor()
        let s = SpeedEngine()
        _monitor = StateObject(wrappedValue: m)
        _speed = StateObject(wrappedValue: s)
        _pip = StateObject(wrappedValue: PipHudController(monitor: m, speed: s))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Button(action: {
                    if speed.mode == .stop { speed.setMode(.both) }
                    pip.togglePip()
                }) {
                    Text(pip.isPipActive ? "關閉懸浮畫中畫" : "啟動原生監控＋彈出彩虹畫中畫")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(
                            LinearGradient(colors: [.pink, .purple, .blue], startPoint: .leading, endPoint: .trailing)
                        )
                        .cornerRadius(14)
                }

                HStack(spacing: 8) {
                    ForEach(NetMode.allCases, id: \.self) { m in
                        Button(action: { speed.setMode(m) }) {
                            Text(m.rawValue)
                                .font(.subheadline.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(speed.mode == m ? Color.blue.opacity(0.15) : Color.white)
                                .foregroundColor(speed.mode == m ? .blue : .primary)
                                .cornerRadius(10)
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(speed.mode == m ? Color.blue : Color.gray.opacity(0.3), lineWidth: 1))
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button("預設漸層灰") {
                        pip.backgroundImage = nil
                    }
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.white)
                    .cornerRadius(10)

                    PhotosPicker(selection: $selectedItem, matching: .images) {
                        Text("選擇相簿圖片背景")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.white)
                            .cornerRadius(10)
                    }
                    .onChange(of: selectedItem) { item in
                        Task {
                            if let data = try? await item?.loadTransferable(type: Data.self),
                               let img = UIImage(data: data) {
                                await MainActor.run { pip.backgroundImage = img }
                            }
                        }
                    }
                }

                SampleLayerPreview(layer: pip.sampleLayer)
                    .frame(height: 190)
                    .cornerRadius(28)
                    .shadow(color: .black.opacity(0.1), radius: 10, y: 4)

                VStack(alignment: .leading, spacing: 8) {
                    Text("系統核心直讀：總計 \(Int(round(monitor.totalCPU)))%（節能 \(Int(round(monitor.eCoreCPU)))% / 效能 \(Int(round(monitor.pCoreCPU)))%）")
                        .font(.footnote.bold())
                        .foregroundColor(.green)
                    Text("機身溫度狀態：\(monitor.thermalLabel)（電量 \(monitor.batteryPercent)%）")
                        .font(.footnote.bold())
                        .foregroundColor(.orange)
                    TextField("選填：輸入自訂區域網路接收網址", text: $speed.customEndpoint)
                        .textFieldStyle(.roundedBorder)
                        .font(.footnote)
                }
                .padding(12)
                .background(Color.white)
                .cornerRadius(12)
            }
            .padding(16)
        }
        .background(Color(red: 0.93, green: 0.94, blue: 0.96).ignoresSafeArea())
    }
}
