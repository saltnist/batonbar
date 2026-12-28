#!/bin/bash
# Nằm chờ ở một ống (FIFO) nên không tốn CPU. Mỗi dòng nhận được là "<mã phiên> <tên file phiếu>".
# Chỉ gửi câu nhờ đọc một phiếu có thật, ghi gửi cho Antigravity. Mỗi phiếu chỉ gửi một lần.
umask 077
D="$ANTIGRAVITY_EXECUTABLE_DATA_DIR"; [ -d "$D" ] || { echo "thiếu thư mục dữ liệu"; exit 1; }
T="$HOME/Claude/trao-doi"; IN="$D/hop-thu"; OUT="$D/ket-qua.txt"; SENT="$D/da-gui.txt"
# Luôn tạo ống mới: sidecar cũ còn sót (Antigravity bị sập) sẽ giữ ống cũ và không giành được phiếu.
rm -f "$IN"; mkfifo "$IN" || exit 1
touch "$OUT" "$SENT"
exec 3<>"$IN"
echo "sẵn sàng"
say() {
  local k="${1//$'\t'/ }"
  k="${k//$'\r'/ }"; k="${k//$'\n'/ }"
  printf '%s\t%s\t%s\n' "$k" "$(date +%s)" "$2" >> "$OUT"
}
# Quy tắc tên file phiếu đồng nhất với Ticket.validFileName trong Tickets.swift.
valid_name() {
  /usr/bin/perl -e 'use Encode; my $raw = $ARGV[0]; exit(1) if length($raw) > 200; my $s = eval { decode("UTF-8", $raw, Encode::FB_CROAK) }; exit(1) if $@; exit($s =~ /\A(?![. \p{Mn}])[\p{L}\p{Mn}\p{Nd}._ -]+\.md\z/ ? 0 : 1)' -- "$1"
}
# In "<người gửi> <người nhận>". Phải đọc giống Ticket.parse trong Tickets.swift của BatonBar.
head_of() {
  LC_ALL=C awk '
    function trim(s) { gsub(/^[ \t"\047]+|[ \t"\047]+$/, "", s); return s }
    function who(s) { s = tolower(s); return s == "chatgpt" || s == "codex" ? "Codex" : s == "claude" ? "Claude" : s == "antigravity" ? "Antigravity" : "-" }
    { sub(/\r$/, ""); line = $0; gsub(/^[ \t]+|[ \t]+$/, "", line) }
    NR == 1 { if (line != "---") exit; next }
    NR > 21 { exit }
    line == "---" { print who(v["tu"]), who(v["gui"]); exit }
    { i = index($0, ":"); if (i > 1 && i < length($0)) v[tolower(trim(substr($0, 1, i - 1)))] = trim(substr($0, i + 1)) }
  ' "$1"
}
# Phiên đang bận thì tin sẽ chen ngang, nên xem lại lần cuối ngay trước khi gửi. Không có file -wal thì phải mở kiểu immutable.
state_of() {
  local db="$HOME/.gemini/antigravity/conversation_summaries.db" q="select case when not_fully_idle then 'busy' else status end from conversation_summaries where conversation_id='$1' and killed=0 and not exists (select 1 from conversations_fts where conversation_id='$1' and archived!=0)"
  /usr/bin/sqlite3 -cmd '.timeout 300' "file:$db?mode=ro" "$q" 2>/dev/null 3<&- || { [ -e "$db-wal" ] || /usr/bin/sqlite3 "file:$db?immutable=1" "$q" 2>/dev/null 3<&-; }
}
uuid='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
while :; do
  # Mỗi phút dậy một lần; Antigravity không còn thì tự thoát.
  IFS=' ' read -r -t 60 -u 3 id name || { kill -0 "$PPID" 2>/dev/null || exit 0; continue; }
  f="$T/$name"
  if ! [[ "$id" =~ $uuid ]] || ! valid_name "$name" || [ -L "$f" ] || [ ! -f "$f" ]; then say "$name" "từ chối: phiên hoặc phiếu không hợp lệ"; continue; fi
  read -r from to <<< "$(head_of "$f")"
  if [ "$to" != Antigravity ] || [[ "$from" != Claude && "$from" != Codex ]]; then say "$name" "từ chối: không phải phiếu gửi Antigravity"; continue; fi
  if grep -qxF -- "$name" "$SENT"; then say "$name" "đã gửi từ trước"; continue; fi
  case "$(state_of "$id")" in
    CASCADE_RUN_STATUS_IDLE) ;;
    "") say "$name" "từ chối: không đọc được trạng thái phiên"; continue;;
    *) say "$name" "từ chối: Antigravity vừa bận lại, bấm gửi lại khi xong"; continue;;
  esac
  printf '%s\n' "$name" >> "$SENT"   # ghi sổ trước khi gửi: lệnh báo lỗi chưa chắc là tin chưa tới, nên không gửi lại
  if r=$(agentapi send-message --as-user "$id" "Xem phiếu này của $from: \"$f\"" 2>&1 3<&-); then say "$name" "đã gửi"; else say "$name" "lỗi"; fi
  printf '%s\n' "$r" | head -c 2000 > "$D/tra-loi-cuoi.txt"
done
