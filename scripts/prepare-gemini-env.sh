#!/usr/bin/env bash
# prepare-gemini-env.sh — генерирует настройки Gemini CLI и политику
# контролируемых команд из .github/ai-developer.config.json.
#
# Файлы действуют только на временной runner и никогда не попадают в целевой
# репозиторий. Настройки — system-override (приоритетнее workspace-настроек
# проекта), политика загружается через --policy (user-tier) и перекрывает
# встроенные правила режимов, включая allow-all режима yolo.
#
# Использование:
#   prepare-gemini-env.sh --config FILE --settings-out FILE --policy-out FILE
set -euo pipefail

usage() {
  echo "Использование: $0 --config FILE --settings-out FILE --policy-out FILE" >&2
  exit 2
}

CONFIG="" SETTINGS_OUT="" POLICY_OUT=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --config) CONFIG="$2"; shift 2 ;;
    --settings-out) SETTINGS_OUT="$2"; shift 2 ;;
    --policy-out) POLICY_OUT="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$CONFIG" && -n "$SETTINGS_OUT" && -n "$POLICY_OUT" ]] || usage
[[ -f "$CONFIG" ]] || { echo "Конфигурация не найдена: $CONFIG" >&2; exit 1; }
command -v jq >/dev/null || { echo "Требуется jq" >&2; exit 1; }
jq -e . "$CONFIG" >/dev/null || { echo "Некорректный JSON: $CONFIG" >&2; exit 1; }

max_turns=$(jq -r '.session.maxSessionTurns // 30' "$CONFIG")
max_attempts=$(jq -r '.session.maxAttempts // 2' "$CONFIG")
retry_fetch=$(jq -r '.session.retryFetchErrors // false' "$CONFIG")
sandbox=$(jq -r '.sandbox.enabled // true' "$CONFIG")

# --- settings.json (system-override) ---
mkdir -p "$(dirname "$SETTINGS_OUT")" "$(dirname "$POLICY_OUT")"
jq -n \
  --argjson maxAttempts "$max_attempts" \
  --argjson retryFetchErrors "$retry_fetch" \
  --argjson maxSessionTurns "$max_turns" \
  --argjson sandbox "$sandbox" \
  '{
    general: {maxAttempts: $maxAttempts, retryFetchErrors: $retryFetchErrors},
    model: {maxSessionTurns: $maxSessionTurns},
    advanced: {ignoreLocalEnv: true},
    mcp: {allowed: ["__ai_developer_no_mcp_servers__"]},
    tools: (
      {core: ["read_file", "read_many_files", "write_file", "replace",
              "glob", "grep_search", "list_directory", "run_shell_command"]}
      + (if $sandbox then {sandbox: "docker"} else {} end)
    )
  }' > "$SETTINGS_OUT"

# --- Политика команд (TOML literal-строки: regex без каскадного экранирования) ---
regex_escape() {
  printf '%s' "$1" | sed -e 's/[][\\.*+?(){}|^$]/\\&/g'
}

build_alt() {
  local alt="" item esc
  while IFS= read -r item; do
    [[ -z "$item" ]] && continue
    esc=$(regex_escape "$item")
    alt="${alt:+$alt|}$esc"
  done
  printf '%s' "$alt"
}

# Имена команд требуют терминатора (пробел/конец); префиксы-пути (оканчиваются
# на /) допускают продолжение — для них отдельное правило без терминатора.
name_alt=$(build_alt < <(jq -r '.commands.allowPrefixes[]? | select(endswith("/") | not)' "$CONFIG"))
open_alt=$(build_alt < <(jq -r '.commands.allowPrefixes[]? | select(endswith("/"))' "$CONFIG"))
git_alt=$(build_alt < <(jq -r '.commands.allowGitSubcommands[]?' "$CONFIG"))
[[ -n "$name_alt" ]] || { echo "commands.allowPrefixes (имена команд) пуст" >&2; exit 1; }
[[ -n "$git_alt" ]] || { echo "commands.allowGitSubcommands пуст" >&2; exit 1; }

policy=$(cat <<'TEMPLATE'
# AI Developer — политика контролируемых команд.
# СГЕНЕРИРОВАНО prepare-gemini-env.sh — не редактируйте вручную,
# изменения вносите в .github/ai-developer.config.json центрального репозитория.
#
# Приоритеты (user-tier): 950 allow, 960 deny (инлайн-интерпретаторы),
# 970 deny (произвольные пакеты), 980 deny (метасимволы шелла),
# 990 deny (web-инструменты), 900 fallback deny.
# User-tier перекрывает встроенные правила любых режимов, включая yolo.

[[rule]]
name = "ai-allow-approved-commands"
toolName = "run_shell_command"
argsPattern = '\x00"command":\s*"(__NAME_ALT__)( |")'
decision = "allow"
priority = 950

[[rule]]
name = "ai-allow-approved-path-prefixes"
toolName = "run_shell_command"
argsPattern = '\x00"command":\s*"(__OPEN_ALT__)'
decision = "allow"
priority = 950

[[rule]]
name = "ai-allow-git-inspection"
toolName = "run_shell_command"
argsPattern = '\x00"command":\s*"git (__GIT_ALT__)( |")'
decision = "allow"
priority = 950

[[rule]]
name = "ai-deny-inline-interpreters"
toolName = "run_shell_command"
argsPattern = '\x00"command":\s*"(python3?|node|ruby|perl)\s+(-c|-e|-p|--eval|--print)(\s|")'
decision = "deny"
priority = 960
denyMessage = "Инлайн-код интерпретаторов запрещён. Используйте файлы проекта и штатные команды."

[[rule]]
name = "ai-deny-arbitrary-exec"
toolName = "run_shell_command"
argsPattern = '\x00"command":\s*"(npx|yarn\s+(dlx|create)|pnpm\s+(dlx|create)|npm\s+(exec|explore|publish))(\s|")'
decision = "deny"
priority = 970
denyMessage = "Запуск произвольных пакетов запрещён. Используйте зависимости, установленные из проекта."

[[rule]]
name = "ai-deny-shell-metacharacters"
toolName = "run_shell_command"
argsPattern = '[;&|><\x60$\n]'
decision = "deny"
priority = 980
denyMessage = "Метасимволы шелла (; | & > < ` $) запрещены в командах."

[[rule]]
name = "ai-deny-web-tools"
toolName = ["web_fetch", "google_web_search"]
decision = "deny"
priority = 990
denyMessage = "Web-инструменты отключены в автономном режиме (безопасность и бюджет 0 USD)."

[[rule]]
name = "ai-deny-shell-fallback"
toolName = "run_shell_command"
decision = "deny"
priority = 900
denyMessage = "Команда не входит в allowlist AI Developer (.github/ai-developer.config.json)."
TEMPLATE
)
policy=${policy//__NAME_ALT__/$name_alt}
if [[ -n "$open_alt" ]]; then
  policy=${policy//__OPEN_ALT__/$open_alt}
else
  # Без открытых префиксов правило-заглушка никогда не сработает.
  policy=${policy//__OPEN_ALT__/__no_open_prefixes_configured__}
fi
policy=${policy//__GIT_ALT__/$git_alt}
printf '%s\n' "$policy" > "$POLICY_OUT"

echo "Настройки Gemini CLI: $SETTINGS_OUT"
echo "Политика команд:      $POLICY_OUT"
