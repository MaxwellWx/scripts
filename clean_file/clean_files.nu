#!/usr/bin/env nu

use ../lib/status.nu

def remove-item [path: string] {
  try {
    rm $path
    0
  } catch {|err|
    status ERROR $"Failed to remove ($path). ($err.msg)"
    1
  }
}

def main [] {
  let current_script = $env.CURRENT_FILE | default "clean.nu"

  status INFO "Scanning directory for files to delete..."

  # 1. Identify files to delete
  # ---------------------------------------------------------
  let files_to_delete = (
    ls -a **/*
    | where type == file
    # Fixed: Use closure {|x| ...} to correctly evaluate the logic
    | where {|row| ".git" not-in ($row.name | path split) }
    # Protect .py files
    | where {|row| not ($row.name | str ends-with ".py") }
    # Protect .sh files
    | where {|row| not ($row.name | str ends-with ".sh") }
    # Protect .tex files
    | where {|row| not ($row.name | str ends-with ".tex") }
    # Protect .bib files
    | where {|row| not ($row.name | str ends-with ".bib") }
    # Protect .bst files
    | where {|row| not ($row.name | str ends-with ".bst") }
    # Protect .sty files
    | where {|row| not ($row.name | str ends-with ".sty") }
    # Protect this script itself
    | where {|row| ($row.name | path basename) != ($current_script | path basename) }
  )

  if ($files_to_delete | is-empty) {
    status SKIP "No files found to delete."
    return
  }

  # 2. User Confirmation
  # ---------------------------------------------------------
  status WARN $"Found ($files_to_delete | length) files to delete:"
  print ($files_to_delete | get name)
  print ""

  let answer = (input "Delete these files and remove empty directories? [y/N] ")

  if ($answer | str lowercase) != "y" {
    status SKIP "Operation cancelled by user."
    return
  }

  # 3. Delete Files
  # ---------------------------------------------------------
  mut failures = 0
  status INFO "Deleting files..."
  for file in $files_to_delete {
    $failures += (remove-item $file.name)
  }

  # 4. Remove Empty Directories (Recursive)
  # ---------------------------------------------------------
  let dirs = (
    ls -a **/*
    | where type == dir
    # Fixed: Use closure here too
    | where {|row| ".git" not-in ($row.name | path split) }
    | sort-by -r {|row| $row.name | str length }
  )

  status INFO "Cleaning empty directories..."
  for dir in $dirs {
    let is_empty = (ls -a $dir.name | is-empty)
    if $is_empty {
      status INFO $"Removing empty directory: ($dir.name)"
      $failures += (remove-item $dir.name)
    }
  }

  if $failures > 0 {
    status ERROR $"Failed removals: ($failures)."
    exit 1
  }
  status OK "Cleanup complete."
}
