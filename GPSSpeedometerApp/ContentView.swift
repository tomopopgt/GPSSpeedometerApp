import SwiftUI
import CoreLocation
import Combine

// MARK: - Overpass APIのレスポンス構造体
struct OverpassResponse: Codable {
    let elements: [OverpassElement]
}

struct OverpassElement: Codable {
    let tags: [String: String]?
}

// MARK: - GPS位置情報 ＆ 速度計測マネージャー
class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let locationManager = CLLocationManager()
    
    @Published var currentSpeed: Double = 0.0 // 時速 (km/h)
    @Published var maxSpeed: Double = 0.0     // 最高速度 (km/h)
    @Published var speedLimit: Int? = nil     // 現在の制限速度 (km/h)
    @Published var isSpeeding: Bool = false   // 速度超過フラグ
    @Published var isAuthorized: Bool = false
    
    private var lastFetchLocation: CLLocation?
    private var isFetching = false
    
    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
    }
    
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        
        let speedMs = location.speed
        var speedKmh = 0.0
        
        if speedMs > 0 {
            speedKmh = speedMs * 3.6
            DispatchQueue.main.async {
                self.currentSpeed = speedKmh
                if speedKmh > self.maxSpeed {
                    self.maxSpeed = speedKmh
                }
            }
        } else {
            DispatchQueue.main.async {
                self.currentSpeed = 0.0
            }
        }
        
        // 速度超過判定（制限速度より5km/h以上オーバーしたら警告）
        DispatchQueue.main.async {
            if let limit = self.speedLimit, speedKmh > Double(limit) + 5.0 {
                self.isSpeeding = true
            } else {
                self.isSpeeding = false
            }
        }
        
        // API負荷対策: 前回の取得位置から100メートル以上移動した場合のみ制限速度を再取得する
        if lastFetchLocation == nil || location.distance(from: lastFetchLocation!) > 100 {
            fetchSpeedLimit(location: location)
        }
    }
    
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            isAuthorized = true
            locationManager.startUpdatingLocation()
        default:
            isAuthorized = false
        }
    }
    
    func resetMaxSpeed() {
        maxSpeed = 0.0
    }
    
    // MARK: - OpenStreetMap (Overpass API) で制限速度を取得
    private func fetchSpeedLimit(location: CLLocation) {
        guard !isFetching else { return }
        isFetching = true
        lastFetchLocation = location
        
        let lat = location.coordinate.latitude
        let lon = location.coordinate.longitude
        
        // 半径20m以内の道路の maxspeed タグを取得するクエリ
        let query = """
        [out:json][timeout:5];
        way(around:20,\(lat),\(lon))["maxspeed"];
        out tags 1;
        """
        
        guard let url = URL(string: "https://overpass-api.de/api/interpreter") else {
            isFetching = false
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = query.data(using: .utf8)
        
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(for: request)
                let response = try JSONDecoder().decode(OverpassResponse.self, from: data)
                
                if let element = response.elements.first, let maxSpeedStr = element.tags?["maxspeed"] {
                    // "65 mph" のようなマイル表記の対応
                    let lower = maxSpeedStr.lowercased()
                    var speedVal: Double? = nil
                    
                    if lower.contains("mph") {
                        let numStr = lower.replacingOccurrences(of: "mph", with: "").trimmingCharacters(in: .whitespaces)
                        if let mph = Double(numStr) { speedVal = mph * 1.60934 }
                    } else {
                        if let kmh = Double(maxSpeedStr.trimmingCharacters(in: .whitespaces)) { speedVal = kmh }
                    }
                    
                    if let finalSpeed = speedVal {
                        DispatchQueue.main.async {
                            self.speedLimit = Int(finalSpeed)
                            self.isFetching = false
                        }
                        return
                    }
                }
                
                DispatchQueue.main.async {
                    self.isFetching = false
                }
            } catch {
                print("Failed to fetch speed limit: \(error)")
                DispatchQueue.main.async {
                    self.isFetching = false
                }
            }
        }
    }
}

