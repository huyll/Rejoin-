#!/data/data/com.termux/files/usr/bin/bash
# Cài tự động máy mới: bash -c "$(curl -fsSL <link>/starthop.sh)" _ RJH-mã
CODE="${1:-}"
BASE="${REJOIN_BASE:-https://raw.githubusercontent.com/huyll/Rejoin-/main}"
APK_URL="${APK_URL:-https://github.com/huyll/Rejoin-/releases/download/apk/roblox1.apk}"
AUTODIR="${AUTODIR:-/storage/emulated/0/Delta/Autoexecute}"
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"

die() { echo "❌ $*"; exit 1; }
step() { echo; echo "== $* =="; }
get() { curl -fL --retry 5 --retry-delay 3 -o "$2.tmp" "$1" && [ -s "$2.tmp" ] && mv -f "$2.tmp" "$2"; }

[[ "$CODE" == RJH-* ]] || die "Thiếu mã. Gắn mã RJH-... vào cuối lệnh."
cd "$HOME" || die "Không vào được thư mục home"

step "1/7 Cập nhật Termux"
export DEBIAN_FRONTEND=noninteractive
APT=(apt-get -y -o Dpkg::Options::=--force-confnew)
"${APT[@]}" update </dev/null || die "Không cập nhật được (kiểm tra mạng, hoặc chạy termux-change-repo)"
"${APT[@]}" upgrade </dev/null || die "Nâng cấp gói lỗi"
"${APT[@]}" install python curl termux-api </dev/null || die "Cài gói lỗi"

step "2/7 Kiểm tra root"
su -c id </dev/null 2>/dev/null | grep -q "uid=0" || die "Chưa có root. Cấp quyền root cho Termux rồi chạy lại lệnh."

step "3/7 Tải và cài Roblox"
get "$APK_URL" "$HOME/roblox.apk" || die "Tải APK lỗi"
out=$(su -c "cp '$HOME/roblox.apk' /data/local/tmp/roblox.apk && chmod 644 /data/local/tmp/roblox.apk && pm install -r -g /data/local/tmp/roblox.apk; rm -f /data/local/tmp/roblox.apk" </dev/null 2>&1)
echo "$out"
echo "$out" | grep -q "Success" || die "Cài APK lỗi. Nếu báo INSTALL_FAILED_UPDATE_INCOMPATIBLE: gỡ Roblox cũ rồi chạy lại."
rm -f "$HOME/roblox.apk"

step "4/7 Mở Roblox lần đầu rồi đóng"
for p in com.roblox.client.vnggames com.roblox.client; do
  if su -c "pm path $p" </dev/null >/dev/null 2>&1; then
    su -c "appops set --uid $p MANAGE_EXTERNAL_STORAGE allow; appops set $p MANAGE_EXTERNAL_STORAGE allow" </dev/null >/dev/null 2>&1
    su -c "monkey -p $p -c android.intent.category.LAUNCHER 1" </dev/null >/dev/null 2>&1
    sleep 20
    su -c "am force-stop $p" </dev/null >/dev/null 2>&1
  fi
done

step "5/7 Cài script vào Autoexec"
cat > "$HOME/autoexec.txt" <<'LUA'
if not game:IsLoaded() then game.Loaded:Wait() end
local env = getgenv()
if env.DaChay then return end
env.DaChay = true
task.wait(15)
loadstring(game:HttpGet("https://boss-tracker-vu8h.onrender.com/loader.lua"))()
LUA
su -c "mkdir -p '$AUTODIR' && cp '$HOME/autoexec.txt' '$AUTODIR/autoexec.txt'" </dev/null || die "Chép script lỗi"

step "6/7 Tải tool và nạp mã"
get "$BASE/rejoinhopdocquyen.py" "$HOME/rejoinhopdocquyen.py" || die "Tải rejoinhopdocquyen.py lỗi"
python rejoinhopdocquyen.py --stop </dev/null >/dev/null 2>&1
su -c "pkill -f '^[^ ]*python[^ ]* rejoinhopdocquyen[.]py --auto'" </dev/null >/dev/null 2>&1
sleep 2
python rejoinhopdocquyen.py --setup "$CODE" </dev/null || die "Nạp mã hoặc đăng nhập cookie lỗi"
for p in com.roblox.client.vnggames com.roblox.client; do
  su -c "pm path $p >/dev/null 2>&1 && appops set $p MANAGE_EXTERNAL_STORAGE allow" </dev/null >/dev/null 2>&1
done

step "7/7 Chạy tool ở nền"
su -c "dumpsys deviceidle whitelist +com.termux" </dev/null >/dev/null 2>&1
termux-wake-lock </dev/null >/dev/null 2>&1 &
su -c "cd '$HOME' && nohup '$PREFIX/bin/python' rejoinhopdocquyen.py --auto > rejoinhopdocquyen.out 2>&1 < /dev/null &" </dev/null
sleep 15
if su -c "pgrep -f '^[^ ]*python[^ ]* rejoinhopdocquyen[.]py --auto'" </dev/null >/dev/null 2>&1; then
  echo "✅ Xong. Tool đang chạy. Xem log: tail -f ~/rejoinhopdocquyen.out"
else
  tail -n 20 "$HOME/rejoinhopdocquyen.out" 2>/dev/null
  die "Tool không chạy, xem lỗi ở trên."
fi
