#!/usr/bin/env zsh
set -euo pipefail

# ==============================================================================
# 一鍵安裝 macOS launchd 自動重簽排程
# 自動將 plist 範本內的 __REPO_ROOT__ 替換為當前專案路徑並載入 LaunchAgents
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TEMPLATE_PLIST="$SCRIPT_DIR/com.yourname.passivestress.resign.plist.example"
ENV_FILE="$SCRIPT_DIR/resign.env"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "尚未建立 scripts/resign.env！"
  echo "請先執行：cp \"$SCRIPT_DIR/resign.env.example\" \"$ENV_FILE\" 並填入 BUNDLE_ID 與裝置 UUID。"
  exit 1
fi

# shellcheck source=/dev/null
source "$ENV_FILE"

BUNDLE_ID="${BUNDLE_ID:-com.yourname.passivestress}"
LABEL="${BUNDLE_ID}.resign"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
TARGET_PLIST="$LAUNCH_AGENTS_DIR/${LABEL}.plist"
USER_UID="$(id -u)"

mkdir -p "$LAUNCH_AGENTS_DIR"
chmod +x "$SCRIPT_DIR/smart_resign.sh"

# 替換路徑與 Label
sed -e "s|__REPO_ROOT__|${REPO_ROOT}|g" \
    -e "s|com.yourname.passivestress.resign|${LABEL}|g" \
    "$TEMPLATE_PLIST" > "$TARGET_PLIST"

# 先嘗試卸載舊排程（若不存在則忽略）
launchctl bootout "gui/${USER_UID}/${LABEL}" 2>/dev/null || true
launchctl bootstrap "gui/${USER_UID}" "$TARGET_PLIST"

echo "已安裝並啟動 launchd 排程：$LABEL"
echo "Plist 位置：$TARGET_PLIST"
echo "檢查狀態：launchctl print gui/${USER_UID}/${LABEL}"
