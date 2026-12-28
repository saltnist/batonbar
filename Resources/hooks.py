"""Thêm/gỡ hook BatonBar trong cấu hình của Claude Code, Antigravity hoặc Codex, giữ nguyên mọi mục khác.
Dùng: hooks.py install|uninstall claude|antigravity|codex <đường dẫn batonbar-hook> <file cấu hình>"""
import json, os, shlex, shutil, sys, tempfile

CLAUDE_EVENTS = ["UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest",
                 "Notification", "Stop", "StopFailure", "Interrupt", "SessionEnd"]


# Codex chỉ cho SessionEnd và Interrupt tối đa 3 giây.
CODEX_EVENTS = ["UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop", "Interrupt", "SessionEnd"]


def edit_claude(settings, action, hook, events=CLAUDE_EVENTS, extra={"args": []}, quick=5):
    hooks = settings.get("hooks") or {}
    if not isinstance(hooks, dict):
        sys.exit("Mục hooks có dạng lạ, chưa sửa gì")
    for event in list(hooks):
        groups = []
        if not isinstance(hooks[event], list):
            continue
        for group in hooks[event]:
            if not isinstance(group, dict) or not isinstance(group.get("hooks"), list):
                groups.append(group)  # dạng lạ thì để nguyên
                continue
            kept = [h for h in group["hooks"] if not isinstance(h, dict) or h.get("command") != hook]
            if kept or not group.get("hooks"):
                groups.append({**group, "hooks": kept} if "hooks" in group else group)
        if groups:
            hooks[event] = groups
        else:
            del hooks[event]
    if action == "install":
        for event in events:
            # Duyệt quyền được chờ 10 phút; sự kiện khác chỉ gửi đi rồi thoát.
            entry = {"type": "command", "command": hook, **extra, "timeout": 600 if event == "PermissionRequest" else quick if event in ("Interrupt", "SessionEnd") else 5}
            if hooks.get(event) is None:
                hooks[event] = []
            if not isinstance(hooks[event], list):
                sys.exit("Mục hooks có dạng lạ, chưa sửa gì")
            hooks[event].append({"hooks": [entry]})
        if events is CLAUDE_EVENTS:
            # Bản chờ nhận phiếu: chạy nền tới lượt sau, thoát mã 2 thì Claude thức dậy đọc phiếu. Hết 7 ngày thì tự thôi.
            hooks["Stop"].append({"hooks": [{"type": "command", "command": hook, "args": ["cho"], "asyncRewake": True, "timeout": 604800}]})
    if hooks:
        settings["hooks"] = hooks
    else:
        settings.pop("hooks", None)


def edit_codex(config, action, hook):
    # Codex chạy lệnh qua shell nên phải bọc đường dẫn có dấu cách.
    edit_claude(config, action, shlex.quote(hook) + " codex", CODEX_EVENTS, {}, 3)


def edit_antigravity(config, action, hook):
    config.pop("batonbar", None)
    if action == "install":
        # Antigravity chạy lệnh qua sh nên phải bọc đường dẫn có dấu cách.
        run = {"type": "command", "command": shlex.quote(hook) + " antigravity", "timeout": 5}
        config["batonbar"] = {
            "PreInvocation": [run],
            "PreToolUse": [{"matcher": "*", "hooks": [run]}],
            "PostToolUse": [{"matcher": "*", "hooks": [run]}],
            "Stop": [run],
        }


action, target, hook = sys.argv[1:4]
path = os.path.realpath(sys.argv[4])
settings, original = {}, None
if os.path.exists(path):
    with open(path, encoding="utf-8") as f:
        original = f.read()
    try:
        settings = json.loads(original)
    except ValueError:
        sys.exit("File cấu hình không phải JSON hợp lệ, chưa sửa gì")
    if not isinstance(settings, dict):
        sys.exit("File cấu hình có dạng lạ, chưa sửa gì")
{"claude": edit_claude, "antigravity": edit_antigravity, "codex": edit_codex}[target](settings, action, hook)

os.makedirs(os.path.dirname(path), exist_ok=True)
mode = 0o600
if os.path.exists(path):
    mode = os.stat(path).st_mode & 0o777
    # Chỉ sao lưu bản chưa có hook của app, để bấm Nối/Ngắt nhiều lần không làm mất bản sạch.
    if hook not in json.dumps(json.loads(original), ensure_ascii=False):
        shutil.copy2(path, path + ".batonbar-backup")
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(settings, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.chmod(tmp, mode)
    now = open(path, encoding="utf-8").read() if os.path.exists(path) else None
    if now != original:
        sys.exit("File cấu hình vừa bị sửa ở nơi khác, hãy bấm lại")
    os.replace(tmp, path)
finally:
    if os.path.exists(tmp):
        os.unlink(tmp)
