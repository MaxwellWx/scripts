#!/usr/bin/env nu

use ../lib/status.nu

def main [program: string eshell: string --mpi: string = ""] {
  let image = if $mpi == "" { $program } else { $"($program)_($mpi)" }
  let destination = match $eshell {
    hf_home => "hfcluster:~/.local/bin"
    hf_share => "hfcluster:/public/share/ac58qn21ek/apptainer_images"
    ty_home => "tycluster:~/.local/bin"
    ty_share => "tycluster:/work/share/ac58qn21ek/apptainer_images"
    wz_home => "wzcluster:~/.local/bin"
    wz_share => "wzcluster:/work/share/ac58qn21ek/apptainer_images"
    local => {
      status SKIP "Local target. No transfer needed."
      return
    }
    _ => {
      status ERROR $"Unknown target: ($eshell)"
      exit 1
    }
  }

  let image_path = ($env.HOME | path join Code_Program $program $image)
  status INFO $"Sending ($image) to ($eshell)..."
  try {
    ^scp $image_path $"($destination)/($image)"
  } catch {|err|
    status ERROR $"Transfer to ($eshell) failed."
    exit ($err.exit_code? | default 1)
  }
  status OK $"Transferred ($image) to ($eshell)."
}
