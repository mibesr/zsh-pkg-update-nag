# mise provider: global tools + optional self-update / bootstrap actions.
# Tools: mise outdated --global → mise upgrade --global <tool> (no --bump).
# Synthetic rows (config-gated, not subject to the tool allowlist):
#   mise-self            — mise itself is outdated → mise self-update -y
#   bootstrap-apply      — bootstrap packages drift → apply -y (+ upgrade -y)
#   bootstrap-prune-cask — prune dry-run has work → prune --manager brew-cask -y
# Min-age for tools is forwarded to mise's native --minimum-release-age when set.

_zpun_provider_mise() {
  emulate -L zsh
  setopt local_options

  (( $+commands[mise] )) || return 0

  _zpun_mise_emit_tools
  _zpun_mise_emit_self
  _zpun_mise_emit_bootstrap
  _zpun_mise_emit_bootstrap_prune_cask
  return 0
}

_zpun_mise_emit_tools() {
  emulate -L zsh
  setopt local_options

  local threshold=$(_zpun_mise_age_limit)
  local help_out=
  help_out=$(mise outdated --help 2>/dev/null) || help_out=

  local -a outdated_cmd=(mise outdated --global)
  if (( threshold > 0 )) && [[ $help_out == *'--minimum-release-age'* ]]; then
    outdated_cmd+=(--minimum-release-age "${threshold}d")
  fi
  [[ $help_out == *'--no-header'* ]] && outdated_cmd+=(--no-header)

  local raw line name current latest
  integer tools_rc=0
  raw=$("${outdated_cmd[@]}" 2>/dev/null)
  tools_rc=$?
  if [[ -z $raw ]]; then
    (( tools_rc )) && return 1
  else
    while IFS= read -r line; do
      [[ -n $line && $line != Plugin* && $line != TOOL* && $line != ---* && $line != Name* && $line != name* ]] || continue
      if [[ $line =~ '^[[:space:]]*([A-Za-z0-9_@./+:-]+)[[:space:]]+[^[:space:]]+[[:space:]]+([^[:space:]]+)[[:space:]]+([^[:space:]]+)' ]]; then
        name=${match[1]}; current=${match[2]}; latest=${match[3]}
        [[ $name == skill:* || $current == "$latest" ]] && continue
        print -r -- "${name}"$'\t'"${current}"$'\t'"${latest}"
      fi
    done <<< "$raw" | _zpun_filter_by_allowlist mise
  fi

  _zpun_mise_emit_self
  _zpun_mise_emit_bootstrap
  _zpun_mise_emit_bootstrap_prune_cask
  return 0
}

_zpun_mise_emit_self() {
  emulate -L zsh
  setopt local_options

  [[ ${zsh_pkg_update_nag_mise_self:-on} == on ]] || return 0

  local threshold=$(_zpun_mise_age_limit)
  local -a ver_env=()
  (( threshold > 0 )) && ver_env=(MISE_SELF_UPDATE_MINIMUM_RELEASE_AGE="${threshold}d")

  local ver_json current latest=
  ver_json=$(env "${ver_env[@]}" mise version --json 2>/dev/null) || return 0

  if [[ $ver_json =~ '"version"[[:space:]]*:[[:space:]]*"([^"[:space:]]+)' ]]; then
    current=${match[1]}
  fi
  [[ -n $current ]] || return 0

  if [[ ${ZPUN_FIXTURE_MISE:-} =~ 'self:([^:[:space:]]+)' ]]; then
    latest=${match[1]}
  elif [[ $ver_json =~ '"latest"[[:space:]]*:[[:space:]]*"v?([0-9]+\.[0-9]+\.[0-9]+)"' ]]; then
    latest=${match[1]}
  fi

  [[ -n $latest && $latest != "$current" && $latest == [0-9]*.[0-9]*.[0-9]* ]] || return 0

  if [[ ${ZPUN_FIXTURE_MISE:-} != *self* ]]; then
    local doctor=
    doctor=$(mise doctor 2>/dev/null) || doctor=
    [[ $doctor == *'self_update_available: no'* ]] && return 0
  fi

  print -r -- "mise-self"$'\t'"${current}"$'\t'"${latest}"
}

