#!/usr/bin/env nu

use ../lib/status.nu

# Main entry point for the automation script
# Accepts optional targets to specify which dimension to update.
def main [--test (-t) ...targets: string] {
  alias bd_appt_images = nu ~/scripts/build_apptainer_image/bd_appt_images.nu
  alias tsf_appt_images = nu ~/scripts/build_apptainer_image/tsf_appt_images.nu

  # Define all available configurations for target repositories and clusters
  let all_configs = [
    {name: "warpx" path: "~/Code_Program/warpx/WarpX" clusters: ["hf_home" "hf_share" "ty_home" "ty_share" "wz_home" "wz_share"]}
  ]

  # Map user inputs to canonical configuration names
  let mapped_targets = if ($targets | is-empty) {
    ["warpx"]
  } else {
    $targets
  }

  # Filter the configurations based on the mapped target names
  let warpx_configs = $all_configs | where {|c| $c.name in $mapped_targets }

  # Record starting directory to reset path on each iteration
  let root_dir = $env.PWD
  let max_retries = 3
  mut failures = 0
  mut built = 0

  for config in $warpx_configs {
    cd $root_dir

    status INFO $"Updating ($config.name)..."

    let expanded_path = ($config.path | path expand)

    # Skip if the target directory does not exist
    if not ($expanded_path | path exists) {
      status SKIP $"Repository not found: ($expanded_path)"
      continue
    }

    cd $expanded_path

    status INFO "Pulling latest repository changes..."

    try {
      git pull
    } catch {|err|
      status ERROR "Git pull failed. Build and transfers stopped."
      exit ($err.exit_code? | default 1)
    }

    let test_mode = if $test { "ON" } else { "OFF" }

    status INFO $"WarpX regression tests: ($test_mode)"

    try {
      bd_appt_images $config.name --build-arg $"WARPX_TEST=($test_mode)"
    } catch {|err|
      status ERROR $"Build or regression tests failed for ($config.name). ($err.msg)"
      status WARN "Skipping transfers."
      exit 1
    }

    $built += 1

    # Iterate through target clusters and transfer with inline retry logic
    for cluster in $config.clusters {
      mut success = false

      let retry_range = 1..$max_retries

      for attempt in $retry_range {
        status INFO $"Transferring ($config.name) to ($cluster)... [Attempt ($attempt)/($max_retries)]"

        # Capture exit code securely without breaking AST parsing
        let result = do { tsf_appt_images $config.name $cluster } | complete

        if $result.exit_code == 0 {
          status OK $"Transferred ($config.name) to ($cluster)."
          $success = true
          break
        }

        status WARN $"Attempt ($attempt) failed with exit code ($result.exit_code)."

        if $attempt < $max_retries {
          sleep 3sec
        }
      }

      # Strict boolean comparison for Topiary compatibility
      if ($success == false) {
        $failures += 1
        status ERROR $"Failed to transfer ($config.name) to ($cluster) after ($max_retries) attempts."
      }
    }
  }

  # Return to the original directory after all operations
  cd $root_dir
  if $failures > 0 {
    status ERROR $"Failed transfers: ($failures)."
    exit 1
  }
  if $built == 0 {
    status SKIP "No matching repositories were updated."
  } else {
    status OK "All builds and transfers completed."
  }
}
