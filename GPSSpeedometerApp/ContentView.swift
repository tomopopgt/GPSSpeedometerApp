import SwiftUI
import CoreLocation
import Combine

// MARK: - Overpass API レスポンス
struct OverpassResponse: Codable {
    let elements: [OverpassElement]
}
struct OverpassElement: Codable {
    let tags: [String: String]?
}

// MARK: - GPS ＆ エンジンシミュレーター
class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let locationManager = CLLocationManager()
    
    // GPSから取得する目標速度
    @Published var targetSpeed: Double = 0.0
    // アニメーション用に60fpsで滑らかに動く速度（針の描画用）
    @Published var smoothSpeed: Double = 0.0
    // 速度とギアから算出する擬似エンジン回転数
    @Published var pseudoRPM: Double = 0.0
    
    @Published var maxSpeed: Double = 0.0
    @Published var speedLimit: Int? = nil
    @Published var isSpeeding: Bool = false
    @Published var isAuthorized: Bool = false
    
    private var lastFetchLocation: CLLocation?
    private var isFetching = false
    private var displayLinkTimer: AnyCancellable?
    
    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
        
        // 60fpsで針を滑らかに動かすタイマー
        displayLinkTimer = Timer.publish(every: 1.0 / 60.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.updateEnginePhysics()
            }
    }
    
    // 滑らかな速度変化と擬似タコメーターの計算
    private func updateEnginePhysics() {
        // 1. スピードの滑らかな追従（ローパスフィルタ）
        smoothSpeed += (targetSpeed - smoothSpeed) * 0.05
        if abs(targetSpeed - smoothSpeed) < 0.1 { smoothSpeed = targetSpeed }
        
        // 2. 擬似タコメーター（RPM）の計算
        let idleRPM = 800.0
        let redline = 7500.0
        
        if smoothSpeed < 1.0 {
            // アイドリング時の微振動
            pseudoRPM = idleRPM + Double.random(in: -15...15)
        } else {
            // 仮想のギアチェンジ速度 (km/h)
            let gears = [35.0, 70.0, 115.0, 160.0, 220.0, 320.0]
            var prevMax = 0.0
            
            for maxSpeed in gears {
                if smoothSpeed <= maxSpeed {
                    // 現在のギアでの進行割合
                    let progress = (smoothSpeed - prevMax) / (maxSpeed - prevMax)
                    // シフトアップ後の最低RPM (1速以外は3000rpmまで落ちる設定)
                    let baseRPM = prevMax == 0.0 ? idleRPM : 3000.0
                    let calculatedRPM = baseRPM + (redline - baseRPM) * progress
                    
                    // エンジンの振動（ノイズ）を少し加える
                    pseudoRPM = calculatedRPM + Double.random(in: -30...30)
                    break
                }
                prevMax = maxSpeed
            }
        }
    }
    
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        
        let speedMs = location.speed
        if speedMs > 0 {
            let speedKmh = speedMs * 3.6
            DispatchQueue.main.async {
                self.targetSpeed = speedKmh
                if speedKmh > self.maxSpeed { self.maxSpeed = speedKmh }
                
                // 速度超過判定
                if let limit = self.speedLimit, speedKmh > Double(limit) + 5.0 {
                    self.isSpeeding = true
                } else {
                    self.isSpeeding = false
                }
            }
        } else {
            DispatchQueue.main.async {
                self.targetSpeed = 0.0
                self.isSpeeding = false
            }
        }
        
        // 100m移動ごとに制限速度をAPIから取得
        if lastFetchLocation == nil || location.distance(from: lastFetchLocation!) > 100 {
            fetchSpeedLimit(location: location)
        }
    }
    
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            isAuthorized = true; locationManager.startUpdatingLocation()
        default:
            isAuthorized = false
        }
    }
    func resetMaxSpeed() { maxSpeed = 0.0 }
    
    // OpenStreetMap API 連携 (変更なし)
    private func fetchSpeedLimit(location: CLLocation) {
        guard !isFetching else { return }
        isFetching = true
        lastFetchLocation = location
        
        let lat = location.coordinate.latitude
        let lon = location.coordinate.longitude
        let query = "[out:json][timeout:5];way(around:20,\(lat),\(lon))[\"maxspeed\"];out tags 1;"
        guard let url = URL(string: "https://overpass-api.de/api/interpreter") else { isFetching = false; return }
        
        var request = URLRequest(url: url); request.httpMethod = "POST"; request.httpBody = query.data(using: .utf8)
        
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(for: request)
                let response = try JSONDecoder().decode(OverpassResponse.self, from: data)
                if let element = response.elements.first, let maxSpeedStr = element.tags?["maxspeed"] {
                    let lower = maxSpeedStr.lowercased()
                    var speedVal: Double? = nil
                    if lower.contains("mph") {
                        let numStr = lower.replacingOccurrences(of: "mph", with: "").trimmingCharacters(in: .whitespaces)
                        if let mph = Double(numStr) { speedVal = mph * 1.60934 }
                    } else {
                        if let kmh = Double(maxSpeedStr.trimmingCharacters(in: .whitespaces)) { speedVal = kmh }
                    }
                    if let finalSpeed = speedVal {
                        DispatchQueue.main.async { self.speedLimit = Int(finalSpeed); self.isFetching = false }
                        return
                    }
                }
                DispatchQueue.main.async { self.isFetching = false }
            } catch {
                DispatchQueue.main.async { self.isFetching = false }
            }
        }
    }
}

