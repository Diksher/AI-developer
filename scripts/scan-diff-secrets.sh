#!/usr/bin/env bash
# scan-diff-secrets.sh — проверяет git-патч на вероятные секреты перед созданием PR.
# Значения совпадений НЕ выводятся (только паттерн и количество), чтобы не
# утечь секрет в логи GitHub Actions.
#
# Использование: scan-diff-secrets.sh PATCH_FILE
# Коды выхода: 0 — чисто; 1 — найдены подозрительные совпадения; 2 — ошибка запуска.
set -euo pipefail

PATCH="${1:-}"
if [[ -z "$PATCH" ]]; then
  echo "Использование: scan-diff-secrets.sh PATCH_FILE" >&2
  exit 2
fi
if [[ ! -f "$PATCH" ]]; then
  echo "Патч не найден: $PATCH" >&2
  exit 2
fi

patterns=(
  'ghp_[A-Za-z0-9]{20,}'
  'gho_[A-Za-z0-9]{20,}'
  'ghu_[A-Za-z0-9]{20,}'
  'ghs_[A-Za-z0-9]{20,}'
  'github_pat_[A-Za-z0-9_]{20,}'
  'AIza[A-Za-z0-9_-]{30,}'
  'sk-[A-Za-z0-9]{20,}'
  'xox[baprs]-[A-Za-z0-9-]{10,}'
  'AKIA[0-9A-Z]{16}'
  'glpat-[A-Za-z0-9_-]{15,}'
  '-----BEGIN [A-Z ]*PRIVATE KEY-----'
)

found=0
for pat in "${patterns[@]}"; do
  count=$(grep -cE "$pat" "$PATCH" 2>/dev/null || true)
  if [[ "${count:-0}" -gt 0 ]]; then
    echo "Подозрительный секрет: паттерн [$pat], совпадений: $count"
    found=1
  fi
done

if [[ "$found" == 1 ]]; then
  echo "Секреты в diff запрещены. Pull Request не будет создан; патч сохранён в artifact для ручного разбора."
  exit 1
fi
echo "Секреты в diff не обнаружены."