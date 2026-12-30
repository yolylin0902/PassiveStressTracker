#!/usr/bin/env zsh
set -euo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin:$PATH"

# ==============================================================================
# 智慧握手自動重簽腳本 (免費開發者帳號盯真實 ExpirationDate 自動續簽)
# 支援旗標：--force（強制建置與覆蓋安裝）、--with-watch（同步嘗試安裝 Watch App）
# 使用前請先複製 scripts/resign.env.example 為 scripts/resign.env 並填入裝置資訊
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ENV_FILE="$SCRIPT_DIR/resign.env"
LOG_FILE="$SCRIPT_DIR/resign.log"
BUILD_LOG="$SCRIPT_DIR/last_build.log"
DERIVED_DATA="$REPO_ROOT/.build/DerivedData"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "找不到 $ENV_FILE"
  echo "請先執行：cp \"$SCRIPT_DIR/resign.env.example\" \"$ENV_FILE\""
  echo "並填入你的 BUNDLE_ID、DEVICE_UUID 與 WATCH_UUID 後再執行本腳本。"
  exit 1
fi

# shellcheck source=/dev/null
source "$ENV_FILE"

BUNDLE_ID="${BUNDLE_ID:-}"
DEVICE_UUID="${DEVICE_UUID:-}"
WATCH_UUID="${WATCH_UUID:-}"
RESIGN_TZ="${RESIGN_TZ:-Asia/Taipei}"
SCHEME_NAME="${SCHEME_NAME:-PassiveStressTracker}"
PROJECT_PATH="${PROJECT_PATH:-$REPO_ROOT/PassiveStressTracker.xcodeproj}"
MIN_REMAINING_SECONDS=$((12 * 3600))   # 到期前 12 小時內才觸發自動續簽
MIN_RENEWED_SECONDS=$((72 * 3600))     # 新票至少須有 > 72 小時效期才視為換發成功

if [[ -z "$BUNDLE_ID" || "$BUNDLE_ID" == "com.yourname.passivestress" ]]; then
  echo "請先在 $ENV_FILE 設定你自己的唯一 BUNDLE_ID。"
  exit 1
fi

if [[ -z "$DEVICE_UUID" || "$DEVICE_UUID" == "REPLACE_WITH_IPHONE_UUID" ]]; then
  echo "請先在 $ENV_FILE 設定有效的 iPhone DEVICE_UUID（可透過 xcrun devicectl list devices 查詢）。"
  exit 1
fi

trap 'rm -rf "$DERIVED_DATA"' EXIT

FORCE_MODE=false
WITH_WATCH=false
for arg in "$@"; do
  case "$arg" in
    --force) FORCE_MODE=true ;;
    --with-watch) WITH_WATCH=true ;;
  esac
done

log_msg() {
  local level="$1"
  local msg="$2"
  local ts
  ts="$(date '+%Y-%m-%dT%H:%M:%S%z')"
  echo "[$ts] [$level] $msg" | tee -a "$LOG_FILE"
}

parse_utc_epoch() {
  date -j -u -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null || true
}

format_local_tz() {
  TZ="$RESIGN_TZ" date -r "$1" "+%Y-%m-%d %H:%M:%S" 2>/dev/null || echo "$1"
}

