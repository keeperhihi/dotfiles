#!/usr/bin/env zsh

emulate -LR zsh
# 函数内因 ERR_EXIT 退出时，也必须执行全局清理钩子。
setopt ERR_EXIT NO_UNSET PIPE_FAIL POSIX_TRAPS
umask 077

usage() {
  print -- '用法：./install.sh [-r]'
  print -- '  无参数  安装；先备份这次要改动的文件，保留最近 10 份'
  print -- '  -r      撤销最近一次改动；再执行一次就换回来'
}

(( $# <= 1 )) || { usage >&2; exit 2; }
case "${1:-}" in
  '') action=install ;;
  -r) action=undo ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac

typeset repo_dir="${${(%):-%x}:A:h}"
source "$repo_dir/lib/files.zsh"
source "$repo_dir/lib/config.zsh"

require_directory HOME "${HOME:-}"
typeset home_dir="${HOME:A}"
typeset private_dir="$repo_dir/private"
typeset state_dir="$home_dir/.local/state/dotfiles"
typeset backups_dir="$state_dir/backups"
typeset -i backup_limit=10
typeset staging_dir='' target_staging='' backup latest record relative renderer mode
typeset -a backups backup_files backup_absent changed

cleanup() {
  [[ -z "$target_staging" ]] || command rm -rf "$target_staging"
  [[ -z "$staging_dir" ]] || command rm -rf "$staging_dir"
  return 0
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

validate_parent_chain "$backups_dir" "$home_dir"
[[ ! -L "$backups_dir" && ( ! -e "$backups_dir" || -d "$backups_dir" ) ]] \
  || die "备份路径必须是普通目录：$backups_dir"

if [[ "$action" == undo ]]; then
  backups=( "$backups_dir"/*(N/n) )
  (( ${#backups} )) || die '没有可撤销的改动'
  latest="${backups[-1]}"
  read_backup "$latest"
  validate_targets "$home_dir" "${backup_files[@]}" "${backup_absent[@]}"
  # 换下来的文件先存成新备份再写 HOME；中途失败时两边的版本都还在备份里。
  staging_dir="$(command mktemp -d "$state_dir/.pending.XXXXXX")"
  snapshot_files "$staging_dir/backup" "${backup_files[@]}" "${backup_absent[@]}"
  backup="$(next_backup)"
  command mv "$staging_dir/backup" "$backup"
  for relative in "${backup_files[@]}"; do
    put_file "$latest/$relative" "$home_dir/$relative"
  done
  for relative in "${backup_absent[@]}"; do
    command rm -f "$home_dir/$relative"
  done
  command rm -rf "$latest"
  print -- '已撤销上一次改动：'
  list_files '恢复 ' "${backup_files[@]}"
  list_files '删除 ' "${backup_absent[@]}"
  print -r -- "换下来的文件已备份到 ~/${backup#$home_dir/}，再运行一次 ./install.sh -r 就换回来。"
  print -- '重新打开终端后生效。'
  exit 0
fi

validate_targets "$home_dir" "${(@)targets%% *}"

typeset platform
case "$(command uname -s)" in
  Darwin) platform=darwin ;;
  Linux) platform=linux ;;
  *) die '只支持 macOS 和 Linux' ;;
esac

validate_source_tree "$repo_dir/apps"
if [[ -e "$private_dir" || -L "$private_dir" ]]; then
  require_directory private "$private_dir"
  command chmod -R 700 "$private_dir"
  validate_source_tree "$private_dir"
  command find "$private_dir" -type f -exec chmod 600 {} +
fi

command mkdir -p -m 700 "$state_dir"
command chmod 700 "$state_dir"
staging_dir="$(command mktemp -d "$state_dir/.pending.XXXXXX")"

# 全部渲染成功后，只改与 HOME 不一致的目标；写之前先把它们的当前版本存成一份备份。
render_targets "$staging_dir/rendered"
for record in "${targets[@]}"; do
  read -r relative renderer mode <<< "$record"
  same_file "$staging_dir/rendered/$relative" "$home_dir/$relative" "$mode" \
    || changed+=("$relative")
done
if (( ! ${#changed} )); then
  print -- '已是最新，没有需要改动的文件。'
  exit 0
fi

snapshot_files "$staging_dir/backup" "${changed[@]}"
command mkdir -p -m 700 "$backups_dir"
backup="$(next_backup)"
command mv "$staging_dir/backup" "$backup"
for relative in "${changed[@]}"; do
  put_file "$staging_dir/rendered/$relative" "$home_dir/$relative"
done
prune_backups

print -- '已更新：'
list_files '' "${changed[@]}"
print -r -- "改动前的文件已备份到 ~/${backup#$home_dir/}，可用 ./install.sh -r 撤销。"
print -- "安装完成：$platform，关闭旧终端窗口后重新打开。"
