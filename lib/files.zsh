# install.sh 的文件操作；仅供内部加载。

die() {
  print -u2 -- "错误：$*"
  exit 1
}

require_directory() {
  local label="$1" directory="$2"
  [[ "$directory" == /* && "${directory:A}" != / \
    && "$directory" != *$'\n'* && "$directory" != *$'\t'* \
    && -d "$directory" && ! -L "$directory" ]] \
    || die "$label 必须是存在的绝对目录，且不能是符号链接：$directory"
}

validate_parent_chain() {
  local file_path="$1" root="$2"
  local parent="${file_path:h}"
  while [[ "$parent" == "$root"/* ]]; do
    [[ ! -L "$parent" && ( ! -e "$parent" || -d "$parent" ) ]] \
      || die "父路径必须是普通目录：$parent"
    parent="${parent:h}"
  done
}

# 参数是 root 下的相对路径。写入前全部检查一遍，避免写到一半才遇到危险路径。
validate_targets() {
  local root="$1" relative target
  shift
  for relative; do
    target="$root/$relative"
    validate_parent_chain "$target" "$root"
    [[ ! -e "$target" || -f "$target" || -L "$target" ]] \
      || die "配置目标必须是文件或符号链接：$target"
  done
}

# 去掉自己的入口区块。旧版整文件生成的入口，其主体属于 dotfiles；
# 第一个工具标记开始的尾部仍保留（例如 Magpie 后加的 agy 区块）。
shell_remainder() {
  local input="$1" output="$2"
  if [[ ! -e "$input" ]]; then
    : > "$output"
    return
  fi
  [[ -f "$input" ]] || die "Zsh 入口必须指向普通文件：$input"
  command awk '
    skipblank { skipblank=0; if ($0 == "") next }
    NR == 1 && $0 == "# 由 install.sh 生成；请编辑 apps/zsh 或 private/zsh。" { legacy=1; next }
    legacy && /^# >>> / { legacy=0 }
    legacy { next }
    $0 == "# >>> dotfiles >>>" {
      if (inside || seen++) exit 2
      inside=1; next
    }
    $0 == "# <<< dotfiles <<<" {
      if (!inside) exit 2
      inside=0; skipblank=1; next
    }
    !inside { print }
    END { if (inside) exit 2 }
  ' "$input" > "$output" || die "dotfiles 的 Zsh 区块标记不完整或重复：$input"
}

validate_source_tree() {
  local tree="$1" entry
  require_directory 源码 "$tree"
  entry="$(command find "$tree" ! -type d ! -type f -print -quit)"
  [[ -z "$entry" ]] || die "源码不能包含符号链接或特殊文件：$entry"
}

# HOME 里的目标不是链接，权限和内容都与渲染结果相同，才算不用改。
same_file() {
  local rendered="$1" target="$2" mode="$3"
  local -a plain=( "$target"(N.f$mode) )
  (( ${#plain} )) && command cmp -s "$rendered" "$target"
}

# 把 HOME 里这些文件的当前版本按相对路径存进 destination，链接和权限保持原样；
# 当时不存在的文件记进 absent，撤销时删除。
snapshot_files() {
  local destination="$1" relative source_file
  local -a absent=()
  shift
  command mkdir -p -m 700 "$destination"
  for relative; do
    source_file="$home_dir/$relative"
    if [[ -e "$source_file" || -L "$source_file" ]]; then
      command mkdir -p -m 700 "$destination/${relative:h}"
      # -RP 在 BSD/GNU 上都保留链接本身；-p 保留原文件权限。
      command cp -RPp "$source_file" "$destination/$relative"
    else
      absent+=("$relative")
    fi
  done
  (( ! ${#absent} )) || print -rl -- "${absent[@]}" > "$destination/absent"
}

# 读出一份备份：backup_files 是存下来的文件，backup_absent 是当时不存在的文件。
read_backup() {
  local backup="$1"
  backup_files=( "$backup"/**/*(ND^/) )
  backup_files=( "${(@)backup_files#$backup/}" )
  backup_files=( "${(@)backup_files:#absent}" )
  backup_absent=()
  [[ ! -f "$backup/absent" ]] || backup_absent=( ${(f)"$(<"$backup/absent")"} )
}

# 按时间命名。同一秒内或时钟回拨时，接着最新一份编号，让最新的一份始终排在最后。
next_backup() {
  local name="$(command date +%Y%m%d-%H%M%S)" latest
  local -i number=1
  local -a backups=( "$backups_dir"/*(N/n) )
  if (( ${#backups} )); then
    latest="${backups[-1]:t}"
    if [[ ! "$name" > "${latest%%.*}" ]]; then
      [[ "$latest" != *.* ]] || number="${latest##*.}"
      name="${latest%%.*}.$(( number + 1 ))"
    fi
  fi
  print -r -- "$backups_dir/$name"
}

prune_backups() {
  local -a backups=( "$backups_dir"/*(N/n) )
  (( ${#backups} > backup_limit )) || return 0
  command rm -rf "${(@)backups[1,${#backups}-backup_limit]}"
}

# 先复制到目标所在目录的临时位置再改名覆盖，HOME 里不会出现写了一半的文件。
put_file() {
  local source_file="$1" target="$2"
  local parent="${target:h}"
  command mkdir -p -m 700 "$parent"
  target_staging="$(command mktemp -d "$parent/.dotfiles.XXXXXX")"
  command cp -RPp "$source_file" "$target_staging/config"
  # BSD/GNU mv 都可能进入指向目录的目标链接，先删除链接本身。
  [[ ! -L "$target" ]] || command rm -f "$target"
  command mv -f "$target_staging/config" "$target"
  command rmdir "$target_staging"
  target_staging=''
}

list_files() {
  local label="$1" relative
  shift
  for relative; do
    print -r -- "  $label~/$relative"
  done
}
