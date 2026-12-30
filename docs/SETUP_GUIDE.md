# PassiveStressTracker 安裝與自動重簽完整教學

本文件提供從零開始建置、部署至 iPhone 與 Apple Watch，以及設定免費帳號 7 天自動重簽的完整步驟。

---

## 1. 前置需求

- **macOS**：支援 Xcode 16 以上版本
- **Xcode**：Xcode 16+（含 iOS 與 watchOS 平台工具）
- **XcodeGen**：透過 Homebrew 安裝
  ```zsh
  brew install xcodegen
  ```
- **實體裝置**：
  - iPhone：iOS 17.0 以上
  - Apple Watch：watchOS 10.0 以上

---

## 2. 開啟開發者模式與信任憑證

### iPhone
1. 前往 **設定 → 隱私權與安全性 → 開發者模式**。
2. 開啟開關並依照提示重新啟動 iPhone。
3. 重開機後輸入密碼並確認啟用開發者模式。

### Apple Watch
1. 先將 iPhone 透過傳輸線連上 Mac，並開啟 Xcode 確認裝置已辨識。
2. 在手錶上前往 **設定 → 隱私權與安全性 → 開發者模式**。
3. 開啟開關並重新啟動 Apple Watch，重開機後確認啟用。

### 免費帳號首次安裝後信任憑證
1. 首次從 Xcode 安裝 App 到 iPhone 後，會提示「未受信任的開發者」。
2. 前往 **設定 → 一般 → VPN 與裝置管理**。
3. 點選你的個人開發者 Apple ID 憑證並按下 **信任**。

---

## 3. 專案設定與首次安裝（含防雷紅線）

### 修改 Team ID 與 Bundle ID
1. 開啟根目錄的 `project.yml`：
   - 將 `YOUR_TEAM_ID` 改為你的 Team ID（也可在生成專案後於 Xcode `Signing & Capabilities` 選擇）。
   - 將所有 `com.yourname.passivestress` 改為你自己的唯一識別碼（例如 `com.example.passivestress`）。
2. 若你使用 `AppSources/Shared/AppGroupStore.swift` 或 `AppSources/iOS/StressSyncCoordinator.swift`，請同步更新其中的 `defaultAppGroupID` 與 `appRefreshTaskIdentifier`。
3. 執行以下命令生成 Xcode 專案：
   ```zsh
   xcodegen generate
   ```

### iPhone 首次有線安裝與啟用 Wi-Fi 無線配對
1. 用傳輸線連接 iPhone 與 Mac，開啟 `PassiveStressTracker.xcodeproj`。
2. 選擇 `PassiveStressTracker` scheme 與你的 iPhone，按下 **Run (⌘R)** 完成首次安裝。
3. 在 Xcode 選單列開啟 **Window → Devices and Simulators**，選取你的 iPhone，勾選 **Connect via network** 啟用 Wi-Fi 無線部署。

### Apple Watch 安裝關鍵防雷
1. **取消勾選 `Debug executable`**：
   - 在 Xcode 上方 scheme 選單切換到 `PassiveStressTrackerWatch` → **Edit Scheme...** → **Run → Info**。
   - **取消勾選 `Debug executable`**。
   - 原因：watchOS 背景除錯器附掛容易導致啟動卡死與手錶異常噴電。
2. **嚴禁透過 iPhone 內建「Watch」App 手動安裝**：
   - 免費帳號簽章下透過 iPhone 的 Watch App 手動點擊安裝，經常造成憑證驗證失敗或卡在安裝圈圈。請務必改用 Xcode 直接指定手錶目標安裝，或使用 `./scripts/smart_resign.sh --force --with-watch`。
3. **首次授權**：
   - 首次開啟 iPhone 與 Watch App 時，請允許 **HealthKit（健康）** 讀取權限與 **通知** 權限，以確保背景監聽與提醒正常運作。

---

## 4. 設定 iPhone 7 天自動重簽（`smart_resign.sh` + `launchd`）

免費個人 Apple ID 的簽章效期為 **7 天**。本專案內建 `scripts/smart_resign.sh`，配合 macOS `launchd` 每 2 小時檢查一次真實 `ExpirationDate`：只有在**到期前 12 小時內**且**裝置同處 Wi-Fi 可連線狀態**時，才會自動重新簽章並無線覆蓋安裝。

### 步驟 4-1：查詢裝置 UUID
執行以下指令取得 iPhone 與 Apple Watch 的 CoreDevice UUID：
```zsh
xcrun devicectl list devices
```

### 步驟 4-2：建立 `scripts/resign.env`
複製範本檔案並填入你的資訊（`scripts/resign.env` 已被 `.gitignore` 忽略，不會被提交）：
```zsh
cp scripts/resign.env.example scripts/resign.env
```
編輯 `scripts/resign.env`：
```zsh
BUNDLE_ID="com.example.passivestress"
DEVICE_UUID="你的-iPhone-UUID"
WATCH_UUID="你的-Watch-UUID"
RESIGN_TZ="Asia/Taipei"
SCHEME_NAME="PassiveStressTracker"
```

### 步驟 4-3：掛載 `launchd` 背景排程
執行一鍵安裝腳本（會自動替換 `__REPO_ROOT__` 並載入 `~/Library/LaunchAgents/`）：
```zsh
chmod +x scripts/install_launchd.sh scripts/smart_resign.sh
./scripts/install_launchd.sh
```

### 步驟 4-4：驗證指令
- 乾跑檢查（未到期前 12 小時會安全略過）：
  ```zsh
  ./scripts/smart_resign.sh
  ```
- 檢視 `launchd` 排程狀態：
  ```zsh
  launchctl print gui/$(id -u)/com.example.passivestress.resign
  ```
- 檢視續簽紀錄：
  ```zsh
  tail -n 30 scripts/resign.log
  ```

---

## 5. Apple Watch 7 天手動續簽與常見排錯

### 為何預設排程不自動推送 Watch？
`launchd` 預設不帶 `--with-watch`，原因在於 watchOS 無線連線常處於休眠狀態，背景排程反覆嘗試推送容易遇到 `CoreDeviceError 4016` 並反覆喚醒手錶造成發燙與耗電。

### 安全續簽流程
當手錶即將到期或已到期時，確認手錶亮屏並連上同一 Wi-Fi（或靠近 iPhone），手動執行：
```zsh
./scripts/smart_resign.sh --force --with-watch
```
或在 Xcode 直接選擇 `PassiveStressTrackerWatch` scheme 按一次 Run 補推。

### 常見排錯
- **`找不到 Xcode 專案`**：確認已先執行 `xcodegen generate`。
- **`目標裝置目前未就緒`**：確認 iPhone 與 Mac 連上同一個 Wi-Fi 且未開啟 VPN 阻擋區域網路，或先接線一次重新配對。
- **`xcodebuild 編譯或簽章失敗`**：查看 `scripts/last_build.log`，確認 Xcode 已登入個人 Apple ID 且 `project.yml` 的 Team ID / Bundle ID 設定正確。
- **使用付費帳號啟用 App Groups**：可參考 `project.yml.paid.example` 覆蓋為 `project.yml` 並重新執行 `xcodegen generate`。
