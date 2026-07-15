#!/usr/bin/env bash
# Xóa dữ liệu TDLib và index local (dùng khi đổi encryption key, đổi tài khoản hoặc auth bị kẹt).
set -euo pipefail

DIRS=(
  "$HOME/Library/Containers/com.televault.televault/Data/Library/Application Support/com.televault.televault"
  "$HOME/Library/Application Support/com.televault.televault"
)

FOUND=0
for DIR in "${DIRS[@]}"; do
  if [[ -d "$DIR" ]]; then
    echo "--- Dọn dẹp: $DIR ---"
    for TARGET in "td" "accounts" "index.db" "index.db-shm" "index.db-wal" "accounts.json"; do
      if [[ -e "$DIR/$TARGET" ]]; then
        rm -rf "$DIR/$TARGET"
        echo "  Đã xóa: $DIR/$TARGET"
        FOUND=1
      fi
    done
  fi
done

# Dọn dẹp trên Android emulator / device nếu adb đang kết nối
if command -v adb &>/dev/null; then
  DEVICE=$(adb devices | awk 'NR>1 && $2=="device" {print $1; exit}')
  if [[ -n "${DEVICE:-}" ]]; then
    echo "--- Dọn dẹp trên Android device ($DEVICE) ---"
    adb shell pm clear com.televault.televault 2>/dev/null && echo "  Đã clear data com.televault.televault trên Android" || true
    FOUND=1
  fi
fi

if [[ "$FOUND" -eq 1 ]]; then
  echo "=> Hoàn tất dọn dẹp dữ liệu TDLib & database cũ."
else
  echo "=> Không có dữ liệu TDLib cũ nào cần xóa."
fi
