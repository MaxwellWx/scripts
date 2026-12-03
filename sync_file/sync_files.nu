#!/usr/bin/env nu

# src & dest path config
let terminal_path_win = "/mnt/d"
let terminal_path_linux = $env.HOME
let NAS_home_path = "/mnt/y"
let NAS_group_path = "/mnt/z/吴玄"
let webdav_remote = "ustcpan"
const config_base = path self .

# rule file
let rule_win2nas = "exclude_rules_windows_nas_home"
let rule_wsl2nas = "exclude_rules_linux_nas_home"
let rule_nas_home2nas_group = "exclude_rules_nas_home_nas_group"

# log file
let log_file = ($env.HOME | path join ".cache/sync_files.log")

# log function
def log [message: string] {
  let timestamp = (date now | format date '%Y-%m-%d %H:%M:%S')
  let log_entry = $"($timestamp): ($message)"
  print $log_entry
  $"($log_entry)\n" | save --append $log_file
}

# check whether path exists
def check-path [path: string name: string] {
  if not ($path | path exists) {
    log $"ERROR: Path for ($name) not found: ($path). Aborting."
    exit 1
  }
}

# check whether dir is mount point
def check-mount [mount_path: string] {
  let result = (
    ^findmnt --noheadings --mountpoint $mount_path
    | complete
  )

  if $result.exit_code != 0 {
    log $"ERROR: Mount unavailable: ($mount_path)"
    exit 1
  }
}

def run-sync [description: string program: string args: list<string>] {
  let command_args = if $program == "rsync" {
    [$"--out-format=[($description)] %i %n%L"] ++ $args
  } else {
    $args
  }

  log $"Starting sync: ($description)..."
  try {
    run-external $program ...$command_args
    log $"SUCCESS: ($description)"
    true
  } catch {|err|
    log $"ERROR: ($description) failed: ($err.msg)"
    false
  }
}

# sync function
def run-rsync [
  src: string
  dest: string
  rule_file: string
  description: string
  --delete # whether use delete arg
  --progress # show overall transfer progress
] {

  # rsync args
  let info = if $progress { "--info=stats2,progress2" } else { "--info=stats2" }
  mut args = ["-a" "--no-perms" $info "--human-readable"]
  if $delete { $args = ($args | append "--delete") }
  $args = ($args | append $"--exclude-from=($rule_file)")
  $args = ($args | append "--no-links")
  $args = ($args | append $"($src)/")
  $args = ($args | append $"($dest)/")

  run-sync $description rsync $args
}

# main function
mkdir ($log_file | path dirname)
log "=== Starting file synchronization process ==="

# 0. check whether path exists

check-path $NAS_group_path "NAS Group directory"
check-path $terminal_path_linux "Linux source directory"

check-path ($config_base | path join $rule_win2nas) "rule file for Windows to NAS"
check-path ($config_base | path join $rule_wsl2nas) "rule file for WSL to NAS"
check-path ($config_base | path join $rule_nas_home2nas_group) "rule file for NAS home to NAS group"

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
if not ($cluster_results | all {|ok| $ok }) { exit 1 }

# 2. Windows -> NAS Home

check-mount $NAS_home_path
check-mount $terminal_path_win

if not (run-rsync $terminal_path_win $NAS_home_path ($config_base | path join $rule_win2nas) "Windows to NAS Home" --progress) { exit 1 }

# 3. Linux -> NAS Home
if not (
  run-rsync $terminal_path_linux $NAS_home_path ($config_base | path join $rule_wsl2nas) "Linux to NAS Home" --progress
) { exit 1 }

# 4. NAS Home -> NAS Group & WebDAV

check-mount $NAS_home_path
check-mount "/mnt/z"
check-path $NAS_group_path "NAS Group directory"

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
  $":hasher,remote='($NAS_home_path)',hashes=sha1:"
  $":hasher,remote='($webdav_remote):',hashes=sha1,auto_size=1P:NAS_HOME"
]

let downstream = [
  {|| run-rsync $NAS_home_path $NAS_group_path ($config_base | path join $rule_nas_home2nas_group) "NAS Home to NAS Group" --delete }
  {|| run-sync "NAS Home to WebDAV" rclone $rclone_args }
]
let results = ($downstream | par-each --threads 2 {|task| do $task })
if not ($results | all {|ok| $ok }) { exit 1 }

log "=== All sync operations completed successfully ==="
