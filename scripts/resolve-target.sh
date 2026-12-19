#!/usr/bin/env bash
# resolve-target.sh — выбор и техническая проверка целевого репозитория.
#
# Проверки выполняются через GitHub API (а не инструкциями модели):
#   1) владелец входит в allowedOwners (.github/ai-developer.config.json;
#      пустой список = владелец центрального репозитория);
#   2) целевой репозиторий не является центральным репозиторием;
#   3) репозиторий доступен токену и есть права на запись (permissions.push);
#   4) сторонние репозитории (чужие владельцы) запрещены.
#
# Режимы target:
#   "owner/repo" — явный выбор (с обязательной проверкой);
#   "auto" или пусто — автовыбор из разрешённых по тексту задачи.
#
# Использование:
#   resolve-target.sh --task "текст" --target "owner/repo|auto" \
#     --central "owner/central-repo" --config FILE --repos-out FILE --out GITHUB_OUTPUT
# Переменные: GH_TOKEN (обязателен), GITHUB_API_URL (переопределяется в тестах),
# REPOS_JSON (путь к готовому ответу API /user/repos — тестовый режим без сети).
set -euo pipefail

usage() {
  echo "Использование: $0 --task TEXT --target TARGET --central OWNER/REPO --config FILE --repos-out FILE --out FILE" >&2
  exit 2
}

TASK="" TARGET="" CENTRAL="" CONFIG="" REPOS_OUT="" OUT_FILE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --task) TASK="$2"; shift 2 ;;
    --target) TARGET="$2"; shift 2 ;;
    --central) CENTRAL="$2"; shift 2 ;;
    --config) CONFIG="$2"; shift 2 ;;
    --repos-out) REPOS_OUT="$2"; shift 2 ;;
    --out) OUT_FILE="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$CENTRAL" && -n "$CONFIG" && -n "$REPOS_OUT" && -n "$OUT_FILE" ]] || usage
[[ -f "$CONFIG" ]] || { echo "Конфигурация не найдена: $CONFIG" >&2; exit 1; }
command -v jq >/dev/null || { echo "Требуется jq" >&2; exit 1; }

API="${GITHUB_API_URL:-https://api.github.com}"
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

if [[ -z "${REPOS_JSON:-}" ]]; then
  : "${GH_TOKEN:?Требуется GH_TOKEN (PAT) для обращения к GitHub API}"
  auth=(-H "Authorization: Bearer ${GH_TOKEN}" -H "Accept: application/vnd.github+json")
  : > "$TMP_DIR/pages.jsonl"
  for page in 1 2 3; do
    body=$(curl -fsSL "${auth[@]}" "$API/user/repos?per_page=100&page=$page&sort=updated&affiliation=owner,collaborator&visibility=all") || {
      echo "Ошибка GitHub API при получении списка репозиториев (страница $page)." >&2; exit 1; }
    echo "$body" >> "$TMP_DIR/pages.jsonl"
    count=$(printf '%s' "$body" | jq 'length')
    [[ "$count" -lt 100 ]] && break
  done
  jq -s 'add' "$TMP_DIR/pages.jsonl" > "$TMP_DIR/repos.json"
else
  GH_TOKEN="${GH_TOKEN:-test-mode}"
  cp "$REPOS_JSON" "$TMP_DIR/repos.json"
fi

# --- Разрешённые владельцы ---
central_lc=$(printf '%s' "$CENTRAL" | tr '[:upper:]' '[:lower:]')
central_owner_lc="${central_lc%%/*}"
owners_json=$(jq -c '[.allowedOwners[]? | ascii_downcase] | if length == 0 then ["'"$central_owner_lc"'"] else . end' "$CONFIG")

