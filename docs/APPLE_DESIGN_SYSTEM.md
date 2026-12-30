# Apple Health & Vitals 設計系統規範 (`APPLE_DESIGN_SYSTEM`)

本規範係透過逆向工程原生 iOS 26 / watchOS 26「健康（Health）」、「生命徵象（Vitals）」、「睡眠分數」與「正念（Mindfulness）」介面截圖所萃取之 SwiftUI 實作標準，作為本專案長期視覺一致性依據。

---

## 1. 色彩系統（Dark Mode 為主）

### 1.1 背景與表面層級
| 層級 | 說明 | Hex 色碼 | SwiftUI 實作建議 |
| :--- | :--- | :--- | :--- |
| **L0 畫布底色** | iOS 詳細頁與圖表區純黑背景 | `#000000` | `Color.black`（深色模式強制純黑） |
| **L1 標準卡片** | iOS 摘要卡片、睡眠分數卡、底部膠囊列 | `#1C1C1E` | `Color(red: 0x1C/255, green: 0x1C/255, blue: 0x1E/255)` |
| **L2 內嵌高亮** | 選中狀態 Segmented Pill、資訊按鈕底色 | `#2C2C2E` ～ `#48484A` | `.white.opacity(0.14)` |
| **L1 Watch 卡片** | watchOS 生命徵象半透明深藍摘要卡 | `#14273D` | `.white.opacity(0.08)` 疊加於漸層底色之上 |
| **L1 Watch 正念卡** | watchOS 正念深青綠卡片 | `#062E29` | `Color(red: 0x06/255, green: 0x2E/255, blue: 0x29/255)` |

### 1.2 文字與線條透明度層級
- **主文字（數值、大標題）**：`#FFFFFF`（`100%`）
- **次級文字（日期、單位、副標、座標軸標籤）**：`#8E8E93`（約 `.white.opacity(0.58)`）
- **輔助細節（Chevron 箭頭、弱化圖示）**：`.white.opacity(0.35)`
- **圖表網格線與分隔線**：`.white.opacity(0.09)`（水平實線 `0.5pt`，垂直虛線 `dash: [2, 3]`）

### 1.3 三種壓力狀態強調色與原廠風漸層
| 狀態 | 語意 | 主強調色 (Hex) | 次漸層／微光色 (Hex) | Watch 頂部微光底色 |
| :--- | :--- | :--- | :--- | :--- |
| **`calm`（平穩）** | 落在個人典型區間帶內 | `#59B3FF`（Vitals 藍） / `#00E5C4`（正念青綠） | `#235A94` | `#143B64` → `#000000` |
| **`elevated`（微幅波動）** | 輕度偏移或恢復偏低 | `#FF9F0A`（健康琥珀橘） | `#FFB340` | `#523007` → `#000000` |
| **`strained`（緊繃）** | 靜止持續高負荷 | `#FF375F`（健康心率紅） | `#FF5E3A` | `#591222` → `#000000` |
| **`activeFiltered`（過濾）** | 走路／運動偽影 | `#8E8E93`（中性灰） | `#636366` | — |

### 1.4 原廠健康類別識別色
- **心率 / HRV（SDNN）**：`#FF375F`
- **生命徵象（Vitals）**：`#59B3FF`
- **睡眠 / 恢復分數**：`#7D7AFF`（深睡 `#5E5CE6`、核心 `#0A84FF`、REM `#38D2FF`、清醒 `#FF5E3A`）
- **血氧飽和度**：`#38A5FF`
- **正念 / 呼吸**：`#00E5C4`

---

## 2. 字體與排版規範

### 2.1 關鍵數字指標（KPI）
- **數值本身**：一律使用 `SF Pro Rounded`，並加上 `.monospacedDigit()` 防止跳動。
  - iOS 詳細頁大數字：`.font(.system(size: 34, weight: .bold, design: .rounded))`
  - iOS 卡片數字：`.font(.system(size: 28, weight: .bold, design: .rounded))`
  - Watch 摘要卡大字：`.font(.system(size: 32, weight: .bold, design: .rounded))`
- **單位文字對齊**：縮小至 `15pt`（`.semibold`、`#8E8E93`），透過 `HStack(alignment: .firstTextBaseline, spacing: 4)` 與主數字**基線對齊**：
  ```swift
  HStack(alignment: .firstTextBaseline, spacing: 4) {
      Text("95")
          .font(.system(size: 30, weight: .bold, design: .rounded))
          .monospacedDigit()
          .foregroundStyle(.white)
      Text("毫秒")
          .font(.system(size: 15, weight: .semibold, design: .rounded))
          .foregroundStyle(Color(red: 0x8E/255, green: 0x8E/255, blue: 0x93/255))
  }
  ```

