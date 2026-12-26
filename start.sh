#!/data/data/com.termux/files/usr/bin/bash
# Tool Rejoin - chọn bản rồi tải và chạy. Dùng:
#   curl -fsSL https://raw.githubusercontent.com/huyll/Rejoin-/main/start.sh | bash
BASE="${REJOIN_BASE:-https://raw.githubusercontent.com/huyll/Rejoin-/main}"

echo
echo "★ TOOL REJOIN ★"
echo
echo "  3) Hop - mở luôn khi bấm Enter"
echo "  1) Full - đủ tính năng"
echo "  2) Lite - chỉ tính năng cốt lõi (mục 1-5)"
echo
while true; do
  read -r -p "Chọn bản [1/2/3] (Enter = Hop): " c </dev/tty || exit 1
  case "$c" in
    3|"") f=rejoinhop.py; break ;;
    1) f=rejoin.py; break ;;
    2) f=rejoin_lite.py; break ;;
  esac
done

dest="$HOME/$f"
echo "Đang tải $f ..."
if command -v curl >/dev/null 2>&1; then
  curl -fsSL "$BASE/$f" -o "$dest.tmp"
else
  python -c "import sys,urllib.request as u; u.urlretrieve(sys.argv[1], sys.argv[2])" "$BASE/$f" "$dest.tmp"
fi
if [ $? -eq 0 ] && [ -s "$dest.tmp" ]; then
  mv -f "$dest.tmp" "$dest"
else
  rm -f "$dest.tmp"
  if [ -f "$dest" ]; then
    echo "Không tải được (mất mạng?). Chạy bản đã có sẵn trên máy."
  else
    echo "Không tải được $f. Kiểm tra mạng rồi thử lại."
    exit 1
  fi
fi
exec python "$dest" </dev/tty
