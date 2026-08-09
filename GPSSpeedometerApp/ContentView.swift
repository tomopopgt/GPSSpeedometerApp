import SwiftUI
import CoreLocation
import Combine

// MARK: - GPS位置情報 ＆ 速度計測マネージャー
class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let locationManager = CLLocationManager()
    
    @Published var currentSpeed: Double = 0.0 // 時速 (km/h)
    @Published var maxSpeed: Double = 0.0     // 最高速度 (km/h)
    @Published var isAuthorized: Bool = false
    
    override init() {
        super.init()
        locationManager.delegate = self
        // 自動車向けの高精度GPSモードに設定
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
    }
    
    // GPS位置情報が更新された時に呼ばれる
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        
        // location.speed は m/s (メートル/秒) で取得される (取得不可時は負の値)
        let speedMs = location.speed
        if speedMs > 0 {
            let speedKmh = speedMs * 3.6 // m/s を km/h に変換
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
    }
    
    // 位置情報の許可状態が変わった時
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
}

// MARK: - メイン View
struct ContentView: View {
    @StateObject private var locationManager = LocationManager()
    @State private var isHUDMode = false     // HUD（画面反転）モード
    @State private var hudColor: Color = .green // ネオンカラー設定
    
    let themeColors: [Color] = [.green, .cyan, .orange, .red]

    var body: some View {
        ZStack {
            // 夜間やフロントガラス反射に最適な黒背景
            Color.black.ignoresSafeArea()
            
            VStack {
                // MARK: - ヘッダー（警告 ＆ テーマカラー選択）
                HStack {
                    if !locationManager.isAuthorized {
                        Text("⚠️ GPSの許可が必要です")
                            .font(.caption)
                            .bold()
                            .foregroundColor(.red)
                    } else {
                        Text("📡 GPS接続中")
                            .font(.caption)
                            .foregroundColor(.gray)
                    }
                    
                    Spacer()
                    
                    // メーターのテーマカラー変更ボタン
                    HStack(spacing: 12) {
                        ForEach(themeColors, id: \.self) { color in
                            Circle()
                                .fill(color)
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle()
                                        .stroke(Color.white, lineWidth: hudColor == color ? 2 : 0)
                                )
                                .onTapGesture {
                                    hudColor = color
                                }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                
                Spacer()
                
                // MARK: - メイン速度表示 (デジタルメーター)
                VStack(spacing: -10) {
                    Text("\(Int(locationManager.currentSpeed))")
                        .font(.system(size: 140, weight: .black, design: .monospaced))
                        .foregroundColor(hudColor)
                        .shadow(color: hudColor.opacity(0.8), radius: isHUDMode ? 15 : 5)
                    
                    Text("km/h")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundColor(hudColor.opacity(0.8))
                }
                
                Spacer()
                
                // MARK: - サブ情報 ＆ HUD切替ボタン
                VStack(spacing: 20) {
                    // 最高速度の表示
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最高速度")
                                .font(.caption)
                                .foregroundColor(.gray)
                            Text("\(Int(locationManager.maxSpeed)) km/h")
                                .font(.title3)
                                .bold()
                                .foregroundColor(.white)
                        }
                        
                        Spacer()
                        
                        Button("リセット") {
                            locationManager.resetMaxSpeed()
                        }
                        .font(.caption)
                        .bold()
                        .foregroundColor(.gray)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().stroke(Color.gray, lineWidth: 1))
                    }
                    .padding(.horizontal, 30)
                    
                    // HUD（ヘッドアップディスプレイ）切り替えボタン
                    Button {
                        withAnimation(.spring()) {
                            isHUDMode.toggle()
                        }
                    } label: {
                        HStack {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text(isHUDMode ? "HUD解除 (通常表示に戻す)" : "HUDモード開始 (画面左右反転)")
                        }
                        .font(.headline)
                        .bold()
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(hudColor)
                        .cornerRadius(16)
                        .shadow(color: hudColor.opacity(0.5), radius: 8)
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.bottom, 20)
            }
            // 💡 左右反転マジック！(scaleEffect の x に -1 を指定すると鏡写しになる)
            .scaleEffect(x: isHUDMode ? -1 : 1, y: 1)
        }
    }
}

#Preview {
    ContentView()
}