_zpun_mise_emit_bootstrap() {
  emulate -L zsh
  setopt local_options

  [[ ${zsh_pkg_update_nag_mise_bootstrap:-on} == on ]] || return 0

  local status_out=
  status_out=$(mise bootstrap packages status 2>/dev/null) || status_out=

  if [[ -n $status_out ]] && [[ $status_out == *missing* || $status_out == *mismatch* || $status_out == *'unexpectedly installed'* ]]; then
    print -r -- "bootstrap:apply"$'\t'"drift"$'\t'"apply"
  fi

  local dry
  dry=$(mise bootstrap packages upgrade --dry-run 2>/dev/null) || return 0
  [[ -n $dry ]] || return 0

  local -A pkg_managers=() pkg_full_names=() current_versions=()
  local sline s_mgr s_full s_ver s_short
  if [[ -n $status_out ]]; then
    while IFS= read -r sline; do
      if [[ $sline =~ '^[[:space:]]*([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+' ]]; then
        s_mgr=${match[1]}
        s_full=${match[2]}
        s_ver=${match[3]}
        s_short=${s_full##*/}

        pkg_managers[$s_full]=$s_mgr
        pkg_managers[$s_short]=$s_mgr
        pkg_full_names[$s_full]=$s_full
        pkg_full_names[$s_short]=$s_full

        [[ $s_ver == '-' || $s_ver == 'missing' ]] && continue
        current_versions[$s_full]=$s_ver
        current_versions[$s_short]=$s_ver
      fi
    done <<< "$status_out"
  fi

  local line kind spec pkg latest mgr full_pkg current
  while IFS= read -r line; do
    if [[ $line =~ '^[[:space:]]*install[[:space:]]+([^[:space:]]+)[[:space:]]+([^[:space:]]+)$' ]]; then
      kind=${match[1]}
      spec=${match[2]}

      if [[ $spec == */* ]]; then
        pkg=${spec%/*}
        latest=${spec##*/}
      elif [[ $spec == *:* ]]; then
        pkg=${spec%:*}
        latest=${spec##*:}
      else
        continue
      fi

      mgr=${pkg_managers[$pkg]:-$kind}
      full_pkg=${pkg_full_names[$pkg]:-$pkg}
      current=${current_versions[$pkg]:-installed}
      print -r -- "bootstrap:${mgr}:${full_pkg}"$'\t'"${current}"$'\t'"${latest}"
    fi
  done <<< "$dry"
}

_zpun_mise_emit_bootstrap_prune_cask() {
  emulate -L zsh
  setopt local_options

  [[ ${zsh_pkg_update_nag_mise_prune:-off} == on ]] || return 0

  local dry
  dry=$(mise bootstrap packages prune --manager brew-cask --force --dry-run 2>/dev/null) || return 0
  [[ -n $dry ]] || return 0
  [[ $dry == *'nothing to prune'* ]] && return 0

  local -a pkgs=()
  local line pkg
  while IFS= read -r line; do
    [[ $line == *remove*:* ]] || continue
    pkg=${line##*:}
    pkg=${pkg//[[:space:]]/}
    [[ $pkg == *@[0-9]* ]] && pkg=${pkg%@[0-9]*}
    [[ -n $pkg ]] && pkgs+=("$pkg")
  done <<< "$dry"

  (( ${#pkgs} > 0 )) || return 0
  local targets=${(j:, :)pkgs}

  print -r -- "bootstrap:brew-cask:prune-cask"$'\t'"${targets}"$'\t'"prune"
}

_zpun_mise_age_limit() {
  if (( ${+zsh_pkg_update_nag_min_age_mise} )); then
    print -r -- "${zsh_pkg_update_nag_min_age_mise:-0}"
  else
    print -r -- "${zsh_pkg_update_nag_min_age:-0}"
  fi
}
