"""Собирает файлы приложения из heredoc-блоков установщиков (они и есть исходник, см. CLAUDE.md)."""
import os, re, sys
src, out = sys.argv[1], sys.argv[2]
BASE = "/opt/trassir-monitor"
JOBS = [
    ("install-trassir-monitor.sh", r"cat > \$INSTALL_DIR/app/app.py << 'APPEOF'\n", "APPEOF", "app/app.py"),
    ("install-trassir-monitor.sh", r"cat > \$INSTALL_DIR/templates/base.html << 'BASEEOF'\n", "BASEEOF", "templates/base.html"),
    ("install-trassir-monitor.sh", r"cat > \$INSTALL_DIR/templates/dashboard.html << 'DASHEOF'\n", "DASHEOF", "templates/dashboard.html"),
    ("install-trassir-monitor.sh", r"cat > \$INSTALL_DIR/templates/server.html << 'SERVEREOF'\n", "SERVEREOF", "templates/server.html"),
    ("install-trassir-monitor.sh", r"cat > \$INSTALL_DIR/templates/settings.html << 'SETTINGSEOF'\n", "SETTINGSEOF", "templates/settings.html"),
    ("install-trassir-monitor.sh", r"cat > \$INSTALL_DIR/templates/login.html << 'LOGINEOF'\n", "LOGINEOF", "templates/login.html"),
    ("install-telegram-notifier.sh", r"cat > \"\$TGBOT_PY\" << 'TGBOTEOF'\n", "TGBOTEOF", "app/tg_bot.py"),
    ("install-mail-notifier.sh", r"cat > \"?\$MAILBOT_PY\"? << 'MAILBOTEOF'\n", "MAILBOTEOF", "app/mail_bot.py"),
]
for script, start, end, dest in JOBS:
    text = open(os.path.join(src, script), encoding="utf-8").read()
    m = re.search(start + r"(.*?)\n" + end + r"\n", text, re.S)
    if not m:
        sys.exit(f"не найден блок {end} в {script}")
    path = os.path.join(out + BASE, dest)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w", encoding="utf-8").write(m.group(1) + "\n")
    print(f"{dest}: {m.group(1).count(chr(10)) + 1} строк")
