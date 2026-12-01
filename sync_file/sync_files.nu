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

# sync function
def run-rsync [
  src: string
  dest: string
  rule_file: string
  description: string
  --delete # whether use delete arg
] {
  log $"Starting sync: ($description)..."

  # rsync args
  mut args = [-arv]
  if $delete { $args = ($args | append "--delete") }
  $args = ($args | append $"--exclude-from=($rule_file)")
  $args = ($args | append "--no-links")
  $args = ($args | append $"($src)/")
  $args = ($args | append $"($dest)/")

  # run
  try {
    ^rsync ...$args
  } catch {|err|
    log $"ERROR: ($description) failed: ($err.msg)"
    exit 1
  }

  log $"SUCCESS: ($description)"
}

# main function
mkdir ($log_file | path dirname)
log "=== Starting file synchronization process ==="

# 1. check whether path exists 
check-mount $NAS_home_path
check-mount "/mnt/z"
check-mount $terminal_path_win

check-path $NAS_group_path "NAS Group directory"
check-path $terminal_path_linux "Linux source directory"

check-path ($config_base | path join $rule_win2nas) "rule file for Windows to NAS"
check-path ($config_base | path join $rule_wsl2nas) "rule file for WSL to NAS"
check-path ($config_base | path join $rule_nas_home2nas_group) "rule file for NAS home to NAS group"

# 2. Windows -> NAS Home

run-rsync $terminal_path_win $NAS_home_path ($config_base | path join $rule_win2nas) "Windows to NAS Home"

# 3. Linux -> NAS Home
run-rsync $terminal_path_linux $NAS_home_path ($config_base | path join $rule_wsl2nas) "Linux to NAS Home"

# 4. NAS Home -> NAS Group

check-mount $NAS_home_path
check-mount "/mnt/z"
check-path $NAS_group_path "NAS Group directory"

run-rsync $NAS_home_path $NAS_group_path ($config_base | path join $rule_nas_home2nas_group) "NAS Home to NAS Group" --delete

# 5. NAS Home -> WebDAV
log $"Starting sync from ($NAS_home_path) to ustcpan"

try {
  let rclone_args = [
    "copy"
    "-v"
    "--progress"
    "--transfers"
    "4"
    "--retries"
    "3"
    "--exclude=#recycle/**"
    "--exclude=Simulation_Data/**"
    $"($NAS_home_path)/"
    $"($webdav_remote):NAS_HOME"
  ]

  ^rclone ...$rclone_args
} catch {|err|
  log $"ERROR: NAS Home to WebDAV failed: ($err.msg)"
  exit 1
}

log "SUCCESS: NAS Home to WebDAV"

# 6. Cluster -> NAS Home
check-mount $NAS_home_path

let simulation_root = ($NAS_home_path | path join "Simulation_Data")
let cluster_sources = [
  [category, source];
  ["hf", "hfcluster:usr/"]
  ["ty", "tycluster:usr/"]
  ["wz", "wzcluster:usr/"]
]

let cluster_rsync_args = [
  "-rlt"
  "--mkpath"
  "--omit-dir-times"
  "--omit-link-times"
  "--info=progress2"
  "--human-readable"
  "--timeout=300"
  "-e"
  "ssh -o ConnectTimeout=30 -o ServerAliveInterval=30 -o ServerAliveCountMax=3"
]

for cluster in $cluster_sources {
  let dest = ($simulation_root | path join $cluster.category)
  log $"Starting sync: ($cluster.category) -> ($dest)/"

  try {
    ^rsync ...$cluster_rsync_args -- $cluster.source $"($dest)/"
  } catch {|err|
    log $"ERROR: Cluster ($cluster.category) to NAS Home failed: ($err.msg)"
    exit 1
  }

  log $"SUCCESS: Cluster ($cluster.category) to NAS Home"
}

log "=== All sync operations completed successfully ==="