// MARK: - カスタム・アナログメーター View
struct AnalogMeterView: View {
    var value: Double
    var maxValue: Double
    var title: String
    var color: Color
    var isRedline: Bool
    var digitalValue: Int
    var digitalUnit: String
    var tickCount: Int = 10
    
    var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            let sweepAngle = 240.0 // メーターの振り幅 (240度)
            let startAngle = 150.0 // 左下からスタート
            
            // 値の割合 (0.0 〜 1.0)
            let progress = min(max(value / maxValue, 0.0), 1.0)
            
            ZStack {
                // 背景の暗いトラック
                Circle()
                    .trim(from: 0.0, to: CGFloat(sweepAngle / 360.0))
                    .stroke(Color.gray.opacity(0.2), style: StrokeStyle(lineWidth: 18, lineCap: .round))
                    .rotationEffect(.degrees(startAngle))
                
                // メモリ（Ticks）
                ForEach(0...tickCount, id: \.self) { i in
                    let tickProgress = Double(i) / Double(tickCount)
                    let angle = startAngle + (sweepAngle * tickProgress)
                    
                    Rectangle()
                        .fill(Color.white.opacity(0.5))
                        .frame(width: 3, height: i % 2 == 0 ? 14 : 8)
                        .offset(y: -size / 2 + 10)
                        .rotationEffect(.degrees(angle))
                }
                
                // 光るアクティブなトラック
                Circle()
                    .trim(from: 0.0, to: CGFloat(sweepAngle / 360.0) * CGFloat(progress))
                    .stroke(isRedline ? Color.red : color, style: StrokeStyle(lineWidth: 18, lineCap: .round))
                    .rotationEffect(.degrees(startAngle))
                    .shadow(color: isRedline ? .red : color, radius: 8)
                
                // 針 (Needle)
                Rectangle()
                    .fill(isRedline ? Color.red : Color.white)
                    .frame(width: 4, height: size / 2.2)
                    .offset(y: -size / 4.4) // 中心から上へズラす
                    .rotationEffect(.degrees(startAngle + (sweepAngle * progress)))
                    .shadow(color: .white, radius: 4)
                
                // 中心点のキャップ
                Circle()
                    .fill(Color.black)
                    .frame(width: 24, height: 24)
                    .overlay(Circle().stroke(Color.gray, lineWidth: 2))
                
                // メーター内部のデジタルテキスト
                VStack(spacing: -5) {
                    Text("\(digitalValue)")
                        .font(.system(size: size * 0.25, weight: .black, design: .monospaced))
                        .foregroundColor(isRedline ? .red : .white)
                    
                    Text(title)
                        .font(.system(size: size * 0.08, weight: .bold, design: .rounded))
                        .foregroundColor(.gray)
                }
                .offset(y: size * 0.25) // 中心より少し下に配置
            }
            .frame(width: size, height: size)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
    }
}

