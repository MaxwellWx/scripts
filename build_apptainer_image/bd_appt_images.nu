#!/usr/bin/env nu

use ../lib/status.nu

def main [
  program: string
  --mpi: string = ""
  --build-arg: string = ""
] {
  let image = if $mpi == "" { $program } else { $"($program)_($mpi)" }
  cd ($env.HOME | path join Code_Program $program)

  let log_dir = ($env.HOME | path join ".cache" "apptainer-build")
  mkdir $log_dir
  let log_file = ($log_dir | path join $"(date now | format date '%Y%m%d-%H%M%S-%f')_($image).log")

  if $mpi == "" {
    let source = match $program {
      smilei => "Smilei"
      smilei_fatido => "Smilei_FaTiDo"
      smilei_fatido_no_rad_push => "Smilei_FaTiDo_no_rad_push"
      smilei_spin => "Smilei_Spin"
      fatido => "FaTiDo"
      warpx => "WarpX"
      _ => {
        status ERROR $"Unknown program: ($program)"
        exit 1
      }
    }
    status INFO $"Archiving ($source)..."
    ^tar -czf $"($program).tar.gz" $"./($source)/" o+e>| tee { save --raw --append $log_file }
  }

  let pending = $"($image).building-(random uuid).sif"

  let build_args = if $build_arg == "" {
    []
  } else {
    [--build-arg $build_arg]
  }

  status INFO $"Building ($image). Log: ($log_file)"
  try {
    ^apptainer build --fakeroot ...$build_args $pending $"($image).def" o+e>| tee { save --raw --append $log_file }
    ^apptainer inspect $pending o+e>| tee { save --raw --append $log_file }
    mv -f $pending $image
  } catch {|err|
    status ERROR $"Could not build or install ($image). See ($log_file)."
    exit ($err.exit_code? | default 1)
  }
  status OK $"Image ready: ($image)"
}
