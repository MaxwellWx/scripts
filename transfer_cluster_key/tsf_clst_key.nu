#!/usr/bin/env nu

use ../lib/status.nu

def main [] {
  # path
  let src_dir = ("~/win_downloads" | path expand)
  # Resolve the current Windows user profile.
  let win_profile = (
    ^cmd.exe /c 'echo %USERPROFILE%'
    | str trim
  )

  if ($win_profile | is-empty) or ($win_profile == '%USERPROFILE%') {
    status ERROR "Unable to resolve the Windows user profile."
    exit 1
  }

  let win_home = (^wslpath -u $win_profile | str trim)
  let win_ssh_dest = ($win_home | path join ".ssh")

  let wsl_ssh_dest = ("~/.ssh" | path expand)

  # check dir
  if not ($wsl_ssh_dest | path exists) { mkdir $wsl_ssh_dest }
  if not ($win_ssh_dest | path exists) { mkdir $win_ssh_dest }

  # map prefix to file name
  let key_map = {
    "xuanwu_tycs": "id_ty"
    "xuanwu_wuzh": "id_wz"
    "xuanwu_hf": "id_hf"
  }

  status INFO $"Looking for SSH keys in ($src_dir)"
  mut copied = 0
  for rule in ($key_map | transpose prefix target_name) {
    let pattern_str = ($src_dir | path join ($rule.prefix + "*"))
    let matches = (try { ls ($pattern_str | into glob) } catch { [] })

    if ($matches | is-empty) {
      status SKIP $"No file found for prefix: ($rule.prefix)"
      continue
    }

    # Select the latest match.
    let latest_file = ($matches | sort-by modified -r | first)
    let src_path = $latest_file.name

    status INFO $"Copying ($src_path | path basename) to ($rule.target_name)..."

    # WSL
    let wsl_target = ($wsl_ssh_dest | path join $rule.target_name)
    cp -f $src_path $wsl_target
    chmod 600 $wsl_target

    # windows
    let win_target = ($win_ssh_dest | path join $rule.target_name)
    cp -f $src_path $win_target

    try { chmod 600 $win_target } catch {
      status WARN $"Could not set Windows permissions for ($rule.target_name)."
    }
    $copied += 1
  }

  if $copied > 0 {
    status OK $"SSH keys copied to WSL and Windows: ($copied)."
  } else {
    status SKIP "No SSH keys copied."
  }
}
