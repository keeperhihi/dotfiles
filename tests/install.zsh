#!/usr/bin/env zsh

# 在临时仓库与 HOME 中验证公开安装入口，不读取本机 private 配置。
emulate -LR zsh
setopt ERR_EXIT NO_UNSET PIPE_FAIL POSIX_TRAPS

typeset repo_root="${${(%):-%x}:A:h:h}"
typeset test_root="$(command mktemp -d "${TMPDIR:-/tmp}/dotfiles test.XXXXXX")"
test_root="${test_root:A}"
trap 'command rm -rf "$test_root"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

typeset test_source="$test_root/source" test_home test_platform backups_dir backup output relative round zshrc_inode
typeset -a backups targets=(.zshrc .zprofile .config/zsh/interactive.zsh .config/zsh/profile.zsh .zimrc .vimrc)
typeset -i checks=0
command mkdir -p "$test_source" "$test_root/bin" "$test_root/external"
command cp -R "$repo_root/apps" "$repo_root/lib" "$repo_root/install.sh" "$test_source/"
command cp "$test_source/apps/vim/vimrc" "$test_root/vimrc"
print -r -- outside > "$test_root/external/config"

# 仅替换平台检测；文件操作始终使用宿主系统的 BSD/GNU 工具。
cat > "$test_root/bin/uname" <<'EOF'
#!/bin/sh
printf '%s\n' "$TEST_PLATFORM"
EOF
command chmod +x "$test_root/bin/uname"

fail() {
  print -u2 -- "失败：$*"
  [[ ! -f "$test_root/output" ]] || command cat "$test_root/output" >&2
  exit 1
}

check() {
  local label="$1"
  shift
  "$@" || fail "$test_platform $label"
  (( checks += 1 ))
}

mode() {
  case "$OSTYPE" in
    darwin*) command stat -f '%Lp' "$1" ;;
    linux*) command stat -c '%a' "$1" ;;
  esac
}

inode() {
  case "$OSTYPE" in
    darwin*) command stat -f '%i' "$1" ;;
    linux*) command stat -c '%i' "$1" ;;
  esac
}

run_install() {
  command env HOME="$test_home" PATH="$test_root/bin:$PATH" \
    TEST_PLATFORM="$test_platform" "$test_source/install.sh" "$@" \
    < /dev/null > "$test_root/output" 2>&1
}

expect_failure() {
  if run_install "$@"; then
    fail "命令应失败：install.sh $*"
  fi
  (( checks += 1 ))
}

new_home() {
  test_home="$test_root/$test_platform $1"
  backups_dir="$test_home/.local/state/dotfiles/backups"
  command mkdir -p "$test_home"
}

