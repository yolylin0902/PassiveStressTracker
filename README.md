# PassiveStressTracker（生理節律）

100% 全被動、本機優先（Local-First）的 Apple Watch + iPhone 壓力與自律神經追蹤系統。免手動問卷、免複雜設定，直接透過 HealthKit 既有心率、HRV（SDNN）、步數與睡眠資料推算每日節律與能量狀態。

> [!WARNING]
> **醫療免責聲明**：本專案僅供個人作息觀察與技術研究參考，**非醫療診斷設備**，亦不構成任何醫療建議。若有健康疑慮，請諮詢專業醫療人員。

## 核心特色

- **100% 全被動 Local-First**：不依賴外部雲端伺服器、無帳號系統、無手動問卷。
- **Apple Vitals 深色極簡視覺**：對齊原廠「健康／生命徵象」視覺語言（參見 [`docs/APPLE_DESIGN_SYSTEM.md`](docs/APPLE_DESIGN_SYSTEM.md)）。
- **純 Swift 核心引擎 (`StressCore`)**：獨立於 UI 的演算法套件，可直接執行 `swift test` 單元測試。
- **Watch 端獨立背景提醒**：支援高壓即時監聽與起床早安通知，並內建 1 分鐘減壓呼吸引導。
- **iPhone 儀表板與睡前整理**：提供當日曲線、近 7 日趨勢、能源/恢復/壓力/心率詳細視圖與 23:45 睡前節律整理。
- **免費帳號 7 天自動重簽腳本**：透過 `scripts/smart_resign.sh` + `launchd` 監看真實 `ExpirationDate`，到期前 12 小時內且同 Wi-Fi 自動續簽。

## 系統架構

- `StressCore/`：純 Swift 演算法核心套件（壓力分數、能量電池、夜間惡夢偵測、動態作息學習、模型與單元測試）。
- `AppSources/iOS/`：iPhone 儀表板、各指標詳細子頁、通知管理、歷史快取與背景同步協調器。
- `AppSources/WatchApp/`：Apple Watch 主畫面、能量頁、減壓呼吸引導與背景監聽協調器。
- `AppSources/Shared/`：`HealthKitManager`、`AppGroupStore`、`WatchConfigSync`、`MockDataSeeder` 等雙端共用模組。
- `AppSources/NotificationExtension/`：睡前節律預覽通知擴充（免費帳號預設不嵌入，詳見下方對照表）。
- `Config/`：Info.plist 與 entitlements 設定檔。
- `scripts/`：參數化自動重簽腳本 (`smart_resign.sh`)、`resign.env.example`、`launchd` plist 範本與一鍵安裝腳本 (`install_launchd.sh`)。

## 免費 Apple ID vs. 付費 Apple Developer Program

| 項目 | 免費 Personal Team | 付費 Apple Developer Program |
|---|---|---|
| 簽章效期 | 7 天（可搭配本專案 `smart_resign.sh` 自動續簽） | 1 年（TestFlight 為 90 天） |
| App ID 上限 | 同時最多 3 個（預設停用 `BedtimeWrapUpExtension` 以保留額度） | 無 3 個限制 |
| App Groups | 不支援（使用 `project.yml` 預設配置） | 支援（可參考 `project.yml.paid.example`） |
| TestFlight 分發 | 不支援 | 支援 |

## 快速開始

1. 安裝工具：`Xcode`（16+）與 `XcodeGen`（`brew install xcodegen`）。
2. 修改 `project.yml` 中的 `DEVELOPMENT_TEAM` 與 `PRODUCT_BUNDLE_IDENTIFIER`（詳見下方安裝手冊）。
3. 執行 `xcodegen generate` 生成 `PassiveStressTracker.xcodeproj`。
4. 完整步驟（開啟開發者模式、信任憑證、Watch 防雷、7 天自動重簽設定）請閱讀：
   - **[`docs/SETUP_GUIDE.md`](docs/SETUP_GUIDE.md)**

## 授權

本專案採用 [MIT License](LICENSE)。