// MARK: - メイン View
struct ContentView: View {
    @StateObject private var locationManager = LocationManager()
    @State private var isHUDMode = false
    @State private var hudColor: Color = .cyan
    
    let themeColors: [Color] = [.cyan, .green, .orange, .blue]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            
            VStack {
                // MARK: - ヘッダー（警告・設定）
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        if !locationManager.isAuthorized {
                            Text("⚠️ GPSの許可が必要です").font(.caption).bold().foregroundColor(.red)
                        } else {
                            Text("📡 GPS接続中").font(.caption).foregroundColor(.gray)
                        }
                    }
                    Spacer()
                    
                    // テーマカラー選択
                    HStack(spacing: 12) {
                        ForEach(themeColors, id: \.self) { color in
                            Circle()
                                .fill(color)
                                .frame(width: 22, height: 22)
                                .overlay(Circle().stroke(Color.white, lineWidth: hudColor == color ? 2 : 0))
                                .onTapGesture { hudColor = color }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 5)
                
                Spacer()
                
                // MARK: - スポーツカー風 2連メーター
                VStack(spacing: 30) {
                    
                    // 上段：タコメーター (RPM)
                    // 7000rpmを超えると赤く警告表示
                    let isRedline = locationManager.pseudoRPM > 7000
                    AnalogMeterView(
                        value: locationManager.pseudoRPM,
                        maxValue: 8000.0,
                        title: "x1000 RPM",
                        color: hudColor,
                        isRedline: isRedline,
                        digitalValue: Int(locationManager.pseudoRPM),
                        digitalUnit: "RPM",
                        tickCount: 16
                    )
                    .frame(height: 240)
                    
                    // 下段：スピードメーター & 制限速度
                    HStack(spacing: 20) {
                        
                        // OSM 制限速度標識
                        if let limit = locationManager.speedLimit {
                            ZStack {
                                Circle().fill(Color.white).frame(width: 60, height: 60)
                                Circle().stroke(Color.red, lineWidth: 7).frame(width: 60, height: 60)
                                Text("\(limit)")
                                    .font(.system(size: 26, weight: .black, design: .rounded))
                                    .foregroundColor(.black)
                            }
                            .offset(y: 40)
                        }
                        
                        // スピードメーター本体
                        AnalogMeterView(
                            value: locationManager.smoothSpeed,
                            maxValue: 240.0,
                            title: "km/h",
                            color: hudColor,
                            isRedline: locationManager.isSpeeding, // 速度超過で赤色に
                            digitalValue: Int(locationManager.smoothSpeed),
                            digitalUnit: "km/h",
                            tickCount: 12
                        )
                        .frame(width: 200, height: 200)
                    }
                }
                
                Spacer()
                
                // MARK: - HUD切替ボタン
                Button {
                    withAnimation(.spring()) {
                        isHUDMode.toggle()
                    }
                } label: {
                    HStack {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text(isHUDMode ? "HUD解除" : "HUDモード (画面反転)")
                    }
                    .font(.subheadline).bold().foregroundColor(.black)
                    .frame(maxWidth: .infinity).frame(height: 50)
                    .background(hudColor)
                    .cornerRadius(12)
                    .shadow(color: hudColor.opacity(0.5), radius: 5)
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 10)
            }
            .scaleEffect(x: isHUDMode ? -1 : 1, y: 1)
        }
    }
}

#Preview {
    ContentView()
}