### 2.2 卡片標題與資訊層級
- **區塊大標（如「已釘選」、「重點」）**：`.font(.system(size: 22, weight: .bold, design: .rounded))`
- **卡片類別標題（圖示 + 名稱）**：`.font(.system(size: 15, weight: .semibold, design: .rounded))`，搭配類別識別色。
- **時間戳與說明內文**：`.font(.system(size: 13, weight: .regular, design: .rounded))`，色碼 `#8E8E93`。

---

## 3. 卡片與版面幾何

- **iOS 主卡片圓角**：`RoundedRectangle(cornerRadius: 22, style: .continuous)`
- **iOS 單列膠囊資訊卡**（如「正常範圍 | 5 次測量」）：`Capsule()` 或 `cornerRadius: 20`，垂直內距 `14pt`、水平 `18pt`。
- **標準卡片內距（Padding）**：`16pt`（全方向）；雙欄 Bento 卡片可縮減為 `14pt`。
- **卡片間距**：垂直 `VStack(spacing: 14)`；雙欄 `LazyVGrid` 欄距 `12pt`。
- **頂部大型摘要卡標準結構**（對標「睡眠分數」與「已釘選」卡片）：
  1. **Header Row**：左側 `Label(類別, systemImage: ...)`（類別色）＋ 右側 `時間戳 + chevron.right`（`#8E8E93`）。
  2. **Content Row**：左側大字狀態／數值（基線對齊單位）＋ 右側微型視覺化（典型區間帶縮圖、圓環量表或點陣圖）。
  3. **Footer Divider（選用）**：`0.5pt` `.white.opacity(0.08)` 分隔線下方放單行白話洞察摘要。

---

## 4. Swift Charts 圖表細節

1. **個人典型區間帶（Typical Range Band）**：
   - 使用 `RectangleMark(yStart: .value("Lower", 0.0), yEnd: .value("Upper", 0.45))`，填入半透明 Vitals 藍（`#235A94` @ `0.32`～`0.38`），並於上緣加 `RuleMark` 細線（`.white.opacity(0.14)`、`lineWidth: 1`）。
2. **折線與空心發光錨點**：
   - 連續曲線採用 `.interpolationMethod(.catmullRom)`，`StrokeStyle(lineWidth: 2.5, lineCap: .round)`，下方搭配由 `0.26` 遞減至 `0.0` 的垂直漸層 `AreaMark`。
   - 重要節點（最新點或 Vitals 指標）繪製**黑底空心圓環**：先畫黑實心圓，疊加外框強調色（`#59B3FF`、`2.5pt`）與柔和光暈 `.shadow(color: accent.opacity(0.55), radius: 4)`。
3. **極簡座標軸與網格**：
   - Y 軸標籤固定於 **`.trailing`（右側）**，字級 `11pt` `#8E8E93`，隱藏軸線（`AxisTick` 僅留文字）。
   - X 軸網格線使用極淡垂直虛線（`.white.opacity(0.08)`，`dash: [2, 3]`）；底部時間標籤僅顯示關鍵整點，不擁擠。
4. **活動過濾偽影標記**：
   - 繪於圖表最底緣（`y = 0.05`）的灰色小點（`#8E8E93` @ `0.65`，`symbolSize: 18`），視覺上退居背景而不干擾主壓力曲線。

---

## 5. watchOS 專屬視覺

1. **滿版微光漸層（`.containerBackground`）**：
   - 嚴禁使用純色塊當背景；使用頂部狀態深色向下過渡至純黑的垂直漸層，透過 `.containerBackground(LinearGradient(...), for: .tabView)` 滿版延伸至錶框邊緣：
     - 平穩：`#143B64` → `#071524` → `#000000`
     - 偏高：`#523007` → `#1E1103` → `#000000`
     - 緊繃：`#591222` → `#21060C` → `#000000`
     - 正念：`#062E29` → `#021210` → `#000000`
2. **螢幕邊緣安全留白**：
   - 內容區左右保留 `leading: 6pt`、`trailing: 12pt`（刻意為右側 `.verticalPage` 分頁圓點預留呼吸空間，避免圖表與文字被圓點遮擋）。
3. **底部半透明摘要卡**：
   - 使用 `RoundedRectangle(cornerRadius: 18, style: .continuous)` 填入 `.white.opacity(0.08)` 並帶 `0.5pt` `.white.opacity(0.12)` 內描邊，呈現原生生命徵象玻璃層次。