# 按名字排序，最后一份最新。
list_backups() {
  backups=( "$backups_dir"/*(N/n) )
}

same_targets() {
  local relative
  for relative in "${targets[@]}"; do
    command cmp -s "$1/$relative" "$test_home/$relative" || return 1
  done
}

# 文件 stub：参数里出现 HOME 中的 .vimrc 时失败，其余照常执行。
fail_on_vimrc() {
  cat > "$test_root/bin/$1" <<EOF
#!/bin/sh
for value do
  [ "\$value" != "\$HOME/.vimrc" ] || exit 1
done
exec /bin/$1 "\$@"
EOF
  command chmod +x "$test_root/bin/$1"
}

for test_platform in Darwin Linux; do
  # 空 HOME、没有 private：首次安装新建全部目标，-r 删掉它们，再 -r 换回来。
  command rm -rf "$test_source/private"
  new_home empty
  expect_failure -r
  expect_failure unexpected
  check '没有备份时撤销不创建状态目录' test ! -e "$test_home/.local"
  run_install || fail '首次安装失败'
  list_backups
  check '首次安装存一份备份' test ${#backups} = 1
  check '备份目录权限' test "$(mode "$backups_dir")" = 700
  check '新建的目标全部记入 absent' test "$(<"${backups[-1]}/absent")" = "${(F)targets}"
  check 'Zsh 交互配置语法' zsh -n "$test_home/.zshrc"
  check 'Zsh 登录配置语法' zsh -n "$test_home/.zprofile"
  check 'Zsh 交互主体语法' zsh -n "$test_home/.config/zsh/interactive.zsh"
  check 'Zsh 登录主体语法' zsh -n "$test_home/.config/zsh/profile.zsh"
  check 'Zim 配置语法' zsh -n "$test_home/.zimrc"
  check 'Vim 配置可加载' env HOME="$test_home" vim -Nu "$test_home/.vimrc" -i NONE -n -es +'qa!'
  if [[ "$test_platform" == Darwin ]]; then
    check '加载 macOS 片段' grep -q HOMEBREW "$test_home/.config/zsh/profile.zsh"
  elif command grep -q HOMEBREW "$test_home/.config/zsh/profile.zsh"; then
    fail 'Linux 加载了 macOS 片段'
  fi
  for relative in "${targets[@]}"; do
    command mkdir -p "$test_root/$test_platform installed/${relative:h}"
    command cp -p "$test_home/$relative" "$test_root/$test_platform installed/$relative"
  done
  run_install || fail '重复安装失败'
  check '没有改动时提示已是最新' grep -q '已是最新' "$test_root/output"
  list_backups
  check '没有改动时不新增备份' test ${#backups} = 1
  run_install -r || fail '撤销首次安装失败'
  for relative in "${targets[@]}"; do
    check "撤销删除新建的 $relative" test ! -e "$test_home/$relative"
  done
  list_backups
  check '撤销后备份数不变' test ${#backups} = 1
  check '换下来的安装结果存进新备份' cmp -s "${backups[-1]}/.zshrc" "$test_root/$test_platform installed/.zshrc"
  run_install -r || fail '撤回撤销失败'
  check '再次撤销换回安装结果' same_targets "$test_root/$test_platform installed"
  check '换回后保留安装权限' test "$(mode "$test_home/.vimrc")" = 644

  # 已有文件的权限、指向文件或目录的链接、悬空链接都原样进备份，撤销时原样放回。
  command mkdir -p "$test_source/private/zsh" "$test_source/private/vim"
  print -r -- 'export DOTFILES_TEST=private' > "$test_source/private/zsh/environment.zsh"
  print -r -- '" private vim' > "$test_source/private/vim/vimrc"
  new_home existing
  command mkdir -p "$test_home/.config/zsh"
  print -r -- original > "$test_home/.zshrc"
  command chmod 640 "$test_home/.zshrc"
  print -r -- 'old body' > "$test_home/.config/zsh/interactive.zsh"
  command chmod 400 "$test_home/.config/zsh/interactive.zsh"
  command ln -s "$test_root/external/config" "$test_home/.vimrc"
  command ln -s "$test_root/external" "$test_home/.zimrc"
  command ln -s missing "$test_home/.config/zsh/profile.zsh"
  print -r -- unmanaged > "$test_home/.gitconfig"
  run_install || fail '已有配置安装失败'
  list_backups
  backup="${backups[-1]}"
  check '备份发生在覆盖之前' test "$(<"$backup/.zshrc")" = original
  check '备份保留原权限' test "$(mode "$backup/.zshrc")" = 640
  check '备份保留只读权限' test "$(mode "$backup/.config/zsh/interactive.zsh")" = 400
  check '备份保留文件链接' test "$(readlink "$backup/.vimrc")" = "$test_root/external/config"
  check '备份保留目录链接' test "$(readlink "$backup/.zimrc")" = "$test_root/external"
  check '备份保留悬空链接' test "$(readlink "$backup/.config/zsh/profile.zsh")" = missing
  check 'absent 只记安装前不存在的文件' test "$(<"$backup/absent")" = .zprofile
  check '安装权限' test "$(mode "$test_home/.zshrc")" = 600
  check '链接换成普通文件' test ! -L "$test_home/.vimrc"
  check 'private 文件权限' test "$(mode "$test_source/private/zsh/environment.zsh")" = 600
  check 'private 目录权限' test "$(mode "$test_source/private/zsh")" = 700
  check 'Zsh 私有片段最后拼接' test "$(tail -n 2 "$test_home/.config/zsh/interactive.zsh")" = 'export DOTFILES_TEST=private'
  check 'Vim 私有配置接在共享配置之后' test "$(tail -n 2 "$test_home/.vimrc")" = '" private vim'
  check '入口保留原有内容' grep -qx original "$test_home/.zshrc"
  run_install -r || fail '已有配置撤销失败'
  check '入口整个换回安装前' test "$(<"$test_home/.zshrc")" = original
  check '恢复原始权限' test "$(mode "$test_home/.zshrc")" = 640
  check '恢复只读文件' test "$(<"$test_home/.config/zsh/interactive.zsh")" = 'old body'
  check '恢复只读权限' test "$(mode "$test_home/.config/zsh/interactive.zsh")" = 400
  check '恢复文件链接' test "$(readlink "$test_home/.vimrc")" = "$test_root/external/config"
  check '恢复目录链接' test "$(readlink "$test_home/.zimrc")" = "$test_root/external"
  check '恢复悬空链接' test "$(readlink "$test_home/.config/zsh/profile.zsh")" = missing
  check '删除安装前不存在的文件' test ! -e "$test_home/.zprofile"
  check '链接外部文件不变' test "$(<"$test_root/external/config")" = outside
  check '不碰仓库外的其他配置' test "$(<"$test_home/.gitconfig")" = unmanaged

  # 只改有差异的文件；权限不同或换成链接也算差异；仓库外的改动能从备份找回。
  new_home changes
  run_install || fail '变更场景首次安装失败'
  zshrc_inode="$(inode "$test_home/.zshrc")"
  print -r -- '" shared change' >> "$test_source/apps/vim/vimrc"
  run_install || fail '共享配置变更后安装失败'
  list_backups
  check '只备份要改的文件' test "$(cd "${backups[-1]}" && command find . ! -type d -print)" = ./.vimrc
  check '只列出改动的文件' test "$(command grep '^  ~/' "$test_root/output")" = '  ~/.vimrc'
  check '没改的文件不重写' test "$(inode "$test_home/.zshrc")" = "$zshrc_inode"
  command cp -p "$test_home/.vimrc" "$test_root/rendered vimrc"
  print -r -- '" outside edit' >> "$test_home/.vimrc"
  command cp -p "$test_home/.vimrc" "$test_root/outside vimrc"
  run_install || fail '仓库外改动后安装失败'
  list_backups
  check '仓库外的改动进了备份' cmp -s "${backups[-1]}/.vimrc" "$test_root/outside vimrc"
  run_install -r || fail '撤销覆盖仓库外改动的安装失败'
  check '撤销找回仓库外的改动' cmp -s "$test_home/.vimrc" "$test_root/outside vimrc"
  run_install -r || fail '撤回撤销失败'
  check '再次撤销换回安装结果' cmp -s "$test_home/.vimrc" "$test_root/rendered vimrc"
  command chmod 644 "$test_home/.zshrc"
  command cp "$test_home/.zimrc" "$test_root/external/zimrc"
  command rm "$test_home/.zimrc"
  command ln -s "$test_root/external/zimrc" "$test_home/.zimrc"
  run_install || fail '权限和链接变化后安装失败'
  list_backups
  check '权限不同也重写' test "$(mode "$test_home/.zshrc")" = 600
  check '链接换回普通文件' test ! -L "$test_home/.zimrc"
  check '备份里是改权限前的入口' test "$(mode "${backups[-1]}/.zshrc")" = 644
  check '备份里是链接本身' test "$(readlink "${backups[-1]}/.zimrc")" = "$test_root/external/zimrc"

  # 只保留最新 10 份；同一秒内连续安装和撤销，最新的一份仍排在最后。
  for round in {1..11}; do
    print -r -- "\" round $round" >> "$test_source/apps/vim/vimrc"
    run_install || fail "第 $round 轮安装失败"
  done
  list_backups
  check '只保留最新 10 份' test ${#backups} = 10
  check '最新一份含上一轮改动' grep -qx '" round 10' "${backups[-1]}/.vimrc"
  check '最新一份不含本轮改动' test "$(command grep -c '^" round 11$' "${backups[-1]}/.vimrc" || true)" = 0
  run_install -r || fail '撤销第 11 轮失败'
  run_install || fail '重装第 11 轮失败'
  run_install -r || fail '再次撤销第 11 轮失败'
  check '撤销的是最近一次安装' test "$(command grep -c '^" round 11$' "$test_home/.vimrc" || true)" = 0
  command cp "$test_root/vimrc" "$test_source/apps/vim/vimrc"

  # 渲染或备份失败时不写 HOME，也不新增备份。
  new_home failures
  run_install || fail '失败场景首次安装失败'
  print -r -- '" outside' >> "$test_home/.vimrc"
  command cp -p "$test_home/.vimrc" "$test_root/before vimrc"
  command cp -p "$test_home/.config/zsh/interactive.zsh" "$test_root/before interactive"
  command cp -RPp "$backups_dir" "$test_root/expected backups"
  command mv "$test_source/apps/vim/vimrc" "$test_root/moved vimrc"
  expect_failure
  command mv "$test_root/moved vimrc" "$test_source/apps/vim/vimrc"
  check '渲染失败不写 HOME' cmp -s "$test_home/.vimrc" "$test_root/before vimrc"
  check '渲染失败不新增备份' diff -r "$backups_dir" "$test_root/expected backups"
  fail_on_vimrc cp
  expect_failure
  command rm "$test_root/bin/cp"
  check '备份失败不写 HOME' cmp -s "$test_home/.vimrc" "$test_root/before vimrc"
  check '备份失败不新增备份' diff -r "$backups_dir" "$test_root/expected backups"
  command rm -rf "$test_root/expected backups"

  # 写到一半失败时备份已经存好，-r 能全部还原；撤销写到一半失败时，两边的版本都还在备份里。
  print -r -- 'export DOTFILES_TEST=changed' > "$test_source/private/zsh/environment.zsh"
  fail_on_vimrc mv
  expect_failure
  command rm "$test_root/bin/mv"
  check '失败前已写入前面的目标' grep -qx 'export DOTFILES_TEST=changed' "$test_home/.config/zsh/interactive.zsh"
  list_backups
  check '写入前已存好备份' cmp -s "${backups[-1]}/.vimrc" "$test_root/before vimrc"
  run_install -r || fail '写入失败后撤销失败'
  check '撤销还原已写入的目标' cmp -s "$test_home/.config/zsh/interactive.zsh" "$test_root/before interactive"
  check '撤销还原没写成的目标' cmp -s "$test_home/.vimrc" "$test_root/before vimrc"
  list_backups
  backup="${backups[-1]}"
  fail_on_vimrc mv
  expect_failure -r
  command rm "$test_root/bin/mv"
  check '撤销失败保留要换回的备份' grep -qx 'export DOTFILES_TEST=changed' "$backup/.config/zsh/interactive.zsh"
  list_backups
  check '撤销失败前已存好换下来的文件' cmp -s "${backups[-1]}/.config/zsh/interactive.zsh" "$test_root/before interactive"
  check '失败后无临时文件残留' test -z "$(command find "$test_home" \( -name '.dotfiles.*' -o -name '.pending.*' \) -print)"
  print -r -- 'export DOTFILES_TEST=private' > "$test_source/private/zsh/environment.zsh"

  # 从旧版整文件入口升级：旧主体移出入口，工具区块保留；入口已有区块时，安装和撤销都不动它。
  new_home 'tool block'
  cat > "$test_home/.zshrc" <<'EOF'
# 由 install.sh 生成；请编辑 apps/zsh 或 private/zsh。
export OLD_SETTING=old

# >>> example tool >>>
example_tool() { print -r -- tool; }
# <<< example tool <<<
EOF
  run_install || fail '旧版 Zsh 入口交接失败'
  list_backups
  check '升级前的入口在备份里' grep -q OLD_SETTING "${backups[-1]}/.zshrc"
  check '旧生成主体已移出入口' test "$(grep -c OLD_SETTING "$test_home/.zshrc" || true)" = 0
  check '其他工具区块仍在' grep -q 'example_tool()' "$test_home/.zshrc"
  command cp "$test_home/.zshrc" "$test_root/entry"
  run_install || fail '与其他工具共存时重装失败'
  check '重复安装入口不变化' cmp -s "$test_root/entry" "$test_home/.zshrc"
  check '只存在一个 dotfiles 区块' test "$(grep -c '^# >>> dotfiles >>>$' "$test_home/.zshrc")" = 1
  # 验证实际 source 链，不启动 Zim 或其他外部程序。
  print -r -- 'export DOTFILES_ENTRY_TEST=loaded' > "$test_home/.config/zsh/interactive.zsh"
  output="$(env HOME="$test_home" zsh -df -c 'source "$HOME/.zshrc"; print -r -- "$DOTFILES_ENTRY_TEST"; example_tool')"
  check '默认入口同时加载主体和其他工具函数' test "$output" = $'loaded\ntool'
  print -r -- 'export AFTER_INSTALL=kept' >> "$test_home/.zshrc"
  command cp "$test_home/.zshrc" "$test_root/entry"
  run_install || fail '入口有后加内容时安装失败'
  list_backups
  check '入口已有区块时安装不改入口' cmp -s "$test_root/entry" "$test_home/.zshrc"
  check '没改的入口不进备份' test ! -e "${backups[-1]}/.zshrc"
  run_install -r || fail '与其他工具共存时撤销失败'
  check '撤销不碰已有区块的入口' cmp -s "$test_root/entry" "$test_home/.zshrc"
  check '撤销换回被改过的主体' test "$(<"$test_home/.config/zsh/interactive.zsh")" = 'export DOTFILES_ENTRY_TEST=loaded'

  new_home malformed
  print -rl -- '# >>> dotfiles >>>' 'unfinished' > "$test_home/.zshrc"
  command cp "$test_home/.zshrc" "$test_root/entry"
  expect_failure
  check '区块损坏不覆盖入口' cmp -s "$test_root/entry" "$test_home/.zshrc"
  check '区块损坏不提前安装主体' test ! -e "$test_home/.config/zsh/interactive.zsh"
  check '区块损坏不新增备份' test ! -e "$backups_dir"

  # 对所有目标提前检查，避免遇到靠后的危险路径时已经写入前面的配置。
  for output in .config .local; do
    new_home "parent $output"
    print -r -- safe > "$test_home/.zshrc"
    command ln -s "$test_root/external" "$test_home/$output"
    expect_failure
    check '拒绝符号链接父目录前不写入' test "$(<"$test_home/.zshrc")" = safe
  done
  new_home directory
  print -r -- safe > "$test_home/.zshrc"
  command mkdir -p "$test_home/.vimrc"
  expect_failure
  check '拒绝目录目标前不写入' test "$(<"$test_home/.zshrc")" = safe
done

print -- "通过：$checks 项检查，覆盖 darwin/linux 渲染、安装、按次备份、撤销及失败恢复。"
