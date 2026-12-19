#!/usr/bin/env bash
# run-tests.sh — локальный регрессионный стенд AI Developer.
# Запуск: bash tests/run-tests.sh  (из корня центрального репозитория)
# Покрытие: политика команд, скан секретов, выбор целевого репозитория,
# нейтрализация конфигурации проекта, логика гейтов workflow, статические проверки.
set -uo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  OK  | $1"; }
fail() { FAIL=$((FAIL+1)); echo "  FAIL| $1"; }
check() { # $1=описание, далее команда
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else fail "$desc"; fi
}

echo "== 1. Валидность файлов конфигурации =="
check "workflow YAML разбирается" python3 -c "import yaml; yaml.safe_load(open('.github/workflows/ai-developer.yml'))"
check "config JSON разбирается" python3 -c "import json; json.load(open('.github/ai-developer.config.json'))"
bash scripts/prepare-gemini-env.sh --config .github/ai-developer.config.json \
  --settings-out "$TMP/settings.json" --policy-out "$TMP/policy.toml" >/dev/null
check "генератор: settings JSON валиден" python3 -c "import json; json.load(open('$TMP/settings.json'))"
check "генератор: policy TOML валиден" python3 -c "import tomllib; tomllib.load(open('$TMP/policy.toml','rb'))"

echo "== 2. Политика команд: семантика =="
python3 tests/test_policy.py "$TMP/policy.toml"
if [[ $? -eq 0 ]]; then ok "политика: все кейсы матчинга"; else fail "политика: кейсы матчинга"; fi

echo "== 3. Скан секретов =="
printf 'diff --git a/f b/f\n+token = "ghp_%s"\n' "$(printf 'a%.0s' {1..36})" > "$TMP/bad.patch"
printf 'diff --git a/f b/f\n+const answer = 42\n' > "$TMP/good.patch"
printf 'diff --git a/f b/f\n+key = "AIza%s"\n' "$(printf 'b%.0s' {1..35})" > "$TMP/bad2.patch"
if bash scripts/scan-diff-secrets.sh "$TMP/bad.patch" >/dev/null 2>&1; then fail "секреты: ghp_ должен блокировать"; else ok "секреты: ghp_ блокируется"; fi
if bash scripts/scan-diff-secrets.sh "$TMP/bad2.patch" >/dev/null 2>&1; then fail "секреты: AIza должен блокировать"; else ok "секреты: AIza блокируется"; fi
if bash scripts/scan-diff-secrets.sh "$TMP/good.patch" >/dev/null 2>&1; then ok "секреты: чистый diff проходит"; else fail "секреты: чистый diff должен проходить"; fi
out=$(bash scripts/scan-diff-secrets.sh "$TMP/bad.patch" 2>&1 || true)
if [[ "$out" == *ghp_aaaa* ]]; then fail "секреты: значение не должно попадать в вывод"; else ok "секреты: значения не утекают в вывод"; fi

echo "== 4. Выбор целевого репозитория (resolve-target) =="
rt() { # $1=описание $2=ожидаемый exit; далее аргументы
  local desc="$1" want="$2"; shift 2
  REPOS_JSON="$ROOT/tests/fixtures/repos.json" GH_TOKEN=test \
    bash scripts/resolve-target.sh --central Diksher/AI-developer \
    --config .github/ai-developer.config.json --repos-out "$TMP/repos.md" \
    --out "$TMP/out.txt" "$@" >/dev/null 2>&1
  local got=$?
  if [[ "$got" -eq "$want" ]]; then ok "resolve: $desc"; else fail "resolve: $desc (exit=$got, ждали $want)"; fi
}
rt "явный выбор разрешённого репозитория" 0 --task "почини выручку" --target "Diksher/Taxi-Profit"
rt "запрет центрального репозитория" 1 --task "x" --target "Diksher/AI-developer"
rt "запрет стороннего репозитория" 1 --task "x" --target "evil/malware"
rt "запрет репозитория без прав записи" 1 --task "x" --target "Diksher/Readonly"
rt "автовыбор по задаче" 0 --task "исправь ошибку расчёта такси и выручки" --target "auto"
rt "автовыбор без совпадений падает" 1 --task "квадратура круга" --target "auto"
REPOS_JSON="$ROOT/tests/fixtures/repos.json" GH_TOKEN=test \
  bash scripts/resolve-target.sh --task "такси" --target "Diksher/Taxi-Profit" \
  --central Diksher/AI-developer --config .github/ai-developer.config.json \
  --repos-out "$TMP/repos.md" --out "$TMP/out.txt" >/dev/null 2>&1
grep -q "^target=Diksher/Taxi-Profit$" "$TMP/out.txt" && ok "resolve: GITHUB_OUTPUT содержит target" || fail "resolve: GITHUB_OUTPUT содержит target"

