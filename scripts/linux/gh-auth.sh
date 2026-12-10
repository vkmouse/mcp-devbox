#!/usr/bin/env bash
# 清掉舊的 GitHub 登入，用你自己的帳號重新登入 gh，並讓 git 使用這個登入（Codespaces 內建的 GITHUB_TOKEN
# 通常只有目前這個 repo 的權限，推其他 repo 會被拒絕）。
#
# 每次執行都會先登出 gh 裡的 github.com 帳號、清掉 git 全域的 github.com credential 設定，
# 再重新登入。Codespaces 內建的系統設定（/etc/gitconfig）不會動。
#
# 用法（請在「你自己的 Codespaces 終端機」執行，登入需要你輸入一次性代碼）：
#   bash scripts/linux/gh-auth.sh
#
# 腳本裡的 unset 只影響腳本本身，不會改到你的終端機。之後要用這個登入推送：
#   env -u GITHUB_TOKEN -u GH_TOKEN git push

set -uo pipefail
# shellcheck source=scripts/linux/lib.sh
. "$(dirname "$(readlink -f "$0")")/lib.sh"

case "${1:-}" in
  "") ;;
  -h|--help) usage; exit 0 ;;
  *) die "不認得的參數：$1（用 --help 看用法）" ;;
esac

command -v gh > /dev/null 2>&1 || die "找不到 gh，請先安裝 GitHub CLI（https://cli.github.com）"

# 有這兩個變數時，gh 會優先用它們，不讓你另外登入
unset GITHUB_TOKEN GH_TOKEN

# 先確認能登入才清除，避免清掉舊登入後卻無法重登
[ -t 0 ] || die "不是互動式終端機，無法登入（什麼都沒有清除）。請在你自己的終端機執行。"

say "清除舊的登入"
while gh auth token -h github.com > /dev/null 2>&1; do
  gh auth logout -h github.com || die "gh auth logout 失敗"
done
for host in github.com gist.github.com; do
  git config --global --unset-all "credential.https://$host.helper" 2> /dev/null
  rc=$?
  # 5 代表本來就沒有這個設定
  [ "$rc" -eq 0 ] || [ "$rc" -eq 5 ] || die "清除 git 的 $host credential 設定失敗"
done
ok "已清除"

say "登入 GitHub"
gh auth login -h github.com -p https -w || die "登入失敗"

say "讓 git 使用 gh 的登入"
gh auth setup-git -h github.com || die "gh auth setup-git 失敗"

say "目前狀態"
gh auth status -h github.com || die "登入狀態不正常"

echo
echo "推送時請加上：env -u GITHUB_TOKEN -u GH_TOKEN git push"