// MARK: - メイン View
struct ContentView: View {
    @StateObject private var locationManager = LocationManager()
    @State private var isHUDMode = false
    @State private var hudColor: Color = .green
    
    let themeColors: [Color] = [.green, .cyan, .orange, .blue]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            
            VStack {
                // MARK: - ヘッダー（警告・設定）
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        if !locationManager.isAuthorized {
                            Text("⚠️ GPSの許可が必要です")
                                .font(.caption).bold().foregroundColor(.red)
                        } else {
                            Text("📡 GPS接続中")
                                .font(.caption).foregroundColor(.gray)
                        }
                        
                        // 速度超過の警告メッセージ
                        if locationManager.isSpeeding {
                            Text("⚠️ 速度超過注意！")
                                .font(.headline).bold().foregroundColor(.red)
                        }
                    }
                    
                    Spacer()
                    
                    // テーマカラー選択
                    HStack(spacing: 12) {
                        ForEach(themeColors, id: \.self) { color in
                            Circle()
                                .fill(color)
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle().stroke(Color.white, lineWidth: hudColor == color ? 2 : 0)
                                )
                                .onTapGesture { hudColor = color }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                
                Spacer()
                
                // MARK: - 標識 ＆ 速度メーター
                HStack(alignment: .bottom, spacing: 20) {
                    
                    // 制限速度の標識表示
                    if let limit = locationManager.speedLimit {
                        ZStack {
                            Circle().fill(Color.white).frame(width: 70, height: 70)
                            Circle().stroke(Color.red, lineWidth: 8).frame(width: 70, height: 70)
                            Text("\(limit)")
                                .font(.system(size: 32, weight: .black, design: .rounded))
                                .foregroundColor(.black)
                        }
                        .padding(.bottom, 20)
                    } else {
                        // データがない場所
                        ZStack {
                            Circle().fill(Color.gray.opacity(0.3)).frame(width: 70, height: 70)
                            Text("--")
                                .font(.system(size: 32, weight: .black, design: .rounded))
                                .foregroundColor(.white.opacity(0.5))
                        }
                        .padding(.bottom, 20)
                    }
                    
                    // 速度メーター (警告時は赤に変わる)
                    let activeColor = locationManager.isSpeeding ? Color.red : hudColor
                    
                    VStack(spacing: -10) {
                        Text("\(Int(locationManager.currentSpeed))")
                            .font(.system(size: 140, weight: .black, design: .monospaced))
                            .foregroundColor(activeColor)
                            .shadow(color: activeColor.opacity(0.8), radius: isHUDMode ? 15 : 5)
                        
                        Text("km/h")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .foregroundColor(activeColor.opacity(0.8))
                    }
                }
                
                Spacer()
                
                // MARK: - サブ情報 ＆ HUD切替ボタン
                VStack(spacing: 20) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最高速度").font(.caption).foregroundColor(.gray)
                            Text("\(Int(locationManager.maxSpeed)) km/h").font(.title3).bold().foregroundColor(.white)
                        }
                        Spacer()
                        Button("リセット") {
                            locationManager.resetMaxSpeed()
                        }
                        .font(.caption).bold().foregroundColor(.gray)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().stroke(Color.gray, lineWidth: 1))
                    }
                    .padding(.horizontal, 30)
                    
                    Button {
                        withAnimation(.spring()) {
                            isHUDMode.toggle()
                        }
                    } label: {
                        HStack {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text(isHUDMode ? "HUD解除 (通常表示に戻す)" : "HUDモード開始 (画面左右反転)")
                        }
                        .font(.headline).bold().foregroundColor(.black)
                        .frame(maxWidth: .infinity).frame(height: 54)
                        .background(hudColor)
                        .cornerRadius(16)
                        .shadow(color: hudColor.opacity(0.5), radius: 8)
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.bottom, 20)
            }
            // HUDモード時の左右反転マジック
            .scaleEffect(x: isHUDMode ? -1 : 1, y: 1)
        }
    }
}

#Preview {
    ContentView()
}