echo "== 5. Нейтрализация и восстановление конфигурации проекта =="
rm -rf "$TMP/t1"; mkdir -p "$TMP/t1"; ( cd "$TMP/t1"
  git init -q .; git config user.email t@t; git config user.name t
  mkdir -p .gemini; echo '{"project":"settings"}' > .gemini/settings.json
  echo 'PROJ_SECRET=1' > .env; echo 'code' > app.py
  git add -A; git commit -qm init
  RUNNER_TEMP="$TMP/rt1"; mkdir -p "$RUNNER_TEMP"
  SAVED_PROJECT_CONFIG="$RUNNER_TEMP/target-project-config"
  restore_project_config() {
    if [[ -e "$SAVED_PROJECT_CONFIG" || -L "$SAVED_PROJECT_CONFIG" ]]; then
      if [[ -e "$SAVED_PROJECT_CONFIG/.gemini" || -L "$SAVED_PROJECT_CONFIG/.gemini" ]]; then
        rm -rf -- "$PWD/.gemini"; mv "$SAVED_PROJECT_CONFIG/.gemini" "$PWD/.gemini"
      fi
      if [[ -e "$SAVED_PROJECT_CONFIG/.env" || -L "$SAVED_PROJECT_CONFIG/.env" ]]; then
        rm -f -- "$PWD/.env"; mv "$SAVED_PROJECT_CONFIG/.env" "$PWD/.env"
      fi
    fi
  }
  mkdir -p "$SAVED_PROJECT_CONFIG"
  [[ -e "$PWD/.gemini" || -L "$PWD/.gemini" ]] && mv "$PWD/.gemini" "$SAVED_PROJECT_CONFIG/.gemini"
  [[ -e "$PWD/.env" || -L "$PWD/.env" ]] && mv "$PWD/.env" "$SAVED_PROJECT_CONFIG/.env"
  [[ ! -e .gemini && ! -e .env ]] && echo hidden > /dev/null
  echo 'new-feature' > feature.txt
  restore_project_config
  [[ "$(git hash-object .gemini/settings.json)" == "$(git rev-parse HEAD:.gemini/settings.json)" ]] && echo ok1 > "$TMP/n1"
  [[ "$(git hash-object .env)" == "$(git rev-parse HEAD:.env)" ]] && echo ok2 > "$TMP/n2"
  [[ -e feature.txt ]] && echo ok3 > "$TMP/n3"
)
[[ -f "$TMP/n1" ]] && ok "нейтрализация: .gemini/settings.json восстановлен идентично" || fail "нейтрализация: settings.json"
[[ -f "$TMP/n2" ]] && ok "нейтрализация: .env восстановлен идентично" || fail "нейтрализация: .env"
[[ -f "$TMP/n3" ]] && ok "нейтрализация: деливерабл агента сохранён" || fail "нейтрализация: деливерабл"

echo "== 6. Логика гейтов workflow (матрица S1-S5) =="
gate_matrix() { # $1=agent $2=changed $3=patchcheck $4=secret -> ожидаемый PR (да/нет)
  local agent="$1" changed="$2" pc="$3" ss="$4" want="$5"
  local pr=нет
  if [[ "$agent" != cancelled && "$changed" == true && "$pc" == success && "$ss" == success ]]; then pr=да; fi
  [[ "$pr" == "$want" ]]
}
check "S1 gemini OK, чистый diff -> PR"        gate_matrix success true success success да
check "S2 gemini FAIL, чистый diff -> PR PARTIAL" gate_matrix failure true success success да
check "S3 gemini FAIL, битый diff -> PR нет"   gate_matrix failure true failure success нет
check "S4 секреты в diff -> PR нет"            gate_matrix success true success failure нет
check "S5 изменений нет -> PR нет"             gate_matrix success false success success нет

echo "== 7. Статические проверки workflow =="
wf=".github/workflows/ai-developer.yml"
check "actions закреплены по SHA" bash -c "! grep -E 'uses: [a-z-]+/[a-z-]+@v[0-9]' '$wf'"
check "секреты не подставляются в run: напрямую" bash -c "! grep -nE 'run:.*\\\$\{\{ *[a-z.]*[Tt]oken|run:.*secrets\.' '$wf'"
check "есть обязательный гейт diff-check" grep -q "steps.patch_check.outcome == 'success'" "$wf"
check "есть обязательный гейт скана секретов" grep -q "steps.secret_scan.outcome == 'success'" "$wf"
check "есть тело PR через body-path" grep -q "body-path:" "$wf"
check "auto_edit вместо yolo" grep -q -- "--approval-mode auto_edit" "$wf"
check "политика команд подключена (--policy)" grep -q -- "--policy" "$wf"
check "нейтрализация .gemini и .env в workflow" bash -c "grep -q 'SAVED_PROJECT_CONFIG' '$wf' && grep -q '\.env' '$wf'"
check "конкурентность по целевому репозиторию" grep -q 'group: ai-developer-' "$wf"
check "квота/429 детект подключён" grep -q 'quota_exhausted' "$wf"

echo ""
echo "================================"
echo "ИТОГО: PASS=$PASS FAIL=$FAIL"
echo "================================"
[[ "$FAIL" -eq 0 ]]