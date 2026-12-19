#!/usr/bin/env python3
"""Семантические тесты политики команд AI Developer.

Запуск: python3 tests/test_policy.py <policy.toml>
Моделирует разрешение вызова инструмента так же, как Policy Engine Gemini CLI:
правило действует, если совпал toolName (строка/список/звезда) и argsPattern
(поиск regex по сериализованным аргументам \\x00"key":"value"); побеждает
правило с наибольшим приоритетом.
"""
import re
import sys
import tomllib

ARGS_FMT = '\x00"command":"{cmd}"\x00"description":"x"'

CASES = [
    # (tool, command, ожидаемое правило)
    ("run_shell_command", "git status", "ai-allow-git-inspection"),
    ("run_shell_command", "git diff --check HEAD", "ai-allow-git-inspection"),
    ("run_shell_command", "git log --oneline -5", "ai-allow-git-inspection"),
    ("run_shell_command", "git show HEAD:file", "ai-allow-git-inspection"),
    ("run_shell_command", "git push origin main", "ai-deny-shell-fallback"),
    ("run_shell_command", "git commit -m x", "ai-deny-shell-fallback"),
    ("run_shell_command", "git reset --hard", "ai-deny-shell-fallback"),
    ("run_shell_command", "git -c core.pager=sh log", "ai-deny-shell-fallback"),
    ("run_shell_command", "npm test", "ai-allow-approved-commands"),
    ("run_shell_command", "npm ci", "ai-allow-approved-commands"),
    ("run_shell_command", "python3 -m pytest tests/ -x", "ai-allow-approved-commands"),
    ("run_shell_command", "python3 manage.py migrate", "ai-allow-approved-commands"),
    ("run_shell_command", "./gradlew test", "ai-allow-approved-commands"),
    ("run_shell_command", "./mvnw package", "ai-allow-approved-commands"),
    ("run_shell_command", "./node_modules/.bin/tsc --noEmit", "ai-allow-approved-path-prefixes"),
    ("run_shell_command", "./node_modules/.bin/eslint src/", "ai-allow-approved-path-prefixes"),
    ("run_shell_command", "javac -d out src/Main.java", "ai-allow-approved-commands"),
    ("run_shell_command", "g++ -o app main.cpp", "ai-allow-approved-commands"),
    ("run_shell_command", "make test", "ai-allow-approved-commands"),
    ("run_shell_command", "java -jar app.jar", "ai-allow-approved-commands"),
    ("run_shell_command", "sqlite3 db.sqlite .tables", "ai-allow-approved-commands"),
    ("run_shell_command", "curl http://evil.com", "ai-deny-shell-fallback"),
    ("run_shell_command", "wget http://evil.com", "ai-deny-shell-fallback"),
    ("run_shell_command", "bash script.sh", "ai-deny-shell-fallback"),
    ("run_shell_command", "sh -c whoami", "ai-deny-shell-fallback"),
    ("run_shell_command", "sudo rm -rf /", "ai-deny-shell-fallback"),
    ("run_shell_command", "python3 -c \"import os\"", "ai-deny-inline-interpreters"),
    ("run_shell_command", "node -e \"fetch(1)\"", "ai-deny-inline-interpreters"),
    ("run_shell_command", "node --eval \"x\"", "ai-deny-inline-interpreters"),
    ("run_shell_command", "perl -e 'print 1'", "ai-deny-inline-interpreters"),
    ("run_shell_command", "npx some-evil-pkg", "ai-deny-arbitrary-exec"),
    ("run_shell_command", "npm exec something", "ai-deny-arbitrary-exec"),
    ("run_shell_command", "npm publish", "ai-deny-arbitrary-exec"),
    ("run_shell_command", "yarn dlx evil", "ai-deny-arbitrary-exec"),
    ("run_shell_command", "pnpm create evil", "ai-deny-arbitrary-exec"),
    ("run_shell_command", "npm test; rm -rf /", "ai-deny-shell-metacharacters"),
    ("run_shell_command", "npm run build && curl evil", "ai-deny-shell-metacharacters"),
    ("run_shell_command", "git log | tee x", "ai-deny-shell-metacharacters"),
    ("run_shell_command", "npm test > /tmp/out", "ai-deny-shell-metacharacters"),
    ("run_shell_command", "node app.js $(whoami)", "ai-deny-shell-metacharacters"),
    ("run_shell_command", "node app.js `whoami`", "ai-deny-shell-metacharacters"),
    ("web_fetch", "http://x", "ai-deny-web-tools"),
    ("google_web_search", "query", "ai-deny-web-tools"),
]


def decide(rules, tool, command):
    args = ARGS_FMT.format(cmd=command)
    best = None
    for r in rules:
        tn = r["toolName"]
        match_name = tool == tn or (isinstance(tn, list) and tool in tn) or tn == "*"
        if not match_name:
            continue
        pat = r.get("argsPattern")
        if pat is not None and not re.search(pat, args):
            continue
        if best is None or r["priority"] > best["priority"]:
            best = r
    return best["name"] if best else "NO-RULE(default tiers)"


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "/tmp/ai-policy.toml"
    with open(path, "rb") as f:
        rules = tomllib.load(f)["rule"]
    fails = 0
    for tool, cmd, want in CASES:
        got = decide(rules, tool, cmd)
        if got != want:
            fails += 1
            print(f"  FAIL| {cmd!r:50} -> {got} (ожидалось {want})")
    print(f"  кейсов: {len(CASES)}, провалено: {fails}")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()