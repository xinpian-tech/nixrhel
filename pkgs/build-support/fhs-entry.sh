#!@runtimeShell@
set -euo pipefail
shopt -s nullglob dotglob

# Substituted values below are single-quoted literals from lib.escapeShellArgs;
# consumer strings containing '$' are intentionally not expanded by bash.
# shellcheck disable=SC2016
{
  launcher_name=@launcherName@
  runtime_rootfs=@runtimeRootfs@
  readlink_bin=@readlinkBin@
  bwrap_bin=@bwrapBin@
  default_ca_bundle=@defaultCaBundle@
  uname_bin=@unameBin@
  path_prefix=@pathPrefix@

  replaced_paths=(@replacedPaths@)
  directories=(@directories@)
  whole_software_paths=(@wholeSoftwarePaths@)
  runtime_config=(@runtimeConfig@)
  certificate_paths=(@certificatePaths@)
  uname_directories=(@unameDirectories@)

  mount_ops=(@mountOps@)
  mount_sources=(@mountSources@)
  mount_source_envs=(@mountSourceEnvs@)
  mount_targets=(@mountTargets@)

  env_keys=(@envKeys@)
  env_values=(@envValues@)

  configured_command=(@configuredCommand@)
}

declare -A replaced=()
for path in "${replaced_paths[@]}"; do
  replaced["$path"]=1
done

declare -A recreated_dir=()
for directory in "${directories[@]}"; do
  recreated_dir["$directory"]=1
done

bwrap_args=(--tmpfs /)
bind_entry() {
  if [[ -L "$1" ]]; then
    bwrap_args+=(--symlink "$("$readlink_bin" "$1")" "$2")
  elif [[ "$1" == "$runtime_rootfs"/* ]]; then
    bwrap_args+=(--ro-bind "$1" "$2")
  else
    bwrap_args+=(--dev-bind "$1" "$2")
  fi
}

for directory in "${directories[@]}"; do
  [[ "$directory" == / ]] || bwrap_args+=(--dir "$directory")
  # In /etc, host configuration wins unless explicitly replaced below.
  # Software directories always come from the selected runtime.
  sources=("$directory" "$runtime_rootfs$directory")
  case "$directory" in
    /usr | /usr/* | /bin | /bin/* | /sbin | /sbin/* | /lib | /lib/* | /lib64 | /lib64/*)
      sources=("$runtime_rootfs$directory")
      ;;
  esac
  for source_directory in "${sources[@]}"; do
    for source in "$source_directory"/*; do
      target="${directory%/}/${source##*/}"
      [[ -z "${replaced[$target]:-}" ]] || continue
      if [[ "${#sources[@]}" == 2 && "$source_directory" != "$directory" && ( -e "$target" || -L "$target" ) ]]; then
        continue
      fi
      bind_entry "$source" "$target"
    done
  done
done

# Whole directories keep runtime symlinks such as /bin -> usr/bin.
for target in "${whole_software_paths[@]}"; do
  [[ -e "$runtime_rootfs$target" || -L "$runtime_rootfs$target" ]] || continue
  bind_entry "$runtime_rootfs$target" "$target"
done

for target in "${runtime_config[@]}"; do
  [[ -e "$runtime_rootfs$target" ]] || continue
  bwrap_args+=(--ro-bind "$runtime_rootfs$target" "$target")
done

replace_uname() {
  local directory=$1 source="$runtime_rootfs$1" entry
  [[ -e "$source" || -L "$source" ]] || return 0
  if [[ -L "$source" ]]; then
    # A merged /bin resolves to /usr/bin, which is replaced separately.
    if [[ "$directory" == /bin ]]; then
      case "$("$readlink_bin" "$source")" in
        usr/bin | /usr/bin) return 0 ;;
      esac
    fi
    printf '%s\n' "$launcher_name: cannot replace uname below symlinked $directory" >&2
    exit 1
  fi
  # Binding over a regular file overrides it without following links.
  if [[ -f "$source/uname" && ! -L "$source/uname" ]]; then
    bwrap_args+=(--ro-bind "$uname_bin" "$directory/uname")
    return 0
  fi
  # A symlinked or missing uname would redirect the bind elsewhere, so
  # list the directory privately and add uname as a new file.
  bwrap_args+=(--tmpfs "$directory")
  for entry in "$source"/*; do
    [[ "${entry##*/}" != uname ]] || continue
    bind_entry "$entry" "$directory/${entry##*/}"
  done
  bwrap_args+=(--ro-bind "$uname_bin" "$directory/uname" --remount-ro "$directory")
}

if [[ -n "$uname_bin" ]]; then
  for directory in "${uname_directories[@]}"; do
    if [[ -n "${recreated_dir[$directory]:-}" ]]; then
      bwrap_args+=(--ro-bind "$uname_bin" "$directory/uname")
    else
      replace_uname "$directory"
    fi
  done
fi

ca_bundle=$default_ca_bundle
for candidate in "${SSL_CERT_FILE:-}" "${certificate_paths[@]}"; do
  [[ -n "$candidate" && -s "$candidate" ]] || continue
  ca_bundle=$candidate
  break
done
for target in "${certificate_paths[@]}"; do
  bwrap_args+=(--ro-bind "$ca_bundle" "$target")
done

for i in "${!mount_targets[@]}"; do
  env_var=${mount_source_envs[$i]}
  if [[ -n "$env_var" ]]; then
    mount_source=${!env_var:-}
    if [[ -z "$mount_source" ]]; then
      printf '%s\n' "$launcher_name: Set $env_var to the mount source" >&2
      exit 1
    fi
  else
    mount_source=${mount_sources[$i]}
  fi
  bwrap_args+=("${mount_ops[$i]}" "$mount_source" "${mount_targets[$i]}")
done

bwrap_args+=(--setenv PATH "$path_prefix${PATH:+:$PATH}")
for i in "${!env_keys[@]}"; do
  bwrap_args+=(--setenv "${env_keys[$i]}" "${env_values[$i]}")
done

command=("${configured_command[@]}" "$@")
[[ "${#command[@]}" != 0 ]] || command=(/bin/bash)
exec "$bwrap_bin" "${bwrap_args[@]}" -- "${command[@]}"
