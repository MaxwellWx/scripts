#!/usr/bin/env nu

use ../lib/status.nu

# src & dest path config
let terminal_path_win = "/mnt/d"
let terminal_path_linux = $env.HOME
let NAS_home_path = "/mnt/y"
let NAS_group_mount = "/mnt/z"
let NAS_group_path = ($NAS_group_mount | path join "吴玄")
let webdav_remote = "ustcpan"
const config_base = path self .

let rule_win2nas = ($config_base | path join "exclude_rules_windows_nas_home")
let rule_wsl2nas = ($config_base | path join "exclude_rules_linux_nas_home")
let rule_nas_home2nas_group = ($config_base | path join "exclude_rules_nas_home_nas_group")
let log_file = ($env.HOME | path join ".cache/sync_files.log")

# Copy cluster, Windows and WSL files to NAS Home, then update NAS Group and WebDAV.
# Only the NAS Group mirror deletes extra files. Preview reads the current sources at each stage.
def main [
  --dry-run (-n) # Preview all transfers and deletions without applying them
  --simulate     # Alias for --dry-run
] {
  let preview = ($dry_run or $simulate)
  let mode = if $preview { "PREVIEW" } else { "APPLY" }
  let finished = if $preview { "PREVIEW" } else { "OK" }
  let preview_args = if $preview { ["--dry-run"] } else { [] }

  def log [level: string message: string] {
    let timestamp = (date now | format date '%Y-%m-%d %H:%M:%S')
    let prefix = if $level == $mode { $"($timestamp) " } else { $"($timestamp) [($mode)] " }
    status $level $message --prefix $prefix
    if not $preview {
      $"($prefix)[($level)] ($message)\n" | save --append $log_file
    }
  }

  def check-dir [path: string] {
    if ($path | path type) != "dir" {
      log ERROR $"Expected a directory: ($path)"
      exit 1
    }
  }

  def check-mount [mount_path: string] {
    let result = (
      ^findmnt --noheadings --mountpoint $mount_path
      | complete
    )

    if $result.exit_code != 0 {
      log ERROR $"Mount unavailable: ($mount_path)"
      exit 1
    }
  }

  def run-sync [description: string program: string args: list<string>] {
    let command_args = if $program == "rsync" {
      [$"--out-format=[($description)] %i %n%L"] ++ $args
    } else {
      $args
    }

    log $mode $"Starting: ($description)"
    try {
      run-external $program ...$preview_args ...$command_args
      log $finished $"Finished: ($description)"
      true
    } catch {|err|
      let code = ($err.exit_code? | default "unknown")
      log ERROR $"($description) failed [exit ($code)]: ($err.msg)"
      false
    }
  }

  def check-results [results: list<bool> expected: int] {
    if ($results | length) != $expected {
      log ERROR "Missing results from parallel sync tasks."
      exit 1
    }
    if not ($results | all {|ok| $ok }) { exit 1 }
  }

  def run-rsync [
    src: string
    dest: string
    rule_file: string
    description: string
    --delete
    --progress
  ] {
    let info = if $progress { "--info=stats2,progress2" } else { "--info=stats2" }
    mut args = ["-a" "--no-perms" $info "--human-readable" "--no-links" $"--exclude-from=($rule_file)"]
    if $delete { $args = ($args | append "--delete") }
    run-sync $description rsync ($args ++ ["--" $"($src)/" $"($dest)/"])
  }

  if not $preview { mkdir ($log_file | path dirname) }
  log $mode "=== Starting file synchronization ==="
  if $preview { log $mode "Each stage previews its current source. Earlier changes are not staged." }

  # Check prerequisites before contacting any cluster.
  for cmd in [findmnt rsync ssh rclone] {
    if (which $cmd | is-empty) {
      log ERROR $"Required command not found: ($cmd)"
      exit 1
    }
  }
  check-dir $terminal_path_linux
  for rule in [$rule_win2nas $rule_wsl2nas $rule_nas_home2nas_group] {
    if ($rule | path type) != "file" or not (
      open --raw $rule | lines | any {|line| $line =~ '^\s*[^#;\s]' }
    ) {
      log ERROR $"Missing or empty exclusion rules: ($rule)"
      exit 1
    }
  }
  check-mount $terminal_path_win
  check-mount $NAS_group_mount
  check-dir $NAS_group_path

  # 1. Cluster -> NAS Home
  check-mount $NAS_home_path
  let simulation_root = ($NAS_home_path | path join "Simulation_Data")
  let cluster_sources = [
    [category source];
    ["hf" "hfcluster:usr/"]
    ["ty" "tycluster:usr/"]
    ["wz" "wzcluster:usr/"]
  ]

  let cluster_rsync_args = [
    "-rlt"
    "--whole-file"
    "--mkpath"
    "--omit-dir-times"
    "--omit-link-times"
    "--timeout=300"
    "-e"
    "ssh -o ConnectTimeout=30 -o ServerAliveInterval=30 -o ServerAliveCountMax=3"
  ]

  let cluster_results = (
    $cluster_sources | par-each --threads 3 {|cluster|
      let dest = ($simulation_root | path join $cluster.category)
      let args = ($cluster_rsync_args | append ["--" $cluster.source $"($dest)/"])
      run-sync $"Cluster ($cluster.category) to NAS Home" rsync $args
    }
  )
  check-results $cluster_results ($cluster_sources | length)

  # 2. Windows -> NAS Home
  check-mount $NAS_home_path
  check-mount $terminal_path_win
  if not (run-rsync $terminal_path_win $NAS_home_path $rule_win2nas "Windows to NAS Home" --progress) { exit 1 }

  # 3. Linux -> NAS Home
  check-mount $NAS_home_path
  if not (run-rsync $terminal_path_linux $NAS_home_path $rule_wsl2nas "Linux to NAS Home" --progress) { exit 1 }

  # 4. NAS Home -> NAS Group & WebDAV
  check-mount $NAS_home_path
  check-mount $NAS_group_mount
  check-dir $NAS_group_path
  # An empty source would clear the group mirror with --delete.
  if not $preview and not (
    ls -s $NAS_home_path | any {|row| $row.name not-in ["#recycle" "Simulation_Data"] }
  ) {
    log ERROR "NAS Home has no visible content outside recycle and simulation data. Refusing --delete."
    exit 1
  }

  let rclone_args = [
    "copy"
    "--no-update-modtime"
    "--log-level=INFO"
    "--transfers"
    ($env.RCLONE_TRANSFERS? | default "32" | into string)
    "--checkers"
    ($env.RCLONE_CHECKERS? | default "64" | into string)
    "--stats=10s"
    "--stats-one-line"
    "--stats-log-level=NOTICE"
    "--retries"
    "3"
    "--exclude=#recycle/**"
    "--exclude=Simulation_Data/**"
    "--exclude=/scripts/backup_archlinux/snapshots/**"
    "--exclude=/scripts/backup_archlinux/published/**"
    "--exclude=/scripts/backup_archlinux/data/**"
    $":hasher,remote='($NAS_home_path)',hashes=sha1:"
    $":hasher,remote='($webdav_remote):',hashes=sha1,auto_size=1P:NAS_HOME"
  ]

  let downstream = [
    {|| run-rsync $NAS_home_path $NAS_group_path $rule_nas_home2nas_group "NAS Home to NAS Group" --delete }
    {|| run-sync "NAS Home to WebDAV" rclone $rclone_args }
  ]
  let results = ($downstream | par-each --threads 2 {|task| do $task })
  check-results $results ($downstream | length)

  if $preview {
    log $mode "=== Preview complete. No files copied or deleted. ==="
  } else {
    log OK "=== All sync operations completed successfully ==="
  }
}