scan_latest_profile_exp() {
  local max_exp=""
  local dir fp app_id exp_raw exp_epoch
  for dir in \
    "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" \
    "$HOME/Library/MobileDevice/Provisioning Profiles"; do
    [[ -d "$dir" ]] || continue
    for fp in "$dir"/*.mobileprovision(N); do
      app_id=$(security cms -D -i "$fp" 2>/dev/null | plutil -extract Entitlements.application-identifier raw - 2>/dev/null || true)
      if [[ "$app_id" == *".${BUNDLE_ID}" ]]; then
        exp_raw=$(security cms -D -i "$fp" 2>/dev/null | plutil -extract ExpirationDate raw - 2>/dev/null || true)
        exp_epoch=$(parse_utc_epoch "$exp_raw")
        if [[ -n "$exp_epoch" ]]; then
          if [[ -z "$max_exp" ]] || (( exp_epoch > max_exp )); then
            max_exp="$exp_epoch"
          fi
        fi
      fi
    done
  done
  echo "$max_exp"
}

clean_cached_profiles() {
  local include_watch="$1"
  local dir fp app_id
  for dir in \
    "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" \
    "$HOME/Library/MobileDevice/Provisioning Profiles"; do
    [[ -d "$dir" ]] || continue
    for fp in "$dir"/*.mobileprovision(N); do
      app_id=$(security cms -D -i "$fp" 2>/dev/null | plutil -extract Entitlements.application-identifier raw - 2>/dev/null || true)
      if [[ "$app_id" == *".${BUNDLE_ID}" ]]; then
        rm -f "$fp"
      elif [[ "$include_watch" == "true" && "$app_id" == *".${BUNDLE_ID}.watchkitapp" ]]; then
        rm -f "$fp"
      fi
    done
  done
}

# 1. 改以真實到期日判斷是否需要續簽（--force 模式可略過）
OLD_EXP_EPOCH=""
if [[ -f "$LOG_FILE" ]]; then
  OLD_EXP_EPOCH=$(grep '\[IOS_EXPIRATION_EPOCH\]' "$LOG_FILE" | tail -n 1 | awk '{print $NF}' || true)
fi
if [[ -z "${OLD_EXP_EPOCH:-}" ]]; then
  OLD_EXP_EPOCH=$(scan_latest_profile_exp)
fi

NOW_EPOCH=$(date +%s)
if [[ "$FORCE_MODE" == "false" && -n "${OLD_EXP_EPOCH:-}" ]]; then
  REMAINING=$((OLD_EXP_EPOCH - NOW_EPOCH))
  if (( REMAINING > MIN_REMAINING_SECONDS )); then
    REMAINING_HOURS=$(( REMAINING / 3600 ))
    EXP_LOCAL=$(format_local_tz "$OLD_EXP_EPOCH")
    echo "目前簽章仍有效（到期日 $EXP_LOCAL $RESIGN_TZ，尚餘約 ${REMAINING_HOURS} 小時），本次略過。"
    exit 0
  fi
fi

# 2. 確認位於 main 分支
CURRENT_BRANCH=$(git -C "$REPO_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
if [[ "$CURRENT_BRANCH" != "main" ]]; then
  log_msg "WARN" "目前分支為 '$CURRENT_BRANCH'（非 main），取消自動重簽以策安全。"
  exit 1
fi

# 3. 檢查 Xcode 專案是否已生成
if [[ ! -d "$PROJECT_PATH" ]]; then
  log_msg "WARN" "找不到 Xcode 專案：$PROJECT_PATH（請先執行 xcodegen generate）。"
  exit 1
fi

# 4. 透過 devicectl 偵測目標 iPhone 是否處於連線或 Wi-Fi 已配對可用狀態
DEVICE_LINE=$(xcrun devicectl list devices 2>/dev/null | grep "$DEVICE_UUID" || true)
if [[ -z "$DEVICE_LINE" || "$DEVICE_LINE" == *"unavailable"* || ( "$DEVICE_LINE" != *"connected"* && "$DEVICE_LINE" != *"available (paired)"* ) ]]; then
  log_msg "INFO" "目標裝置 ($DEVICE_UUID) 目前未就緒（status: ${DEVICE_LINE:-not found}），待下次喚醒再試。"
  exit 0
fi

log_msg "INFO" "偵測到裝置已就緒，清理舊 Provisioning Profile 並開始編譯重簽 ($SCHEME_NAME)..."
clean_cached_profiles "$WITH_WATCH"

if ! xcodebuild \
  -project "$PROJECT_PATH" \
  -scheme "$SCHEME_NAME" \
  -configuration Debug \
  -destination "generic/platform=iOS" \
  -allowProvisioningUpdates \
  -derivedDataPath "$DERIVED_DATA" \
  build > "$BUILD_LOG" 2>&1; then
  log_msg "ERROR" "xcodebuild 編譯或簽章失敗，詳情請見 $BUILD_LOG。"
  exit 1
fi

APP_PATH=$(find "$DERIVED_DATA/Build/Products/Debug-iphoneos" -maxdepth 1 -name "*.app" | head -n 1 || true)
if [[ -z "$APP_PATH" || ! -d "$APP_PATH" ]]; then
  log_msg "ERROR" "找不到編譯產出的 .app 檔案。"
  exit 1
fi

# 4.5 安裝前嚴格驗票
NEW_EXP_RAW=$(security cms -D -i "$APP_PATH/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw - 2>/dev/null || true)
NEW_EXP_EPOCH=$(parse_utc_epoch "$NEW_EXP_RAW")
if [[ -z "${NEW_EXP_EPOCH:-}" ]]; then
  log_msg "ERROR" "無法解析新產出 embedded.mobileprovision 的 ExpirationDate（raw: ${NEW_EXP_RAW:-empty}）。"
  exit 1
fi

NEW_EXP_LOCAL=$(format_local_tz "$NEW_EXP_EPOCH")
NOW_EPOCH=$(date +%s)
if [[ "$FORCE_MODE" == "false" ]]; then
  if { [[ -n "${OLD_EXP_EPOCH:-}" ]] && (( NEW_EXP_EPOCH <= OLD_EXP_EPOCH )); } || (( NEW_EXP_EPOCH <= NOW_EPOCH + MIN_RENEWED_SECONDS )); then
    log_msg "INFO" "Apple 伺服器尚未換發新票（實際到期日仍為 $NEW_EXP_LOCAL $RESIGN_TZ），略過安裝並保留原狀態。"
    exit 0
  fi
else
  if (( NEW_EXP_EPOCH <= NOW_EPOCH )); then
    log_msg "ERROR" "強制重簽所得之 Provisioning Profile 已過期（$NEW_EXP_LOCAL $RESIGN_TZ），停止安裝。"
    exit 1
  fi
  if [[ -n "${OLD_EXP_EPOCH:-}" ]] && (( NEW_EXP_EPOCH <= OLD_EXP_EPOCH )); then
    log_msg "WARN" "強制安裝警告：新票到期日未展延（仍為 $NEW_EXP_LOCAL $RESIGN_TZ）。"
  fi
fi

if ! xcrun devicectl device install app --device "$DEVICE_UUID" "$APP_PATH" >> "$BUILD_LOG" 2>&1; then
  log_msg "ERROR" "devicectl 安裝 App 至 iPhone 失敗，詳情請見 $BUILD_LOG。"
  exit 1
fi

# 5. 僅於顯式傳入 --with-watch 時才嘗試無線安裝 Watch App
if [[ "$WITH_WATCH" == "true" && -n "$WATCH_UUID" && "$WATCH_UUID" != "REPLACE_WITH_WATCH_UUID" ]]; then
  WATCH_APP_PATH=$(find "$DERIVED_DATA/Build/Products/Debug-watchos" -maxdepth 1 -name "*.app" | head -n 1 || true)
  WATCH_LINE=$(xcrun devicectl list devices 2>/dev/null | grep "$WATCH_UUID" || true)
  if [[ -n "$WATCH_APP_PATH" && -d "$WATCH_APP_PATH" && -n "$WATCH_LINE" && "$WATCH_LINE" != *"unavailable"* && ( "$WATCH_LINE" == *"connected"* || "$WATCH_LINE" == *"available (paired)"* ) ]]; then
    if xcrun devicectl device install app --device "$WATCH_UUID" "$WATCH_APP_PATH" >> "$BUILD_LOG" 2>&1; then
      log_msg "INFO" "已同步安裝 Watch App 至實體手錶 ($WATCH_UUID)"
    else
      log_msg "WARN" "Watch App 直接安裝未成功（已內嵌於 iPhone App，不影響續期）。"
    fi
  fi
fi

NOW_EPOCH=$(date +%s)
log_msg "SUCCESS" "已完成自動重簽與無線安裝 ($APP_PATH)"
echo "[SUCCESS_EPOCH] $NOW_EPOCH" >> "$LOG_FILE"
echo "[IOS_EXPIRATION_EPOCH] $NEW_EXP_EPOCH" >> "$LOG_FILE"
