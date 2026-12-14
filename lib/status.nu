# Keep the body plain and let the terminal theme supply the palette.
export def main [
  level: string
  message: string
  --prefix: string = ""
] {
  let diagnostic = $level in [WARN ERROR]
  let tty = if $diagnostic { is-terminal --stderr } else { is-terminal --stdout }
  let label = $"[($level)]"
  let line = if (
    $tty and ($env.NO_COLOR? | is-empty) and
    (($env.TERM? | default "dumb") != "dumb") and (($env.config.use_ansi_coloring | into string) != "false")
  ) {
    let color = match $level {
      OK => (ansi green)
      WARN => (ansi yellow)
      ERROR => (ansi red_bold)
      SKIP => (ansi {attr: d})
      PREVIEW => (ansi blue)
      _ => (ansi cyan)
    }
    $"($prefix)($color)($label)(ansi reset) ($message)"
  } else {
    $"($prefix)($label) ($message)"
  }
  if $diagnostic { print --stderr $line } else { print $line }
}