# --- Фильтр: владелец разрешён + не центральный репозиторий ---
jq --argjson owners "$owners_json" --arg central "$central_lc" '
  [.[] | select(
    ((.owner.login | ascii_downcase) as $o | ($owners | index($o)) != null) and
    ((.full_name | ascii_downcase) != $central)
  )] | sort_by(.updated_at // "") | reverse
' "$TMP_DIR/repos.json" > "$TMP_DIR/allowed.json"

# --- Список доступных (для пользователя и для сообщений об ошибках) ---
{
  echo "# Доступные репозитории для AI Developer"
  echo ""
  jq -r '.[] | "- `\(.full_name)`\(if .description and .description != "" then " — \(.description)" else "" end)"' "$TMP_DIR/allowed.json"
} > "$REPOS_OUT"

fail_with_list() {
  echo "$1" >&2
  echo "" >&2
  echo "Доступные репозитории:" >&2
  jq -r '.[] | "  - \(.full_name)"' "$TMP_DIR/allowed.json" >&2
  exit 1
}

# --- Режим и разрешение цели ---
mode="auto"
target="${TARGET:-auto}"
target_lc=$(printf '%s' "$target" | tr '[:upper:]' '[:lower:]')
if [[ -n "${TARGET:-}" && "$target_lc" != "auto" ]]; then
  mode="explicit"
  if [[ "$target" == *.git ]]; then
    echo "Имя репозитория не должно заканчиваться на .git." >&2; exit 1
  fi
  if [[ ! "$target" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    echo "Некорректное имя репозитория: '$target'. Используйте формат owner/repo." >&2; exit 1
  fi
  if [[ "$target_lc" == "$central_lc" ]]; then
    echo "Центральный репозиторий запрещено использовать как целевой." >&2; exit 1
  fi
  row=$(jq -c --arg t "$target_lc" '[.[] | select((.full_name | ascii_downcase) == $t)] | first' "$TMP_DIR/allowed.json")
  if [[ "$row" == "null" || -z "$row" ]]; then
    # Уточняем причину отказа по полному списку.
    any=$(jq -c --arg t "$target_lc" '[.[] | select((.full_name | ascii_downcase) == $t)] | first' "$TMP_DIR/repos.json")
    if [[ "$any" != "null" && -n "$any" ]]; then
      owner_lc=$(printf '%s' "$any" | jq -r '.owner.login | ascii_downcase')
      if [[ "$owner_lc" != "$central_owner_lc" ]] && [[ "$(jq -r --arg o "$owner_lc" 'index($o) != null' <<<"$owners_json")" != "true" ]]; then
        fail_with_list "Репозиторий '$target' принадлежит владельцу '$owner_lc', который не входит в список разрешённых. Сторонние репозитории запрещены."
      fi
    fi
    fail_with_list "Репозиторий '$target' недоступен для токена или не существует."
  fi
  if [[ "$(printf '%s' "$row" | jq -r '.permissions.push // false')" != "true" ]]; then
    fail_with_list "У токена нет прав на запись в '$target' (permissions.push != true)."
  fi
  resolved=$(printf '%s' "$row" | jq -r '.full_name')
else
  # Автовыбор: пересечение слов задачи с именем/описанием/темами репозитория.
  task_lc=$(printf '%s' "$TASK" | tr '[:upper:]' '[:lower:]')
  words=$(printf '%s' "$task_lc" | tr -c '[:alnum:]а-яё' '\n' | awk 'length($0) >= 4' | sort -u)
  best_score=0
  resolved=""
  while IFS=$'\t' read -r full desc topics; do
    text_lc=$(printf '%s %s %s' "$full" "$desc" "$topics" | tr '[:upper:]' '[:lower:]')
    score=0
    for w in $words; do
      [[ "$text_lc" == *"$w"* ]] && score=$((score + 1))
    done
    if [[ "$score" -gt "$best_score" ]]; then
      best_score=$score
      resolved="$full"
    fi
  done < <(jq -r '.[] | select((.permissions.push // false) == true) | [.full_name, (.description // ""), ((.topics // []) | join(" "))] | @tsv' "$TMP_DIR/allowed.json")
  if [[ -z "$resolved" ]]; then
    fail_with_list "Автовыбор не нашёл подходящего репозитория (или нет прав на запись). Укажите target_repository вручную."
  fi
  echo "Автовыбор: $resolved (совпадений по задаче: $best_score)"
fi

echo "target=$resolved" >> "$OUT_FILE"
echo "mode=$mode" >> "$OUT_FILE"
echo "Целевой репозиторий: $resolved (режим: $mode)"